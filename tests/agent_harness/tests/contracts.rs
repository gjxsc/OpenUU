use agent_monitor::auth::GrantRecord;
use agent_monitor::harness::{
    issue_m1_grant, projection, stream_context, FakeNetwork, HostEvent, ObserverEndpoint,
    ScriptedHostSource, WireFrame,
};
use agent_monitor::model::{Delta, NotificationKind, Phase, Snapshot};
use agent_monitor::store::Store;
use agent_monitor::sync::{ObservedPath, SendPolicy, SyncError, SyncAction};
use tempfile::tempdir;

fn observer_with_grant(
    path: &std::path::Path,
    policy: SendPolicy,
) -> (Store, GrantRecord, ObserverEndpoint) {
    let mut setup = Store::open(path).unwrap();
    let grant = issue_m1_grant(&mut setup, "host-1", "observer-1", 7, 1_000).unwrap();
    drop(setup);
    let endpoint =
        ObserverEndpoint::open_file(path, "sub-1", &grant, "stream-1", policy).unwrap();
    let store = Store::open(path).unwrap();
    (store, grant, endpoint)
}

fn snapshot(host: &ScriptedHostSource, generated_at_ms: u64) -> Snapshot {
    host.snapshot(generated_at_ms)
}

#[test]
fn replay_run_wait_done_is_ordered_and_deduplicated() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("observer.sqlite");
    let (_check, grant, mut observer) = observer_with_grant(&path, SendPolicy::FollowOpenuu);
    let mut host = ScriptedHostSource::new("host-1", "stream-1", 10);
    let ctx = stream_context("host-1", "sub-1", 7, &grant, 1_000);
    observer
        .session
        .connect(1_000, Some(ObservedPath::LanDirect));
    let base = snapshot(&host, 1_000);
    observer.apply_snapshot(&ctx, &base, 1_000).unwrap();

    let run = host.emit(
        HostEvent::Upsert {
            projection: projection("task-1", "turn-1", Phase::Running, 2_000),
            notifications: Vec::new(),
        },
        2_000,
    );
    let wait = host.emit(
        HostEvent::Upsert {
            projection: projection("task-1", "turn-1", Phase::WaitingApproval, 3_000),
            notifications: Vec::new(),
        },
        3_000,
    );
    let done = host.emit(
        HostEvent::Upsert {
            projection: projection("task-1", "turn-1", Phase::Completed, 4_000),
            notifications: Vec::new(),
        },
        4_000,
    );

    let mut network = FakeNetwork::new(ObservedPath::LanDirect);
    network.duplicate_next(1);
    network.send(WireFrame::Delta(run.clone()), 2_000);
    network.send(WireFrame::Delta(wait.clone()), 3_000);
    network.send(WireFrame::Delta(done.clone()), 4_000);
    for (_, frame) in network.take_due(5_000) {
        if let WireFrame::Delta(delta) = frame {
            let _ = observer.apply_delta(&ctx, &delta, 5_000);
        }
    }
    assert_eq!(observer.store.task("task-1").unwrap().unwrap().projection.phase, Phase::Completed);
    let notifications = observer.store.notifications(None).unwrap();
    assert_eq!(notifications.len(), 2);
    assert_eq!(notifications[0].notification.kind, NotificationKind::Waiting);
    assert_eq!(notifications[1].notification.kind, NotificationKind::Completed);
    assert_eq!(observer.deliver_pending_notifications(5_100).unwrap(), 2);
    assert_eq!(host.callback_log.native_write_actions(), 0);
}

#[test]
fn relay_only_direct_blocks_then_direct_restore_reconciles() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("observer.sqlite");
    let (_check, grant, mut observer) = observer_with_grant(&path, SendPolicy::DirectOnly);
    let ctx = stream_context("host-1", "sub-1", 7, &grant, 1_000);
    let mut network = FakeNetwork::new(ObservedPath::Relay);
    observer
        .session
        .connect(1_000, Some(ObservedPath::Relay));
    assert!(matches!(
        observer.session.heartbeat_for_send(16_000),
        Err(SyncError::Paused(_))
    ));
    assert!(network.pending() == 0);

    network.reconnect(ObservedPath::PublicDirect);
    let plan = observer
        .session
        .begin_reconnect(20_000, Some(ObservedPath::PublicDirect));
    assert!(plan.request_snapshot);
    let mut host = ScriptedHostSource::new("host-1", "stream-1", 10);
    host.emit(
        HostEvent::Upsert {
            projection: projection("task-1", "turn-1", Phase::Completed, 15_000),
            notifications: Vec::new(),
        },
        15_000,
    );
    let snap = snapshot(&host, 21_000);
    network.send(WireFrame::Snapshot(snap.clone()), 20_000);
    let due = network.take_due(21_000);
    assert_eq!(due.len(), 1);
    if let (_, WireFrame::Snapshot(received)) = &due[0] {
        let result = observer.apply_snapshot(&ctx, received, 21_000).unwrap();
        assert_eq!(result.suppressed_historical_notifications, 1);
    }
    assert_eq!(observer.session.watermark(), 11);
    assert!(!observer.session.is_paused());
    assert!(observer.store.notifications(Some("pending")).unwrap().is_empty());
}

