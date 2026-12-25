use std::collections::{BTreeMap, VecDeque};
use std::path::{Path, PathBuf};

use crate::auth::{
    AuthContext, Direction, GrantRecord, GrantRequest, NegotiatedCapabilities, Purpose,
    STATUS_READ_SCOPE,
};
use crate::model::{
    Confidence, Delta, Notification, Phase, Snapshot, SourceHealth, SourceHealthStatus,
    SourceKind, TaskProjection, WaitReason,
};
use crate::store::{ApplyResult, Store, StoreError, StreamContext};
use crate::sync::{ObservedPath, SendPolicy, SyncError, SyncSession};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct VirtualClock {
    now_ms: u64,
}
impl VirtualClock {
    pub fn new(start_ms: u64) -> Self {
        Self { now_ms: start_ms }
    }

    pub fn now(&self) -> u64 {
        self.now_ms
    }

    pub fn advance(&mut self, delta_ms: u64) -> u64 {
        self.now_ms = self.now_ms.saturating_add(delta_ms);
        self.now_ms
    }

    pub fn set(&mut self, now_ms: u64) {
        self.now_ms = now_ms;
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum WireFrame {
    Snapshot(Snapshot),
    Delta(Delta),
}

#[derive(Debug)]
pub struct FakeNetwork {
    pub path: ObservedPath,
    pub online: bool,
    latency_ms: u64,
    next_id: u64,
    queue: VecDeque<(u64, u64, WireFrame)>,
    duplicate_next: usize,
    reorder_next: bool,
    reorder_hold: Option<(u64, WireFrame)>,
    sent_count: usize,
    delivered_count: usize,
    relay_bytes: usize,
}

impl FakeNetwork {
    pub fn new(path: ObservedPath) -> Self {
        Self {
            path,
            online: true,
            latency_ms: 0,
            next_id: 1,
            queue: VecDeque::new(),
            duplicate_next: 0,
            reorder_next: false,
            reorder_hold: None,
            sent_count: 0,
            delivered_count: 0,
            relay_bytes: 0,
        }
    }

    pub fn set_latency_ms(&mut self, latency_ms: u64) {
        self.latency_ms = latency_ms;
    }

    pub fn disconnect(&mut self) {
        self.online = false;
        self.queue.clear();
        self.reorder_hold = None;
    }

    pub fn reconnect(&mut self, path: ObservedPath) {
        self.path = path;
        self.online = true;
    }

    pub fn switch_path(&mut self, path: ObservedPath) {
        self.path = path;
    }

    pub fn duplicate_next(&mut self, count: usize) {
        self.duplicate_next = count;
    }

    pub fn reorder_next(&mut self) {
        self.reorder_next = true;
    }

    pub fn send(&mut self, frame: WireFrame, now_ms: u64) -> usize {
        if !self.online {
            return 0;
        }
        let deliver_at = now_ms.saturating_add(self.latency_ms);
        if self.reorder_next {
            if let Some((held_at, held_frame)) = self.reorder_hold.take() {
                let first_id = self.next_id;
                self.next_id += 1;
                self.queue.push_back((first_id, deliver_at, frame));
                let second_id = self.next_id;
                self.next_id += 1;
                self.queue
                    .push_back((second_id, held_at.saturating_add(1), held_frame));
                self.reorder_next = false;
                self.sent_count += 2;
                self.account_bytes();
                return 2;
            }
            self.reorder_hold = Some((deliver_at, frame));
            return 1;
        }
        let copies = 1 + self.duplicate_next;
        self.duplicate_next = 0;
        for _ in 0..copies {
            let id = self.next_id;
            self.next_id += 1;
            self.queue.push_back((id, deliver_at, frame.clone()));
        }
        self.sent_count += copies;
        self.account_bytes();
        copies
    }

    fn account_bytes(&mut self) {
        if self.path == ObservedPath::Relay {
            self.relay_bytes = self.relay_bytes.saturating_add(1);
        }
    }

    pub fn take_due(&mut self, now_ms: u64) -> Vec<(u64, WireFrame)> {
        let mut due = Vec::new();
        let mut remaining = VecDeque::new();
        while let Some(entry) = self.queue.pop_front() {
            if entry.1 <= now_ms {
                due.push((entry.0, entry.2));
            } else {
                remaining.push_back(entry);
            }
        }
        self.queue = remaining;
        self.delivered_count += due.len();
        due
    }

    pub fn pending(&self) -> usize {
        self.queue.len() + usize::from(self.reorder_hold.is_some())
    }

    pub fn sent_count(&self) -> usize {
        self.sent_count
    }

    pub fn delivered_count(&self) -> usize {
        self.delivered_count
    }

    pub fn relay_delivery_marks(&self) -> usize {
        self.relay_bytes
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum HostEvent {
    Upsert {
        projection: TaskProjection,
        notifications: Vec<Notification>,
    },
    Resolve {
        task_id: String,
    },
}

#[derive(Debug, Default)]
pub struct FakeHostCallbackLog {
    deliveries: Vec<(u64, String)>,
    native_write_actions: usize,
}

impl FakeHostCallbackLog {
    pub fn record_delivery(&mut self, now_ms: u64, detail: String) {
        self.deliveries.push((now_ms, detail));
    }

    pub fn record_native_write(&mut self) {
        self.native_write_actions += 1;
    }

    pub fn deliveries(&self) -> &[(u64, String)] {
        &self.deliveries
    }

    pub fn native_write_actions(&self) -> usize {
        self.native_write_actions
    }
}

#[derive(Debug)]
pub struct ScriptedHostSource {
    pub host_id: String,
    pub stream_id: String,
    pub watermark: u64,
    pub next_range_id: u64,
    pub tasks: BTreeMap<String, TaskProjection>,
    pub sources: Vec<SourceHealth>,
    pub callback_log: FakeHostCallbackLog,
    schedule: VecDeque<(u64, HostEvent)>,
}

impl ScriptedHostSource {
    pub fn new(host_id: impl Into<String>, stream_id: impl Into<String>, start_watermark: u64) -> Self {
        let start_watermark = start_watermark.max(1);
        Self {
            host_id: host_id.into(),
            stream_id: stream_id.into(),
            watermark: start_watermark,
            next_range_id: start_watermark.saturating_add(1),
            tasks: BTreeMap::new(),
            sources: vec![SourceHealth {
                source: SourceKind::Codex,
                status: SourceHealthStatus::Ok,
                host_version: "codex 0.172.0".into(),
                coverage: "loaded turns".into(),
                confidence: Confidence::Confirmed,
                observed_at_ms: start_watermark,
            }],
            callback_log: FakeHostCallbackLog::default(),
            schedule: VecDeque::new(),
        }
    }

    pub fn schedule(&mut self, at_ms: u64, event: HostEvent) {
        self.schedule.push_back((at_ms, event));
        self.schedule.make_contiguous().sort_by_key(|entry| entry.0);
    }

    pub fn due_events(&mut self, now_ms: u64) -> Vec<HostEvent> {
        let mut due = Vec::new();
        while self
            .schedule
            .front()
            .is_some_and(|(at_ms, _)| *at_ms <= now_ms)
        {
            if let Some((_, event)) = self.schedule.pop_front() {
                due.push(event);
            }
        }
        due
    }

    pub fn snapshot(&self, generated_at_ms: u64) -> Snapshot {
        Snapshot {
            stream_id: self.stream_id.clone(),
            watermark: self.watermark,
            earliest_replayable: 1,
            generated_at_ms,
            sources: self.sources.clone(),
            records: self.tasks.values().cloned().collect(),
        }
    }

    pub fn emit(&mut self, event: HostEvent, now_ms: u64) -> Delta {
        let range_id = self.next_range_id;
        self.next_range_id = self.next_range_id.saturating_add(1);
        self.watermark = self.watermark.max(range_id);
        let mut upserted = Vec::new();
        let mut resolved_task_ids = Vec::new();
        let mut notifications = Vec::new();
        match event {
            HostEvent::Upsert {
                projection,
                notifications: event_notifications,
            } => {
                self.callback_log
                    .record_delivery(now_ms, format!("{}:{}", projection.task_id, projection.phase_name()));
                self.tasks.insert(projection.task_id.clone(), projection.clone());
                upserted.push(projection);
                notifications.extend(event_notifications);
            }
            HostEvent::Resolve { task_id } => {
                self.callback_log
                    .record_delivery(now_ms, format!("{task_id}:resolved"));
                self.tasks.remove(&task_id);
                resolved_task_ids.push(task_id);
            }
        }
        Delta {
            stream_id: self.stream_id.clone(),
            range_id,
            watermark: self.watermark,
            observed_at_ms: now_ms,
            sources: self.sources.clone(),
            upserted,
            resolved_task_ids,
            notifications,
        }
    }
}

trait ProjectionPhaseName {
    fn phase_name(&self) -> &'static str;
}

impl ProjectionPhaseName for TaskProjection {
    fn phase_name(&self) -> &'static str {
        match self.phase {
            Phase::Loaded => "loaded",
            Phase::Running => "running",
            Phase::WaitingApproval => "waiting_approval",
            Phase::WaitingInput => "waiting_input",
            Phase::Background => "background",
            Phase::Completed => "completed",
            Phase::Failed => "failed",
            Phase::Cancelled => "cancelled",
            Phase::Limited => "limited",
            Phase::StoppedUnconfirmed => "stopped_unconfirmed",
            Phase::Unknown => "unknown",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FakeRemoteSession {
    pub active: bool,
    pub clipboard_enabled: bool,
}

impl Default for FakeRemoteSession {
    fn default() -> Self {
        Self {
            active: true,
            clipboard_enabled: true,
        }
    }
}

pub struct ObserverEndpoint {
    pub store: Store,
    pub session: SyncSession,
    pub path: Option<PathBuf>,
    pub delivered_notifications: Vec<Notification>,
}

impl ObserverEndpoint {
    pub fn in_memory(
        subscription_id: &str,
        grant: &GrantRecord,
        stream_id: &str,
        policy: SendPolicy,
    ) -> Result<Self, StoreError> {
        let store = Store::open_in_memory()?;
        Ok(Self {
            store,
            session: SyncSession::new(
                subscription_id,
                grant.grant_id.clone(),
                grant.revision,
                stream_id,
                policy,
                true,
            ),
            path: None,
            delivered_notifications: Vec::new(),
        })
    }

    pub fn open_file(
        path: impl AsRef<Path>,
        subscription_id: &str,
        grant: &GrantRecord,
        stream_id: &str,
        policy: SendPolicy,
    ) -> Result<Self, StoreError> {
        let path = path.as_ref().to_path_buf();
        let store = Store::open(&path)?;
        Ok(Self {
            store,
            session: SyncSession::new(
                subscription_id,
                grant.grant_id.clone(),
                grant.revision,
                stream_id,
                policy,
                true,
            ),
            path: Some(path),
            delivered_notifications: Vec::new(),
        })
    }

    pub fn reopen(&self, now_ms: u64, path: Option<ObservedPath>) -> Result<Self, StoreError> {
        let Some(db_path) = &self.path else {
            return Err(StoreError::Corrupt(
                "in-memory observer cannot be reopened".into(),
            ));
        };
        let store = Store::open(db_path)?;
        let mut session = SyncSession::new(
            self.session.subscription_id.clone(),
            self.session.grant_id.clone(),
            self.session.grant_revision,
            self.session.stream_id.clone(),
            self.session.policy,
            self.session.authorized,
        );
        if let Some(cursor) = store.cursor(&self.session.stream_id)? {
            session.restore_cursor(&cursor);
        }
        session.begin_reconnect(now_ms, path);
        Ok(Self {
            store,
            session,
            path: Some(db_path.clone()),
            delivered_notifications: Vec::new(),
        })
    }

    pub fn apply_snapshot(
        &mut self,
        context: &StreamContext,
        snapshot: &Snapshot,
        now_ms: u64,
    ) -> Result<ApplyResult, SyncError> {
        self.session
            .apply_snapshot(&mut self.store, context, snapshot, now_ms)
    }

    pub fn apply_delta(
        &mut self,
        context: &StreamContext,
        delta: &Delta,
        now_ms: u64,
    ) -> Result<ApplyResult, SyncError> {
        self.session.apply_delta(&mut self.store, context, delta, now_ms)
    }

    pub fn deliver_pending_notifications(&mut self, now_ms: u64) -> Result<usize, StoreError> {
        let pending = self.store.notifications(Some("pending"))?;
        let mut count = 0;
        for stored in pending {
            if self
                .store
                .mark_notification_delivered(&stored.notification.dedupe_key, now_ms)?
            {
                self.delivered_notifications.push(stored.notification);
                count += 1;
            }
        }
        Ok(count)
    }
}

pub fn issue_m1_grant(
    store: &mut Store,
    host_device_id: &str,
    observer_device_id: &str,
    host_generation: u32,
    now_ms: u64,
) -> Result<GrantRecord, StoreError> {
    let context = AuthContext {
        local_device_id: host_device_id.into(),
        peer_device_id: observer_device_id.into(),
        peer_paired: true,
        host_generation,
        negotiated: Some(NegotiatedCapabilities::m1()),
    };
    let request = GrantRequest {
        device_id: observer_device_id.into(),
        direction: Direction::HostToObserver,
        purpose: Purpose::StatusProjection,
        expected_revision: 0,
        expires_at_ms: now_ms.saturating_add(120_000),
        scopes: vec![STATUS_READ_SCOPE.into()],
        nonce: vec![5; 16],
    };
    store.approve_and_save_grant(&context, &request, now_ms)
}

pub fn stream_context(
    host_id: &str,
    subscription_id: &str,
    host_generation: u32,
    grant: &GrantRecord,
    now_ms: u64,
) -> StreamContext {
    StreamContext {
        host_id: host_id.into(),
        subscription_id: subscription_id.into(),
        host_generation,
        grant_id: grant.grant_id.clone(),
        grant_revision: grant.revision,
        now_ms,
    }
}

pub fn projection(
    task_id: &str,
    turn_id: &str,
    phase: Phase,
    updated_at_ms: u64,
) -> TaskProjection {
    let wait_reason = match phase {
        Phase::WaitingApproval => WaitReason::Approval,
        Phase::WaitingInput => WaitReason::UserInput,
        _ => WaitReason::Unspecified,
    };
    TaskProjection {
        task_id: task_id.into(),
        canonical_session_id: "session-1".into(),
        turn_id: turn_id.into(),
        source: SourceKind::Codex,
        host_alias: "Home Mac".into(),
        project_alias: "示例项目".into(),
        session_alias: "Codex 会话 1".into(),
        phase,
        wait_reason,
        confidence: Confidence::Confirmed,
        coverage: "loaded turns".into(),
        observed_at_ms: updated_at_ms,
        updated_at_ms,
        last_progress_at_ms: updated_at_ms,
        actionable: phase.is_waiting(),
        stale: false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sync::{SyncAction, OFFLINE_AFTER_MS};
    use tempfile::tempdir;

    fn setup_pair(
        policy: SendPolicy,
    ) -> (
        ScriptedHostSource,
        ObserverEndpoint,
        StreamContext,
        GrantRecord,
    ) {
        let mut observer_store = Store::open_in_memory().unwrap();
        let grant = issue_m1_grant(
            &mut observer_store,
            "host-1",
            "observer-1",
            7,
            1_000,
        )
        .unwrap();
        let host = ScriptedHostSource::new("host-1", "stream-1", 10);
        let mut observer = ObserverEndpoint::in_memory(
            "sub-1",
            &grant,
            "stream-1",
            policy,
        )
        .unwrap();
        observer.store = observer_store;
        observer.store.save_grant(&grant).unwrap();
        let ctx = stream_context("host-1", "sub-1", 7, &grant, 1_000);
        (host, observer, ctx, grant)
    }

    #[test]
    fn fake_network_duplicates_and_reorders_frames_into_gap_detection() {
        let (mut host, mut observer, ctx, _grant) = setup_pair(SendPolicy::FollowOpenuu);
        observer.session.connect(1_000, Some(ObservedPath::LanDirect));
        let snap = host.snapshot(1_000);
        observer.apply_snapshot(&ctx, &snap, 1_000).unwrap();

        let mut network = FakeNetwork::new(ObservedPath::LanDirect);
        network.set_latency_ms(10);
        let delta_11 = host.emit(
            HostEvent::Upsert {
                projection: projection("task-1", "turn-1", Phase::Running, 2_000),
                notifications: Vec::new(),
            },
            2_000,
        );
        let delta_12 = host.emit(
            HostEvent::Upsert {
                projection: projection("task-1", "turn-1", Phase::Completed, 3_000),
                notifications: Vec::new(),
            },
            3_000,
        );
        network.reorder_next();
        assert_eq!(network.send(WireFrame::Delta(delta_11.clone()), 2_000), 1);
        assert_eq!(network.send(WireFrame::Delta(delta_12.clone()), 3_000), 2);
        let due = network.take_due(4_000);
        assert_eq!(due.len(), 2);
        assert_eq!(due[0].1, WireFrame::Delta(delta_12.clone()));
        let err = observer
            .apply_delta(&ctx, &delta_12, 4_000)
            .unwrap_err();
        assert!(matches!(err, SyncError::ResyncRequired));
        assert!(observer.session.poll_actions(4_000).iter().any(|action| {
            matches!(action, SyncAction::RequestSnapshot { .. })
        }));
        let duplicate = observer
            .apply_delta(&ctx, &delta_11, 4_001)
            .unwrap();
        assert!(duplicate.applied);

        network.duplicate_next(2);
        assert_eq!(network.send(WireFrame::Delta(delta_11.clone()), 4_100), 3);
        let shots = network.take_due(4_200);
        assert_eq!(shots.len(), 3);
        assert_eq!(network.sent_count(), 5);
    }

    #[test]
    fn direct_only_gate_pauses_on_relay_and_recovers_with_reconcile_snapshot() {
        let (mut host, mut observer, ctx, grant) = setup_pair(SendPolicy::DirectOnly);
        let mut network = FakeNetwork::new(ObservedPath::Relay);
        let mut remote = FakeRemoteSession::default();
        observer.session.connect(1_000, Some(network.path));
        assert!(observer.session.is_paused());
        assert!(matches!(
            observer.session.heartbeat_for_send(16_000),
            Err(SyncError::Paused(_))
        ));
        let blocked_delta = host.emit(
            HostEvent::Resolve { task_id: "task-1".into() },
            16_000,
        );
        assert_eq!(blocked_delta.range_id, 11);
        assert_eq!(network.pending(), 0);
        assert!(remote.active);
        assert!(remote.clipboard_enabled);
        let _ = grant;

        network.switch_path(ObservedPath::PublicDirect);
        let plan = observer
            .session
            .begin_reconnect(20_000, Some(network.path));
        assert!(plan.request_snapshot);
        assert!(plan.suppress_historical_notifications);
        let snap = host.snapshot(21_000);
        network.send(WireFrame::Snapshot(snap.clone()), 20_000);
        let due = network.take_due(21_000);
        assert_eq!(due.len(), 1);
        if let (_, WireFrame::Snapshot(received)) = &due[0] {
            observer.apply_snapshot(&ctx, received, 21_000).unwrap();
        }
        remote.active = true;
        assert!(remote.clipboard_enabled);
    }

    #[test]
    fn crash_reopen_preserves_cursor_grant_and_pending_notifications() {
        let dir = tempdir().unwrap();
        let path = dir.path().join("observer.sqlite");
        let grant;
        let ctx;
        let delta_11;
        {
            let mut store = Store::open(&path).unwrap();
            grant = issue_m1_grant(&mut store, "host-1", "observer-1", 7, 1_000).unwrap();
            let mut host = ScriptedHostSource::new("host-1", "stream-1", 10);
            ctx = stream_context("host-1", "sub-1", 7, &grant, 1_000);
            let snap = host.snapshot(1_000);
            let mut observer = ObserverEndpoint::open_file(
                &path,
                "sub-1",
                &grant,
                "stream-1",
                SendPolicy::FollowOpenuu,
            )
            .unwrap();
            observer.session.connect(1_000, Some(ObservedPath::LanDirect));
            observer.apply_snapshot(&ctx, &snap, 1_000).unwrap();
            delta_11 = host.emit(
                HostEvent::Upsert {
                    projection: projection(
                        "task-1",
                        "turn-1",
                        Phase::WaitingApproval,
                        2_000,
                    ),
                    notifications: Vec::new(),
                },
                2_000,
            );
            observer.apply_delta(&ctx, &delta_11, 2_000).unwrap();
            assert_eq!(observer.store.notifications(Some("pending")).unwrap().len(), 1);
        }
        let reopened = ObserverEndpoint::open_file(
            &path,
            "sub-1",
            &grant,
            "stream-1",
            SendPolicy::FollowOpenuu,
        )
        .unwrap();
        let reopened = reopened.reopen(3_000, Some(ObservedPath::LanDirect)).unwrap();
        assert_eq!(reopened.session.watermark(), 11);
        assert_eq!(reopened.store.load_grants().unwrap().get(&grant.grant_id).unwrap().revision, 1);
        assert_eq!(reopened.store.notifications(Some("pending")).unwrap().len(), 1);
        let mut reopened = reopened;
        let duplicate = reopened
            .apply_delta(&ctx, &delta_11, 3_100)
            .unwrap();
        assert!(duplicate.duplicate);
        assert_eq!(reopened.delivered_notifications.len(), 0);
        assert_eq!(reopened.deliver_pending_notifications(3_200).unwrap(), 1);
        assert_eq!(reopened.delivered_notifications.len(), 1);
        assert!(reopened.store.notifications(Some("pending")).unwrap().is_empty());
    }

    #[test]
    fn scheduled_host_events_drive_run_wait_done_with_single_notifications() {
        let (mut host, mut observer, ctx, _grant) = setup_pair(SendPolicy::FollowOpenuu);
        let clock = VirtualClock::new(10_000);
        observer
            .session
            .connect(clock.now(), Some(ObservedPath::LanDirect));
        let snap = host.snapshot(clock.now());
        observer.apply_snapshot(&ctx, &snap, clock.now()).unwrap();

        host.schedule(
            10_000,
            HostEvent::Upsert {
                projection: projection("task-1", "turn-1", Phase::Running, 10_000),
                notifications: Vec::new(),
            },
        );
        host.schedule(
            11_000,
            HostEvent::Upsert {
                projection: projection(
                    "task-1",
                    "turn-1",
                    Phase::WaitingApproval,
                    11_000,
                ),
                notifications: Vec::new(),
            },
        );
        host.schedule(
            12_000,
            HostEvent::Upsert {
                projection: projection("task-1", "turn-1", Phase::Completed, 12_000),
                notifications: Vec::new(),
            },
        );
        for due_at in [10_000, 11_000, 12_000] {
            let events = host.due_events(due_at);
            assert_eq!(events.len(), 1);
            for event in events {
                let delta = host.emit(event, due_at);
                observer.apply_delta(&ctx, &delta, due_at).unwrap();
            }
        }
        let task = observer.store.task("task-1").unwrap().unwrap();
        assert_eq!(task.projection.phase, Phase::Completed);
        assert_eq!(observer.store.notifications(None).unwrap().len(), 2);
        assert_eq!(host.callback_log.deliveries().len(), 3);
        assert_eq!(host.callback_log.native_write_actions(), 0);
        assert_eq!(observer.deliver_pending_notifications(12_100).unwrap(), 2);
        assert_eq!(observer.delivered_notifications.len(), 2);
    }

    #[test]
    fn clock_offline_and_network_disconnect_do_not_fabricate_completion() {
        let (mut host, mut observer, ctx, _grant) = setup_pair(SendPolicy::FollowOpenuu);
        let mut clock = VirtualClock::new(30_000);
        let mut network = FakeNetwork::new(ObservedPath::Relay);
        observer
            .session
            .connect(clock.now(), Some(network.path));
        let snap = host.snapshot(clock.now());
        let delta = host.emit(
            HostEvent::Upsert {
                projection: projection("task-1", "turn-1", Phase::Running, 30_000),
                notifications: Vec::new(),
            },
            clock.now(),
        );
        observer.apply_snapshot(&ctx, &snap, clock.now()).unwrap();
        observer.apply_delta(&ctx, &delta, clock.now()).unwrap();
        network.disconnect();
        clock.advance(OFFLINE_AFTER_MS);
        let actions = observer.session.poll_actions(clock.now());
        assert!(actions
            .iter()
            .any(|action| matches!(action, SyncAction::MarkOffline { .. })));
        assert_eq!(
            observer.store.task("task-1").unwrap().unwrap().projection.phase,
            Phase::Running
        );
        assert!(!observer.store.task("task-1").unwrap().unwrap().projection.phase.is_terminal());
    }
}
