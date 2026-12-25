use thiserror::Error;

use crate::model::{Delta, Notification, Snapshot, TaskProjection};
use crate::store::{ApplyMode, ApplyResult, CursorState, Store, StoreError, StreamContext};

pub const HEARTBEAT_INTERVAL_MS: u64 = 15_000;
pub const OFFLINE_AFTER_MS: u64 = 45_000;
pub const REVIEW_STALL_MS: u64 = 20 * 60 * 1_000;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SendPolicy {
    FollowOpenuu,
    DirectOnly,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ObservedPath {
    LanDirect,
    PublicDirect,
    Relay,
    Unknown,
}

impl ObservedPath {
    pub fn is_verified_direct(self) -> bool {
        matches!(self, Self::LanDirect | Self::PublicDirect)
    }

    pub fn is_relay(self) -> bool {
        self == Self::Relay
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PauseReason {
    RelayOnly,
    PathUnknown,
    NoActivePath,
    NotAuthorized,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SyncAction {
    SendHeartbeat { sent_at_ms: u64 },
    MarkOffline { since_ms: u64 },
    RequestSnapshot {
        reason: &'static str,
        suppress_historical_notifications: bool,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Ack {
    pub range_id: u64,
    pub watermark: u64,
    pub persisted: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ReconnectPlan {
    pub request_snapshot: bool,
    pub suppress_historical_notifications: bool,
    pub keep_local_pending_projection: bool,
}

#[derive(Debug, Error)]
pub enum SyncError {
    #[error(transparent)]
    Store(StoreError),
    #[error("Agent Monitor sending is paused: {0:?}")]
    Paused(PauseReason),
    #[error("Agent Monitor requires a snapshot resync")]
    ResyncRequired,
    #[error("Agent Monitor is not connected")]
    NotConnected,
}

impl From<StoreError> for SyncError {
    fn from(value: StoreError) -> Self {
        match value {
            StoreError::ResyncRequired(_) => Self::ResyncRequired,
            other => Self::Store(other),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SyncSession {
    pub subscription_id: String,
    pub grant_id: String,
    pub grant_revision: u32,
    pub stream_id: String,
    pub policy: SendPolicy,
    pub path: Option<ObservedPath>,
    pub authorized: bool,
    connected: bool,
    offline: bool,
    reconcile_mode: bool,
    resync_required: bool,
    snapshot_request_pending: bool,
    last_valid_rx_at_ms: Option<u64>,
    last_heartbeat_sent_at_ms: Option<u64>,
    last_applied_watermark: u64,
    last_applied_range_id: u64,
    last_progress_at_ms: Option<u64>,
    last_review_prompt_at_ms: Option<u64>,
}

impl SyncSession {
    pub fn new(
        subscription_id: impl Into<String>,
        grant_id: impl Into<String>,
        grant_revision: u32,
        stream_id: impl Into<String>,
        policy: SendPolicy,
        authorized: bool,
    ) -> Self {
        Self {
            subscription_id: subscription_id.into(),
            grant_id: grant_id.into(),
            grant_revision,
            stream_id: stream_id.into(),
            policy,
            path: None,
            authorized,
            connected: false,
            offline: false,
            reconcile_mode: false,
            resync_required: false,
            snapshot_request_pending: false,
            last_valid_rx_at_ms: None,
            last_heartbeat_sent_at_ms: None,
            last_applied_watermark: 0,
            last_applied_range_id: 0,
            last_progress_at_ms: None,
            last_review_prompt_at_ms: None,
        }
    }

    pub fn connect(&mut self, now_ms: u64, path: Option<ObservedPath>) {
        self.connected = true;
        self.offline = false;
        self.path = path;
        self.last_valid_rx_at_ms = Some(now_ms);
        self.last_heartbeat_sent_at_ms = Some(now_ms);
        self.reconcile_mode = true;
        self.resync_required = true;
    }

    pub fn disconnect(&mut self) {
        self.connected = false;
        self.snapshot_request_pending = false;
    }

    pub fn begin_reconnect(&mut self, now_ms: u64, path: Option<ObservedPath>) -> ReconnectPlan {
        self.connect(now_ms, path);
        ReconnectPlan {
            request_snapshot: true,
            suppress_historical_notifications: true,
            keep_local_pending_projection: true,
        }
    }

    pub fn restore_cursor(&mut self, cursor: &CursorState) {
        self.last_applied_watermark = cursor.watermark;
        self.last_applied_range_id = cursor.last_range_id;
        self.grant_id = cursor.grant_id.clone();
        self.grant_revision = cursor.grant_revision;
    }

    pub fn set_path(&mut self, path: Option<ObservedPath>) -> Result<(), PauseReason> {
        self.path = path;
        self.frame_gate()
    }

    pub fn set_policy(&mut self, policy: SendPolicy) -> Result<(), PauseReason> {
        self.policy = policy;
        self.frame_gate()
    }

    pub fn set_authorized(&mut self, authorized: bool) -> Result<(), PauseReason> {
        self.authorized = authorized;
        self.frame_gate()
    }

    pub fn frame_gate(&self) -> Result<(), PauseReason> {
        if !self.authorized {
            return Err(PauseReason::NotAuthorized);
        }
        let Some(path) = self.path else {
            return Err(PauseReason::NoActivePath);
        };
        match self.policy {
            SendPolicy::FollowOpenuu => {
                if path == ObservedPath::Unknown {
                    Err(PauseReason::PathUnknown)
                } else {
                    Ok(())
                }
            }
            SendPolicy::DirectOnly => match path {
                ObservedPath::LanDirect | ObservedPath::PublicDirect => Ok(()),
                ObservedPath::Relay => Err(PauseReason::RelayOnly),
                ObservedPath::Unknown => Err(PauseReason::PathUnknown),
            },
        }
    }

    pub fn pause_reason(&self) -> Option<PauseReason> {
        self.frame_gate().err()
    }

    pub fn is_paused(&self) -> bool {
        self.pause_reason().is_some()
    }

    pub fn is_offline(&self, now_ms: u64) -> bool {
        self.last_valid_rx_at_ms
            .is_none_or(|last| now_ms.saturating_sub(last) >= OFFLINE_AFTER_MS)
    }

    pub fn is_offline_latched(&self) -> bool {
        self.offline
    }

    pub fn is_connected(&self) -> bool {
        self.connected
    }

    pub fn watermark(&self) -> u64 {
        self.last_applied_watermark
    }

    pub fn last_range_id(&self) -> u64 {
        self.last_applied_range_id
    }

    pub fn poll_actions(&mut self, now_ms: u64) -> Vec<SyncAction> {
        let mut actions = Vec::new();
        if !self.connected {
            return actions;
        }
        if self.resync_required && !self.snapshot_request_pending {
            actions.push(SyncAction::RequestSnapshot {
                reason: "cursor_gap",
                suppress_historical_notifications: true,
            });
            self.snapshot_request_pending = true;
        }
        if self.frame_gate().is_ok() {
            let heartbeat_due = self
                .last_heartbeat_sent_at_ms
                .is_none_or(|last| now_ms.saturating_sub(last) >= HEARTBEAT_INTERVAL_MS);
            if heartbeat_due {
                actions.push(SyncAction::SendHeartbeat { sent_at_ms: now_ms });
            }
        }
        if !self.offline
            && self
                .last_valid_rx_at_ms
                .is_some_and(|last| now_ms.saturating_sub(last) >= OFFLINE_AFTER_MS)
        {
            self.offline = true;
            actions.push(SyncAction::MarkOffline {
                since_ms: self.last_valid_rx_at_ms.unwrap_or(now_ms),
            });
        }
        actions
    }

    pub fn mark_heartbeat_sent(&mut self, now_ms: u64) {
        self.last_heartbeat_sent_at_ms = Some(now_ms);
    }

    pub fn heartbeat_for_send(&mut self, now_ms: u64) -> Result<u64, SyncError> {
        self.frame_gate().map_err(SyncError::Paused)?;
        if !self.connected {
            return Err(SyncError::NotConnected);
        }
        self.mark_heartbeat_sent(now_ms);
        Ok(now_ms)
    }

    pub fn on_valid_response(
        &mut self,
        now_ms: u64,
        watermark: u64,
        range_id: u64,
    ) -> Result<(), SyncError> {
        self.frame_gate().map_err(SyncError::Paused)?;
        self.last_valid_rx_at_ms = Some(now_ms);
        self.offline = false;
        self.last_applied_watermark = self.last_applied_watermark.max(watermark);
        self.last_applied_range_id = self.last_applied_range_id.max(range_id);
        Ok(())
    }

    pub fn apply_snapshot(
        &mut self,
        store: &mut Store,
        context: &StreamContext,
        snapshot: &Snapshot,
        now_ms: u64,
    ) -> Result<ApplyResult, SyncError> {
        self.frame_gate().map_err(SyncError::Paused)?;
        let result = store.apply_snapshot(context, snapshot, now_ms)?;
        self.last_valid_rx_at_ms = Some(now_ms);
        self.offline = false;
        self.last_applied_watermark = result.watermark;
        self.last_applied_range_id = snapshot.watermark;
        self.reconcile_mode = false;
        self.resync_required = false;
        self.snapshot_request_pending = false;
        Ok(result)
    }

    pub fn apply_delta(
        &mut self,
        store: &mut Store,
        context: &StreamContext,
        delta: &Delta,
        now_ms: u64,
    ) -> Result<ApplyResult, SyncError> {
        self.frame_gate().map_err(SyncError::Paused)?;
        let mode = if self.reconcile_mode {
            ApplyMode::Reconcile
        } else {
            ApplyMode::Live
        };
        match store.apply_delta(context, delta, mode, now_ms) {
            Ok(result) => {
                self.last_valid_rx_at_ms = Some(now_ms);
                self.offline = false;
                self.last_applied_watermark = result.watermark;
                self.last_applied_range_id = self.last_applied_range_id.max(delta.range_id);
                Ok(result)
            }
            Err(StoreError::ResyncRequired(_)) => {
                self.resync_required = true;
                self.snapshot_request_pending = false;
                Err(SyncError::ResyncRequired)
            }
            Err(error) => Err(SyncError::Store(error)),
        }
    }

    pub fn ack_after_commit(&self, range_id: u64, watermark: u64) -> Ack {
        Ack {
            range_id,
            watermark,
            persisted: true,
        }
    }

    pub fn note_projection_progress(&mut self, projection: &TaskProjection) {
        let latest = self
            .last_progress_at_ms
            .unwrap_or(0)
            .max(projection.last_progress_at_ms);
        self.last_progress_at_ms = Some(latest);
    }

    pub fn review_prompt_due(
        &mut self,
        now_ms: u64,
        projection: &TaskProjection,
    ) -> Option<Notification> {
        if projection.phase.is_terminal() {
            return None;
        }
        self.note_projection_progress(projection);
        let last_progress = projection.last_progress_at_ms;
        if now_ms.saturating_sub(last_progress) < REVIEW_STALL_MS {
            return None;
        }
        if self
            .last_review_prompt_at_ms
            .is_some_and(|last| now_ms.saturating_sub(last) < REVIEW_STALL_MS)
        {
            return None;
        }
        self.last_review_prompt_at_ms = Some(now_ms);
        Some(Notification {
            dedupe_key: format!(
                "{}|{}|{}|review|60m",
                projection.host_alias, projection.canonical_session_id, projection.turn_id
            )
            .chars()
            .take(256)
            .collect(),
            kind: crate::model::NotificationKind::NeedsReview,
            task_id: projection.task_id.clone(),
            created_at_ms: now_ms,
            actionable: false,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::{
        AuthContext, Direction, GrantRequest, NegotiatedCapabilities, Purpose, STATUS_READ_SCOPE,
    };
    use crate::model::{
        Confidence, Delta, Phase, Snapshot, SourceHealth, SourceHealthStatus, SourceKind,
        TaskProjection, WaitReason,
    };
    use tempfile::tempdir;

    fn projection(phase: Phase, updated_at_ms: u64) -> TaskProjection {
        let wait_reason = match phase {
            Phase::WaitingApproval => WaitReason::Approval,
            Phase::WaitingInput => WaitReason::UserInput,
            _ => WaitReason::Unspecified,
        };
        TaskProjection {
            task_id: "task-1".into(),
            canonical_session_id: "session-1".into(),
            turn_id: "turn-1".into(),
            source: SourceKind::Codex,
            host_alias: "Home Mac".into(),
            project_alias: "示例项目".into(),
            session_alias: "会话 1".into(),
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

    fn snapshot() -> Snapshot {
        Snapshot {
            stream_id: "stream-1".into(),
            watermark: 10,
            earliest_replayable: 1,
            generated_at_ms: 10_000,
            sources: vec![SourceHealth {
                source: SourceKind::Codex,
                status: SourceHealthStatus::Ok,
                host_version: "codex 0.172.0".into(),
                coverage: "loaded turns".into(),
                confidence: Confidence::Confirmed,
                observed_at_ms: 9_900,
            }],
            records: vec![projection(Phase::Running, 11_000)],
        }
    }

    fn session() -> SyncSession {
        SyncSession::new(
            "sub-1",
            "grant-1",
            1,
            "stream-1",
            SendPolicy::FollowOpenuu,
            true,
        )
    }

    #[test]
    fn follow_openuu_allows_relay_while_direct_only_pauses_immediately() {
        let mut session = session();
        session.connect(1_000, Some(ObservedPath::Relay));
        assert!(session.frame_gate().is_ok());
        assert_eq!(session.heartbeat_for_send(16_000).unwrap(), 16_000);

        assert_eq!(session.set_policy(SendPolicy::DirectOnly), Err(PauseReason::RelayOnly));
        assert!(session.is_paused());
        assert!(matches!(
            session.heartbeat_for_send(31_000),
            Err(SyncError::Paused(PauseReason::RelayOnly))
        ));
        assert!(session.poll_actions(31_000).iter().all(|action| {
            !matches!(action, SyncAction::SendHeartbeat { .. })
        }));

        assert_eq!(session.set_path(Some(ObservedPath::PublicDirect)), Ok(()));
        assert!(session.poll_actions(31_000).contains(&SyncAction::SendHeartbeat {
            sent_at_ms: 31_000
        }));
    }

    #[test]
    fn direct_only_stops_on_path_downgrade_and_requires_reconcile_on_recovery() {
        let mut session = session();
        session.set_policy(SendPolicy::DirectOnly).ok();
        session.connect(1_000, Some(ObservedPath::LanDirect));
        assert!(session.frame_gate().is_ok());
        assert_eq!(
            session.set_path(Some(ObservedPath::Relay)),
            Err(PauseReason::RelayOnly)
        );
        assert!(matches!(
            session.on_valid_response(2_000, 12, 12),
            Err(SyncError::Paused(PauseReason::RelayOnly))
        ));
        assert_eq!(session.watermark(), 0);

        let plan = session.begin_reconnect(3_000, Some(ObservedPath::PublicDirect));
        assert!(plan.request_snapshot);
        assert!(plan.suppress_historical_notifications);
        assert!(session.frame_gate().is_ok());
        let actions = session.poll_actions(3_000);
        assert!(actions.iter().any(|action| {
            matches!(
                action,
                SyncAction::RequestSnapshot {
                    suppress_historical_notifications: true,
                    ..
                }
            )
        }));
    }

    #[test]
    fn heartbeat_is_fifteen_seconds_and_offline_latches_after_forty_five() {
        let mut session = session();
        session.connect(1_000, Some(ObservedPath::Relay));
        assert!(session
            .poll_actions(15_999)
            .iter()
            .all(|action| !matches!(action, SyncAction::SendHeartbeat { .. })));
        assert!(session
            .poll_actions(16_000)
            .contains(&SyncAction::SendHeartbeat { sent_at_ms: 16_000 }));
        session.mark_heartbeat_sent(16_000);
        assert!(session
            .poll_actions(31_000)
            .contains(&SyncAction::SendHeartbeat { sent_at_ms: 31_000 }));
        session.mark_heartbeat_sent(31_000);

        assert!(!session.is_offline(45_999));
        let actions = session.poll_actions(46_000);
        assert!(actions.contains(&SyncAction::MarkOffline { since_ms: 1_000 }));
        assert!(session.is_offline_latched());
        assert!(session.is_offline(46_000));
        assert!(session
            .poll_actions(46_001)
            .iter()
            .all(|action| !matches!(action, SyncAction::MarkOffline { .. })));

        session.on_valid_response(47_000, 12, 12).unwrap();
        assert!(!session.is_offline_latched());
        assert!(!session.is_offline(47_000));
    }

    #[test]
    fn snapshot_and_reconnect_reconcile_do_not_replay_terminal_notifications() {
        let dir = tempdir().unwrap();
        let mut store = Store::open(dir.path().join("monitor.sqlite")).unwrap();
        let auth = AuthContext {
            local_device_id: "host-1".into(),
            peer_device_id: "observer-1".into(),
            peer_paired: true,
            host_generation: 7,
            negotiated: Some(NegotiatedCapabilities::m1()),
        };
        let request = GrantRequest {
            device_id: "observer-1".into(),
            direction: Direction::HostToObserver,
            purpose: Purpose::StatusProjection,
            expected_revision: 0,
            expires_at_ms: 100_000,
            scopes: vec![STATUS_READ_SCOPE.into()],
            nonce: vec![4; 16],
        };
        let grant = store
            .approve_and_save_grant(&auth, &request, 1_000)
            .unwrap();
        let ctx = StreamContext {
            host_id: "host-1".into(),
            subscription_id: "sub-1".into(),
            host_generation: 7,
            grant_id: grant.grant_id.clone(),
            grant_revision: grant.revision,
            now_ms: 20_000,
        };
        let mut session = SyncSession::new(
            "sub-1",
            &grant.grant_id,
            grant.revision,
            "stream-1",
            SendPolicy::FollowOpenuu,
            true,
        );
        session.connect(10_000, Some(ObservedPath::Relay));
        let snap = snapshot();
        let first = session
            .apply_snapshot(&mut store, &ctx, &snap, 20_000)
            .unwrap();
        assert!(first.applied);
        assert_eq!(session.watermark(), 10);

        let delta = Delta {
            stream_id: "stream-1".into(),
            range_id: 11,
            watermark: 11,
            observed_at_ms: 21_000,
            sources: Vec::new(),
            upserted: vec![projection(Phase::Completed, 12_000)],
            resolved_task_ids: Vec::new(),
            notifications: Vec::new(),
        };
        let plan = session.begin_reconnect(22_000, Some(ObservedPath::Relay));
        assert!(plan.suppress_historical_notifications);
        let result = session
            .apply_delta(&mut store, &ctx, &delta, 23_000)
            .unwrap();
        assert!(result.enqueued_notifications.is_empty());
        assert!(store.notifications(Some("pending")).unwrap().is_empty());
    }

    #[test]
    fn watchdog_prompts_review_once_without_marking_terminal() {
        let mut session = session();
        let record = projection(Phase::Running, 100_000);
        assert!(session.review_prompt_due(100_000 + REVIEW_STALL_MS - 1, &record).is_none());
        let first = session
            .review_prompt_due(100_000 + REVIEW_STALL_MS, &record)
            .unwrap();
        assert_eq!(first.kind, crate::model::NotificationKind::NeedsReview);
        assert!(!record.phase.is_terminal());
        assert!(session
            .review_prompt_due(100_000 + REVIEW_STALL_MS + 1_000, &record)
            .is_none());
    }
}