#[test]
fn follow_openuu_exchanges_subscription_events_over_relay_semantics() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("observer.sqlite");
    let (_check, grant, mut observer) = observer_with_grant(&path, SendPolicy::FollowOpenuu);
    let ctx = stream_context("host-1", "sub-1", 7, &grant, 1_000);
    let mut host = ScriptedHostSource::new("host-1", "stream-1", 10);
    let mut network = FakeNetwork::new(ObservedPath::Relay);
    observer
        .session
        .connect(1_000, Some(ObservedPath::Relay));
    assert!(observer.session.heartbeat_for_send(16_000).is_ok());

    let snapshot = snapshot(&host, 1_000);
    network.send(WireFrame::Snapshot(snapshot.clone()), 1_000);
    let due = network.take_due(1_000);
    assert_eq!(due.len(), 1);
    if let (_, WireFrame::Snapshot(received)) = &due[0] {
        observer.apply_snapshot(&ctx, received, 1_000).unwrap();
    }

    let delta = host.emit(
        HostEvent::Upsert {
            projection: projection("task-1", "turn-1", Phase::Running, 2_000),
            notifications: Vec::new(),
        },
        2_000,
    );
    network.send(WireFrame::Delta(delta.clone()), 2_000);
    let due = network.take_due(2_000);
    assert_eq!(due.len(), 1);
    if let (_, WireFrame::Delta(received)) = &due[0] {
        let result = observer.apply_delta(&ctx, received, 2_000).unwrap();
        assert!(result.applied);
    }
    assert_eq!(network.relay_delivery_marks(), 2);
    assert_eq!(
        observer.store.task("task-1").unwrap().unwrap().projection.phase,
        Phase::Running
    );
}

#[test]
fn reorder_gap_requests_snapshot_and_crash_reopen_keeps_cursor() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("observer.sqlite");
    let (_check, grant, mut observer) = observer_with_grant(&path, SendPolicy::FollowOpenuu);
    let ctx = stream_context("host-1", "sub-1", 7, &grant, 1_000);
    observer
        .session
        .connect(1_000, Some(ObservedPath::LanDirect));
    let mut host = ScriptedHostSource::new("host-1", "stream-1", 10);
    let snap = snapshot(&host, 1_000);
    observer.apply_snapshot(&ctx, &snap, 1_000).unwrap();
    let mut network = FakeNetwork::new(ObservedPath::LanDirect);
    let first = host.emit(
        HostEvent::Upsert {
            projection: projection("task-1", "turn-1", Phase::Running, 2_000),
            notifications: Vec::new(),
        },
        2_000,
    );
    let second = host.emit(
        HostEvent::Upsert {
            projection: projection("task-1", "turn-1", Phase::Completed, 3_000),
            notifications: Vec::new(),
        },
        3_000,
    );
    network.reorder_next();
    network.send(WireFrame::Delta(first.clone()), 2_000);
    network.send(WireFrame::Delta(second.clone()), 3_000);
    let due = network.take_due(3_000);
    assert!(matches!(
        observer.apply_delta(
            &ctx,
            match &due[0].1 {
                WireFrame::Delta(delta) => delta,
                _ => panic!("expected delta"),
            },
            3_000,
        ),
        Err(SyncError::ResyncRequired)
    ));
    assert!(observer
        .session
        .poll_actions(3_000)
        .iter()
        .any(|action| matches!(action, SyncAction::RequestSnapshot { .. })));

    let reopened = observer
        .reopen(4_000, Some(ObservedPath::LanDirect))
        .unwrap();
    assert_eq!(reopened.session.watermark(), 10);
    assert_eq!(reopened.store.load_grants().unwrap().records().count(), 1);
    let mut reopened = reopened;
    let duplicate = reopened.apply_delta(&ctx, &first, 4_100).unwrap();
    assert!(duplicate.applied);
    let duplicate_again = reopened.apply_delta(&ctx, &first, 4_200).unwrap();
    assert!(duplicate_again.duplicate);
}

#[test]
fn harness_types_do_not_need_network_or_private_session_data() {
    let delta = Delta {
        stream_id: "stream-1".into(),
        range_id: 11,
        watermark: 11,
        observed_at_ms: 1,
        sources: Vec::new(),
        upserted: vec![projection("task-1", "turn-1", Phase::Running, 1)],
        resolved_task_ids: Vec::new(),
        notifications: Vec::new(),
    };
    assert!(delta.validate().is_ok());
}
