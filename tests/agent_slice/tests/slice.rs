use std::fs;
use std::path::{Path, PathBuf};

use agent_monitor::harness::{
    issue_m1_grant, stream_context, FakeNetwork, FakeRemoteSession, ObserverEndpoint, WireFrame,
};
use agent_monitor::model::{
    Confidence as MonitorConfidence, Delta as MonitorDelta, NotificationKind, Phase,
    Snapshot as MonitorSnapshot, SourceHealth as MonitorSourceHealth, SourceHealthStatus,
    SourceKind as MonitorSourceKind, TaskProjection, WaitReason,
};
use agent_monitor::store::{Store, StoreError};
use agent_monitor::sync::{ObservedPath, SendPolicy};
use agent_providers::codex::{parse_hook_event, CodexAdapter};
use agent_providers::redact::opaque_ref;
use agent_providers::{
    EvidenceConfidence, ObservedPhase, SourceAdapter, SourceCoverage, SourceDelta, SourceEvent,
    SourceHealth as ProviderSourceHealth, SourceKind as ProviderSourceKind, SourceSnapshot,
    TurnObservation, WaitKind,
};
use openuu_core::agent_wire::{
    decode_agent_control_payload, encode_agent_control, AGENT_PROTOCOL_VERSION,
};
use openuu_core::protocol::pb;
use serde_json::json;

const RUN_WAIT_COMPLETE_FIXTURE: &str = include_str!("../fixtures/codex/run_wait_complete.json");

fn monitor_source_kind(source: ProviderSourceKind) -> MonitorSourceKind {
    match source {
        ProviderSourceKind::Codex => MonitorSourceKind::Codex,
        ProviderSourceKind::Orca => MonitorSourceKind::Orca,
        ProviderSourceKind::Claude => MonitorSourceKind::Claude,
        ProviderSourceKind::Antigravity => MonitorSourceKind::Antigravity,
    }
}

fn monitor_phase(phase: ObservedPhase) -> Phase {
    match phase {
        ObservedPhase::Loaded => Phase::Loaded,
        ObservedPhase::Running => Phase::Running,
        ObservedPhase::WaitingApproval => Phase::WaitingApproval,
        ObservedPhase::WaitingInput => Phase::WaitingInput,
        ObservedPhase::Blocked => Phase::Unknown,
        ObservedPhase::Background => Phase::Background,
        ObservedPhase::Completed => Phase::Completed,
        ObservedPhase::Failed => Phase::Failed,
        ObservedPhase::StoppedUnconfirmed => Phase::StoppedUnconfirmed,
        ObservedPhase::Cancelled => Phase::Cancelled,
        ObservedPhase::Limited => Phase::Limited,
        ObservedPhase::Unknown => Phase::Unknown,
    }
}

fn monitor_confidence(confidence: EvidenceConfidence) -> MonitorConfidence {
    match confidence {
        EvidenceConfidence::Confirmed => MonitorConfidence::Confirmed,
        EvidenceConfidence::DirectObservation => MonitorConfidence::Reported,
        EvidenceConfidence::Inferred => MonitorConfidence::Inferred,
        EvidenceConfidence::Unknown => MonitorConfidence::Unknown,
    }
}

fn monitor_health_status(health: ProviderSourceHealth) -> SourceHealthStatus {
    match health {
        ProviderSourceHealth::Ok => SourceHealthStatus::Ok,
        ProviderSourceHealth::Degraded => SourceHealthStatus::Degraded,
        ProviderSourceHealth::Unavailable
        | ProviderSourceHealth::PermissionDenied
        | ProviderSourceHealth::NoTrustedSource => SourceHealthStatus::Offline,
        ProviderSourceHealth::UnsupportedVersion => SourceHealthStatus::Unsupported,
        ProviderSourceHealth::Unknown => SourceHealthStatus::Unknown,
    }
}

fn coverage_label(coverage: &SourceCoverage) -> String {
    let state = if coverage.truncated {
        "truncated"
    } else if coverage.complete {
        "complete"
    } else {
        "partial"
    };
    format!("{} {state}", coverage.interface)
}

fn monitor_source_health(
    source: ProviderSourceKind,
    health: ProviderSourceHealth,
    version: Option<&str>,
    coverage: &SourceCoverage,
    observed_at_ms: u64,
    confidence: EvidenceConfidence,
) -> MonitorSourceHealth {
    let host_version = version
        .filter(|value| !value.is_empty())
        .map(|value| format!("{} {value}", source.as_str()))
        .unwrap_or_else(|| format!("{} unknown", source.as_str()));
    MonitorSourceHealth {
        source: monitor_source_kind(source),
        status: monitor_health_status(health),
        host_version,
        coverage: coverage_label(coverage),
        confidence: monitor_confidence(confidence),
        observed_at_ms,
    }
}

fn monitor_health_for_observation(observation: &TurnObservation) -> MonitorSourceHealth {
    monitor_source_health(
        observation.source,
        observation.source_health,
        observation.source_version.as_deref(),
        &observation.coverage,
        observation.observed_at_ms,
        observation.confidence,
    )
}

fn monitor_wait_reason(observation: &TurnObservation, phase: Phase) -> WaitReason {
    match phase {
        Phase::WaitingApproval => WaitReason::Approval,
        Phase::WaitingInput => WaitReason::UserInput,
        _ => match observation.wait_kind {
            Some(WaitKind::Blocked | WaitKind::Limit) => WaitReason::HostLimitation,
            _ => WaitReason::Unspecified,
        },
    }
}

fn convert_turn_observation(observation: &TurnObservation, host_alias: &str) -> TaskProjection {
    let phase = monitor_phase(observation.phase);
    let correlation_key = observation.correlation_key();
    let canonical_session_id = opaque_ref("session", "monitor-canonical-session", &correlation_key);
    let task_id = format!(
        "task:{canonical_session_id}:{}",
        opaque_ref("turn", "monitor-task-turn", &observation.turn_ref)
    );
    let observed_at_ms = observation.observed_at_ms;
    let updated_at_ms = observation
        .source_updated_at_ms
        .unwrap_or(observed_at_ms)
        .max(observed_at_ms);
    let last_progress_at_ms = observation
        .source_updated_at_ms
        .map(|updated_at_ms| updated_at_ms.min(observed_at_ms))
        .unwrap_or(observed_at_ms);
    let projection = TaskProjection {
        task_id,
        canonical_session_id,
        turn_id: observation.turn_ref.clone(),
        source: monitor_source_kind(observation.source),
        host_alias: host_alias.to_string(),
        project_alias: observation
            .project_alias
            .clone()
            .unwrap_or_else(|| "General".to_string()),
        session_alias: observation.safe_alias.clone(),
        phase,
        wait_reason: monitor_wait_reason(observation, phase),
        confidence: monitor_confidence(observation.confidence),
        coverage: coverage_label(&observation.coverage),
        observed_at_ms,
        updated_at_ms,
        last_progress_at_ms,
        actionable: phase.is_waiting(),
        stale: false,
    };
    projection
        .validate()
        .expect("converted task projection must validate");
    projection
}

fn convert_snapshot(
    source_snapshot: &SourceSnapshot,
    host_alias: &str,
    watermark: u64,
) -> MonitorSnapshot {
    let first_observation = source_snapshot.observations.first();
    let version = first_observation.and_then(|observation| observation.source_version.as_deref());
    let confidence = first_observation
        .map_or(EvidenceConfidence::DirectObservation, |observation| {
            observation.confidence
        });
    let source_health = monitor_source_health(
        source_snapshot.source,
        source_snapshot.health,
        version,
        &source_snapshot.coverage,
        source_snapshot.observed_at_ms,
        confidence,
    );
    let snapshot = MonitorSnapshot {
        stream_id: source_snapshot.stream_id.clone(),
        watermark,
        earliest_replayable: watermark,
        generated_at_ms: source_snapshot.observed_at_ms,
        sources: vec![source_health],
        records: source_snapshot
            .observations
            .iter()
            .map(|observation| convert_turn_observation(observation, host_alias))
            .collect(),
    };
    snapshot
        .validate()
        .expect("converted snapshot must validate");
    snapshot
}

fn convert_event_delta(
    source_delta: &SourceDelta,
    event: &SourceEvent,
    host_alias: &str,
    range_id: u64,
) -> MonitorDelta {
    let projection = convert_turn_observation(&event.observation, host_alias);
    let delta = MonitorDelta {
        stream_id: source_delta.stream_id.clone(),
        range_id,
        watermark: range_id,
        observed_at_ms: event.observation.observed_at_ms,
        sources: vec![monitor_health_for_observation(&event.observation)],
        upserted: vec![projection],
        resolved_task_ids: Vec::new(),
        notifications: Vec::new(),
    };
    delta.validate().expect("converted delta must validate");
    delta
}

fn source_to_pb(source: MonitorSourceKind) -> pb::AgentSourceKind {
    match source {
        MonitorSourceKind::Codex => pb::AgentSourceKind::AgentSourceCodex,
        MonitorSourceKind::Orca => pb::AgentSourceKind::AgentSourceOrca,
        MonitorSourceKind::Claude => pb::AgentSourceKind::AgentSourceClaude,
        MonitorSourceKind::Antigravity => pb::AgentSourceKind::AgentSourceAntigravity,
    }
}

fn source_from_pb(source: pb::AgentSourceKind) -> MonitorSourceKind {
    match source {
        pb::AgentSourceKind::AgentSourceCodex => MonitorSourceKind::Codex,
        pb::AgentSourceKind::AgentSourceOrca => MonitorSourceKind::Orca,
        pb::AgentSourceKind::AgentSourceClaude => MonitorSourceKind::Claude,
        pb::AgentSourceKind::AgentSourceAntigravity => MonitorSourceKind::Antigravity,
        pb::AgentSourceKind::AgentSourceUnspecified => panic!("unspecified source"),
    }
}

fn phase_to_pb(phase: Phase) -> pb::AgentPhase {
    match phase {
        Phase::Loaded => pb::AgentPhase::Loaded,
        Phase::Running => pb::AgentPhase::Running,
        Phase::WaitingApproval => pb::AgentPhase::WaitingApproval,
        Phase::WaitingInput => pb::AgentPhase::WaitingInput,
        Phase::Background => pb::AgentPhase::Background,
        Phase::Completed => pb::AgentPhase::Completed,
        Phase::Failed => pb::AgentPhase::Failed,
        Phase::Cancelled => pb::AgentPhase::Cancelled,
        Phase::Limited => pb::AgentPhase::Limited,
        Phase::StoppedUnconfirmed => pb::AgentPhase::StoppedUnconfirmed,
        Phase::Unknown => pb::AgentPhase::Unknown,
    }
}

fn phase_from_pb(phase: pb::AgentPhase) -> Phase {
    match phase {
        pb::AgentPhase::Loaded => Phase::Loaded,
        pb::AgentPhase::Running => Phase::Running,
        pb::AgentPhase::WaitingApproval => Phase::WaitingApproval,
        pb::AgentPhase::WaitingInput => Phase::WaitingInput,
        pb::AgentPhase::Background => Phase::Background,
        pb::AgentPhase::Completed => Phase::Completed,
        pb::AgentPhase::Failed => Phase::Failed,
        pb::AgentPhase::Cancelled => Phase::Cancelled,
        pb::AgentPhase::Limited => Phase::Limited,
        pb::AgentPhase::StoppedUnconfirmed => Phase::StoppedUnconfirmed,
        pb::AgentPhase::Unknown => Phase::Unknown,
        pb::AgentPhase::Unspecified => panic!("unspecified phase"),
    }
}

fn wait_reason_to_pb(reason: WaitReason) -> pb::AgentWaitReason {
    match reason {
        WaitReason::Unspecified => pb::AgentWaitReason::AgentWaitUnspecified,
        WaitReason::Approval => pb::AgentWaitReason::AgentWaitApproval,
        WaitReason::UserInput => pb::AgentWaitReason::AgentWaitUserInput,
        WaitReason::Network => pb::AgentWaitReason::AgentWaitNetwork,
        WaitReason::HostLimitation => pb::AgentWaitReason::AgentWaitHostLimitation,
        WaitReason::Unknown => pb::AgentWaitReason::AgentWaitUnknown,
    }
}

fn wait_reason_from_pb(reason: pb::AgentWaitReason) -> WaitReason {
    match reason {
        pb::AgentWaitReason::AgentWaitUnspecified => WaitReason::Unspecified,
        pb::AgentWaitReason::AgentWaitApproval => WaitReason::Approval,
        pb::AgentWaitReason::AgentWaitUserInput => WaitReason::UserInput,
        pb::AgentWaitReason::AgentWaitNetwork => WaitReason::Network,
        pb::AgentWaitReason::AgentWaitHostLimitation => WaitReason::HostLimitation,
        pb::AgentWaitReason::AgentWaitUnknown => WaitReason::Unknown,
    }
}

fn confidence_to_pb(confidence: MonitorConfidence) -> pb::AgentConfidence {
    match confidence {
        MonitorConfidence::Confirmed => pb::AgentConfidence::Confirmed,
        MonitorConfidence::Reported => pb::AgentConfidence::Reported,
        MonitorConfidence::Inferred => pb::AgentConfidence::Inferred,
        MonitorConfidence::Unknown => pb::AgentConfidence::Unknown,
    }
}

fn confidence_from_pb(confidence: pb::AgentConfidence) -> MonitorConfidence {
    match confidence {
        pb::AgentConfidence::Confirmed => MonitorConfidence::Confirmed,
        pb::AgentConfidence::Reported => MonitorConfidence::Reported,
        pb::AgentConfidence::Inferred => MonitorConfidence::Inferred,
        pb::AgentConfidence::Unknown => MonitorConfidence::Unknown,
        pb::AgentConfidence::Unspecified => panic!("unspecified confidence"),
    }
}

fn health_status_to_pb(status: SourceHealthStatus) -> pb::AgentSourceHealthStatus {
    match status {
        SourceHealthStatus::Ok => pb::AgentSourceHealthStatus::AgentSourceHealthOk,
        SourceHealthStatus::Degraded => pb::AgentSourceHealthStatus::AgentSourceHealthDegraded,
        SourceHealthStatus::Offline => pb::AgentSourceHealthStatus::AgentSourceHealthOffline,
        SourceHealthStatus::Unsupported => {
            pb::AgentSourceHealthStatus::AgentSourceHealthUnsupported
        }
        SourceHealthStatus::Unknown => pb::AgentSourceHealthStatus::AgentSourceHealthUnknown,
    }
}

fn health_status_from_pb(status: pb::AgentSourceHealthStatus) -> SourceHealthStatus {
    match status {
        pb::AgentSourceHealthStatus::AgentSourceHealthOk => SourceHealthStatus::Ok,
        pb::AgentSourceHealthStatus::AgentSourceHealthDegraded => SourceHealthStatus::Degraded,
        pb::AgentSourceHealthStatus::AgentSourceHealthOffline => SourceHealthStatus::Offline,
        pb::AgentSourceHealthStatus::AgentSourceHealthUnsupported => {
            SourceHealthStatus::Unsupported
        }
        pb::AgentSourceHealthStatus::AgentSourceHealthUnknown => SourceHealthStatus::Unknown,
        pb::AgentSourceHealthStatus::AgentSourceHealthUnspecified => {
            panic!("unspecified source health status")
        }
    }
}

fn notification_kind_to_pb(kind: NotificationKind) -> pb::AgentNotificationKind {
    match kind {
        NotificationKind::Waiting => pb::AgentNotificationKind::AgentNotificationWaiting,
        NotificationKind::Completed => pb::AgentNotificationKind::AgentNotificationCompleted,
        NotificationKind::Failed => pb::AgentNotificationKind::AgentNotificationFailed,
        NotificationKind::Limited => pb::AgentNotificationKind::AgentNotificationLimited,
        NotificationKind::NeedsReview => pb::AgentNotificationKind::AgentNotificationNeedsReview,
    }
}

fn notification_kind_from_pb(kind: pb::AgentNotificationKind) -> NotificationKind {
    match kind {
        pb::AgentNotificationKind::AgentNotificationWaiting => NotificationKind::Waiting,
        pb::AgentNotificationKind::AgentNotificationCompleted => NotificationKind::Completed,
        pb::AgentNotificationKind::AgentNotificationFailed => NotificationKind::Failed,
        pb::AgentNotificationKind::AgentNotificationLimited => NotificationKind::Limited,
        pb::AgentNotificationKind::AgentNotificationNeedsReview => NotificationKind::NeedsReview,
        pb::AgentNotificationKind::AgentNotificationUnspecified => {
            panic!("unspecified notification kind")
        }
    }
}

fn source_health_to_pb(health: &MonitorSourceHealth) -> pb::AgentSourceHealth {
    pb::AgentSourceHealth {
        source: source_to_pb(health.source) as i32,
        health: health_status_to_pb(health.status) as i32,
        host_version: health.host_version.clone(),
        coverage: health.coverage.clone(),
        confidence: confidence_to_pb(health.confidence) as i32,
        observed_at_ms: health.observed_at_ms,
    }
}

fn source_health_from_pb(health: &pb::AgentSourceHealth) -> MonitorSourceHealth {
    MonitorSourceHealth {
        source: source_from_pb(
            pb::AgentSourceKind::try_from(health.source).expect("valid source enum"),
        ),
        status: health_status_from_pb(
            pb::AgentSourceHealthStatus::try_from(health.health).expect("valid source health enum"),
        ),
        host_version: health.host_version.clone(),
        coverage: health.coverage.clone(),
        confidence: confidence_from_pb(
            pb::AgentConfidence::try_from(health.confidence).expect("valid confidence enum"),
        ),
        observed_at_ms: health.observed_at_ms,
    }
}

fn projection_to_pb(projection: &TaskProjection) -> pb::AgentTaskProjection {
    pb::AgentTaskProjection {
        task_id: projection.task_id.clone(),
        canonical_session_id: projection.canonical_session_id.clone(),
        turn_id: projection.turn_id.clone(),
        source: source_to_pb(projection.source) as i32,
        host_alias: projection.host_alias.clone(),
        project_alias: projection.project_alias.clone(),
        session_alias: projection.session_alias.clone(),
        phase: phase_to_pb(projection.phase) as i32,
        wait_reason: wait_reason_to_pb(projection.wait_reason) as i32,
        confidence: confidence_to_pb(projection.confidence) as i32,
        coverage: projection.coverage.clone(),
        observed_at_ms: projection.observed_at_ms,
        updated_at_ms: projection.updated_at_ms,
        last_progress_at_ms: projection.last_progress_at_ms,
        actionable: projection.actionable,
        stale: projection.stale,
    }
}

fn projection_from_pb(projection: &pb::AgentTaskProjection) -> TaskProjection {
    TaskProjection {
        task_id: projection.task_id.clone(),
        canonical_session_id: projection.canonical_session_id.clone(),
        turn_id: projection.turn_id.clone(),
        source: source_from_pb(
            pb::AgentSourceKind::try_from(projection.source).expect("valid source enum"),
        ),
        host_alias: projection.host_alias.clone(),
        project_alias: projection.project_alias.clone(),
        session_alias: projection.session_alias.clone(),
        phase: phase_from_pb(pb::AgentPhase::try_from(projection.phase).expect("valid phase enum")),
        wait_reason: wait_reason_from_pb(
            pb::AgentWaitReason::try_from(projection.wait_reason).expect("valid wait reason enum"),
        ),
        confidence: confidence_from_pb(
            pb::AgentConfidence::try_from(projection.confidence).expect("valid confidence enum"),
        ),
        coverage: projection.coverage.clone(),
        observed_at_ms: projection.observed_at_ms,
        updated_at_ms: projection.updated_at_ms,
        last_progress_at_ms: projection.last_progress_at_ms,
        actionable: projection.actionable,
        stale: projection.stale,
    }
}

fn snapshot_to_pb(snapshot: &MonitorSnapshot) -> pb::AgentSnapshot {
    pb::AgentSnapshot {
        stream_id: snapshot.stream_id.clone(),
        watermark: snapshot.watermark,
        earliest_replayable: snapshot.earliest_replayable,
        generated_at_ms: snapshot.generated_at_ms,
        sources: snapshot.sources.iter().map(source_health_to_pb).collect(),
        records: snapshot.records.iter().map(projection_to_pb).collect(),
    }
}

fn snapshot_from_pb(snapshot: &pb::AgentSnapshot) -> MonitorSnapshot {
    MonitorSnapshot {
        stream_id: snapshot.stream_id.clone(),
        watermark: snapshot.watermark,
        earliest_replayable: snapshot.earliest_replayable,
        generated_at_ms: snapshot.generated_at_ms,
        sources: snapshot.sources.iter().map(source_health_from_pb).collect(),
        records: snapshot.records.iter().map(projection_from_pb).collect(),
    }
}

fn delta_to_pb(delta: &MonitorDelta) -> pb::AgentDelta {
    pb::AgentDelta {
        stream_id: delta.stream_id.clone(),
        range_id: delta.range_id,
        watermark: delta.watermark,
        observed_at_ms: delta.observed_at_ms,
        sources: delta.sources.iter().map(source_health_to_pb).collect(),
        upserted: delta.upserted.iter().map(projection_to_pb).collect(),
        resolved_task_ids: delta.resolved_task_ids.clone(),
        notifications: delta
            .notifications
            .iter()
            .map(|notification| pb::AgentNotification {
                dedupe_key: notification.dedupe_key.clone(),
                kind: notification_kind_to_pb(notification.kind) as i32,
                task_id: notification.task_id.clone(),
                created_at_ms: notification.created_at_ms,
                actionable: notification.actionable,
            })
            .collect(),
    }
}

fn delta_from_pb(delta: &pb::AgentDelta) -> MonitorDelta {
    MonitorDelta {
        stream_id: delta.stream_id.clone(),
        range_id: delta.range_id,
        watermark: delta.watermark,
        observed_at_ms: delta.observed_at_ms,
        sources: delta.sources.iter().map(source_health_from_pb).collect(),
        upserted: delta.upserted.iter().map(projection_from_pb).collect(),
        resolved_task_ids: delta.resolved_task_ids.clone(),
        notifications: delta
            .notifications
            .iter()
            .map(|notification| agent_monitor::model::Notification {
                dedupe_key: notification.dedupe_key.clone(),
                kind: notification_kind_from_pb(
                    pb::AgentNotificationKind::try_from(notification.kind)
                        .expect("valid notification kind enum"),
                ),
                task_id: notification.task_id.clone(),
                created_at_ms: notification.created_at_ms,
                actionable: notification.actionable,
            })
            .collect(),
    }
}

fn snapshot_envelope(
    sequence: u64,
    subscription_id: &str,
    snapshot: &MonitorSnapshot,
) -> pb::AgentMonitorEnvelope {
    pb::AgentMonitorEnvelope {
        protocol_version: AGENT_PROTOCOL_VERSION,
        frame_id: format!("slice-{sequence}"),
        sequence,
        subscription_id: subscription_id.to_string(),
        frame: Some(pb::agent_monitor_envelope::Frame::Snapshot(snapshot_to_pb(
            snapshot,
        ))),
    }
}

fn delta_envelope(
    sequence: u64,
    subscription_id: &str,
    delta: &MonitorDelta,
) -> pb::AgentMonitorEnvelope {
    pb::AgentMonitorEnvelope {
        protocol_version: AGENT_PROTOCOL_VERSION,
        frame_id: format!("slice-{sequence}"),
        sequence,
        subscription_id: subscription_id.to_string(),
        frame: Some(pb::agent_monitor_envelope::Frame::Delta(delta_to_pb(delta))),
    }
}

fn encode_wire_roundtrip(envelope: &pb::AgentMonitorEnvelope) -> (Vec<u8>, WireFrame) {
    let framed = encode_agent_control(envelope).expect("encode agent control frame");
    let payload_length = u32::from_be_bytes([framed[0], framed[1], framed[2], framed[3]]);
    assert_eq!(payload_length as usize, framed.len() - 4);
    let decoded = decode_agent_control_payload(&framed[4..]).expect("decode agent control payload");
    assert_eq!(&decoded, envelope);
    let frame = match decoded
        .frame
        .as_ref()
        .expect("decoded envelope must contain a frame")
    {
        pb::agent_monitor_envelope::Frame::Snapshot(snapshot) => {
            WireFrame::Snapshot(snapshot_from_pb(snapshot))
        }
        pb::agent_monitor_envelope::Frame::Delta(delta) => WireFrame::Delta(delta_from_pb(delta)),
        other => panic!("unexpected wire frame: {other:?}"),
    };
    (framed.to_vec(), frame)
}

fn poll_visible_panel(
    observer: &ObserverEndpoint,
    collapsed: bool,
) -> Result<Option<Vec<TaskProjection>>, StoreError> {
    if collapsed {
        return Ok(None);
    }
    let stored_tasks = observer.store.tasks(false)?;
    Ok(Some(
        stored_tasks
            .into_iter()
            .map(|stored| stored.projection)
            .collect(),
    ))
}

fn contains_subslice(haystack: &[u8], needle: &[u8]) -> bool {
    let needle_len = needle.len();
    !needle.is_empty() && haystack.windows(needle_len).any(|window| window == needle)
}

fn assert_no_forbidden_material(artifacts: &[Vec<u8>], forbidden: &[&str]) {
    for (artifact_index, artifact) in artifacts.iter().enumerate() {
        for secret in forbidden {
            assert!(
                !contains_subslice(artifact, secret.as_bytes()),
                "artifact {artifact_index} leaked forbidden text {secret}"
            );
        }
    }
}

fn extract_declaration_block(source: &str, declaration: &str) -> String {
    let start = source
        .find(declaration)
        .expect("declaration marker must exist");
    let mut brace_depth = 0usize;
    let mut opened = false;
    let mut block = String::new();
    for character in source[start..].chars() {
        block.push(character);
        match character {
            '{' => {
                brace_depth += 1;
                opened = true;
            }
            '}' => {
                brace_depth = brace_depth
                    .checked_sub(1)
                    .expect("declaration braces must balance");
                if opened && brace_depth == 0 {
                    return block;
                }
            }
            _ => {}
        }
    }
    panic!("declaration block did not close");
}

fn assert_swift_panel_isolation() {
    let repo_root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let app_source =
        fs::read_to_string(repo_root.join("apps/macos/Sources/OpenUUApp/App/OpenUUApp.swift"))
            .expect("read OpenUUApp.swift");
    let sidebar_block = extract_declaration_block(&app_source, "enum SidebarTab");
    assert!(!sidebar_block.to_ascii_lowercase().contains("agent"));
    let declared_cases: Vec<&str> = sidebar_block
        .lines()
        .map(str::trim)
        .filter(|line| line.starts_with("case ") && line.contains(" = "))
        .collect();
    assert_eq!(declared_cases.len(), 6);
    for expected_case in [
        "case remoteHome",
        "case deviceList",
        "case linkDiagnostics",
        "case securityPermissions",
        "case networkLogs",
        "case generalSettings",
    ] {
        assert!(
            declared_cases
                .iter()
                .any(|declared_case| declared_case.starts_with(expected_case)),
            "missing sidebar case {expected_case}"
        );
    }

    let workspace_source = fs::read_to_string(
        repo_root.join("apps/macos/Sources/OpenUUApp/Views/WorkspaceMainView.swift"),
    )
    .expect("read WorkspaceMainView.swift");
    assert!(!workspace_source.contains("AgentMonitor"));

    let panel_directory = repo_root.join("apps/macos/Sources/OpenUUApp/Views/AgentMonitorPanel");
    let swift_files: Vec<PathBuf> = fs::read_dir(&panel_directory)
        .expect("read AgentMonitorPanel directory")
        .map(|entry| entry.expect("read panel entry").path())
        .filter(|path| path.extension().and_then(|extension| extension.to_str()) == Some("swift"))
        .collect();
    assert!(!swift_files.is_empty());
    assert!(panel_directory
        .join("AgentMonitorPanelView.swift")
        .is_file());
    let glass_source = fs::read_to_string(panel_directory.join("SystemGlassBackground.swift"))
        .expect("read SystemGlassBackground.swift");
    assert!(glass_source.contains("NSVisualEffectView"));
}

struct SessionSlotState {
    remote_session: FakeRemoteSession,
    remote_occupant: Option<String>,
    agent_stream_active: bool,
    agent_subscription_id: String,
}

impl SessionSlotState {
    fn new(agent_subscription_id: &str) -> Self {
        Self {
            remote_session: FakeRemoteSession::default(),
            remote_occupant: Some("fake-original-remote".to_string()),
            agent_stream_active: true,
            agent_subscription_id: agent_subscription_id.to_string(),
        }
    }

    fn set_fake_remote_open(&mut self, open: bool) {
        if self.remote_session.active {
            assert_eq!(
                self.remote_occupant.as_deref(),
                Some("fake-original-remote")
            );
        } else {
            assert!(self.remote_occupant.is_none());
        }
        self.remote_session.active = open;
        self.remote_session.clipboard_enabled = open;
        self.remote_occupant = open.then(|| "fake-original-remote".to_string());
        self.assert_agent_isolated();
    }

    fn assert_agent_isolated(&self) {
        assert!(self.agent_stream_active);
        assert_ne!(
            self.remote_occupant.as_deref(),
            Some(self.agent_subscription_id.as_str())
        );
    }
}

#[test]
fn codex_replay_to_observer_relay_slice_preserves_notifications_and_privacy() {
    assert_swift_panel_isolation();

    let adapter =
        CodexAdapter::from_replay_json(RUN_WAIT_COMPLETE_FIXTURE).expect("load Codex fixture");
    let probe = adapter.probe();
    assert_eq!(probe.source, ProviderSourceKind::Codex);
    assert_eq!(probe.interface, "codex-app-server-readonly");
    let provider_snapshot = adapter.snapshot().expect("read Codex snapshot");
    assert_eq!(provider_snapshot.observations.len(), 1);
    let initial_observation = &provider_snapshot.observations[0];
    assert_eq!(initial_observation.phase, ObservedPhase::Running);
    assert!(initial_observation.capabilities.read_only);
    assert!(!initial_observation.capabilities.write_enabled);
    assert!(initial_observation.session_ref.starts_with("session:"));
    assert!(initial_observation.turn_ref.starts_with("turn:"));
    assert!(initial_observation
        .correlation
        .as_ref()
        .expect("initial observation correlation")
        .native_session_ref
        .starts_with("native-session:"));

    let provider_delta = adapter
        .subscribe(provider_snapshot.cursor.as_deref())
        .expect("read Codex hook delta");
    assert_eq!(provider_delta.from_cursor, provider_snapshot.cursor);
    assert_eq!(provider_delta.events.len(), 3);
    let running_event = &provider_delta.events[0];
    let waiting_event = &provider_delta.events[1];
    let completed_event = &provider_delta.events[2];
    assert_eq!(running_event.observation.phase, ObservedPhase::Running);
    assert_eq!(
        waiting_event.observation.phase,
        ObservedPhase::WaitingApproval
    );
    assert_eq!(completed_event.observation.phase, ObservedPhase::Completed);
    let waiting_request_ref = waiting_event
        .observation
        .pending_request_ref
        .as_deref()
        .expect("waiting request ref");
    assert!(waiting_request_ref.starts_with("request:"));

    let monitor_snapshot = convert_snapshot(&provider_snapshot, "Local Host", 1);
    assert_eq!(monitor_snapshot.records.len(), 1);
    assert_eq!(monitor_snapshot.records[0].phase, Phase::Running);
    assert_eq!(monitor_snapshot.records[0].validate(), Ok(()));
    let running_delta = convert_event_delta(&provider_delta, running_event, "Local Host", 2);
    let waiting_delta = convert_event_delta(&provider_delta, waiting_event, "Local Host", 3);
    let completed_delta = convert_event_delta(&provider_delta, completed_event, "Local Host", 4);
    assert_eq!(running_delta.upserted[0].phase, Phase::Running);
    assert_eq!(running_delta.upserted[0].updated_at_ms, 10_500);
    assert_eq!(waiting_delta.upserted[0].phase, Phase::WaitingApproval);
    assert!(waiting_delta.upserted[0].actionable);
    assert_eq!(waiting_delta.upserted[0].wait_reason, WaitReason::Approval);
    assert_eq!(completed_delta.upserted[0].phase, Phase::Completed);
    assert!(!completed_delta.upserted[0].actionable);
    assert_eq!(
        waiting_delta.upserted[0].task_id,
        completed_delta.upserted[0].task_id
    );
    assert_eq!(
        running_delta.upserted[0].task_id,
        waiting_delta.upserted[0].task_id
    );
    assert_eq!(
        waiting_delta.upserted[0].canonical_session_id,
        completed_delta.upserted[0].canonical_session_id
    );
    assert_eq!(running_delta.upserted[0].validate(), Ok(()));
    assert_eq!(waiting_delta.upserted[0].validate(), Ok(()));
    assert_eq!(completed_delta.upserted[0].validate(), Ok(()));

    let snapshot_envelope = snapshot_envelope(1, "sub-slice", &monitor_snapshot);
    let running_envelope = delta_envelope(2, "sub-slice", &running_delta);
    let waiting_envelope = delta_envelope(3, "sub-slice", &waiting_delta);
    let completed_envelope = delta_envelope(4, "sub-slice", &completed_delta);
    let (snapshot_bytes, snapshot_frame) = encode_wire_roundtrip(&snapshot_envelope);
    let (running_bytes, running_frame) = encode_wire_roundtrip(&running_envelope);
    let (waiting_bytes, waiting_frame) = encode_wire_roundtrip(&waiting_envelope);
    let (completed_bytes, completed_frame) = encode_wire_roundtrip(&completed_envelope);
    assert_eq!(
        snapshot_frame,
        WireFrame::Snapshot(monitor_snapshot.clone())
    );
    assert_eq!(running_frame, WireFrame::Delta(running_delta.clone()));
    assert_eq!(waiting_frame, WireFrame::Delta(waiting_delta.clone()));
    assert_eq!(completed_frame, WireFrame::Delta(completed_delta.clone()));

    let temporary_directory = tempfile::tempdir().expect("create temporary directory");
    let observer_path = temporary_directory.path().join("observer.sqlite");
    let host_path = temporary_directory.path().join("host.sqlite");
    let mut bootstrap_store = Store::open(&observer_path).expect("open observer bootstrap store");
    let grant = issue_m1_grant(
        &mut bootstrap_store,
        "host-slice",
        "observer-slice",
        7,
        9_000,
    )
    .expect("issue M1 grant");
    drop(bootstrap_store);

    let mut observer = ObserverEndpoint::open_file(
        &observer_path,
        "sub-slice",
        &grant,
        &monitor_snapshot.stream_id,
        SendPolicy::FollowOpenuu,
    )
    .expect("open observer endpoint");
    observer.session.connect(10_000, Some(ObservedPath::Relay));
    assert_eq!(observer.session.path, Some(ObservedPath::Relay));
    assert_eq!(observer.session.policy, SendPolicy::FollowOpenuu);
    assert!(observer.session.frame_gate().is_ok());
    assert_eq!(
        observer
            .store
            .load_grants()
            .expect("load observer grants")
            .get(&grant.grant_id),
        Some(&grant)
    );
    let context = stream_context("host-slice", "sub-slice", 7, &grant, 10_000);

    let mut host_store = Store::open(&host_path).expect("open host store");
    assert!(host_store
        .enqueue_outbox_delta(&running_delta, 10_500)
        .expect("enqueue running delta"));
    assert!(host_store
        .enqueue_outbox_delta(&waiting_delta, 11_000)
        .expect("enqueue waiting delta"));
    assert!(!host_store
        .enqueue_outbox_delta(&waiting_delta, 11_000)
        .expect("ignore duplicate outbox delta"));
    assert!(host_store
        .enqueue_outbox_delta(&completed_delta, 12_000)
        .expect("enqueue completed delta"));
    let pending_outbox = host_store.pending_outbox(10).expect("read pending outbox");
    assert_eq!(pending_outbox.len(), 3);
    assert_eq!(pending_outbox[0].range_id, 2);
    assert_eq!(pending_outbox[1].range_id, 3);
    assert_eq!(pending_outbox[2].range_id, 4);
    for (outbox_row, expected_delta) in
        pending_outbox
            .iter()
            .zip([&running_delta, &waiting_delta, &completed_delta])
    {
        let decoded_delta: MonitorDelta =
            serde_json::from_str(&outbox_row.payload_json).expect("decode outbox payload");
        assert_eq!(&decoded_delta, expected_delta);
    }

    let mut network = FakeNetwork::new(ObservedPath::Relay);
    assert_eq!(network.path, ObservedPath::Relay);
    let mut slots = SessionSlotState::new("sub-slice");
    slots.assert_agent_isolated();
    let mut panel_collapsed = true;
    assert!(poll_visible_panel(&observer, panel_collapsed)
        .expect("poll collapsed panel")
        .is_none());

    assert_eq!(
        network.send(snapshot_frame.clone(), 10_000),
        1,
        "relay accepts snapshot"
    );
    let snapshot_deliveries = network.take_due(10_000);
    assert_eq!(snapshot_deliveries.len(), 1);
    for (_, delivered_frame) in snapshot_deliveries {
        match delivered_frame {
            WireFrame::Snapshot(received_snapshot) => {
                let result = observer
                    .apply_snapshot(&context, &received_snapshot, 10_000)
                    .expect("apply snapshot");
                assert!(result.applied);
                assert!(!result.duplicate);
                assert!(result.enqueued_notifications.is_empty());
            }
            WireFrame::Delta(_) => panic!("snapshot delivery contained a delta"),
        }
    }
    assert!(poll_visible_panel(&observer, panel_collapsed)
        .expect("poll collapsed panel")
        .is_none());

    assert_eq!(
        network.send(running_frame.clone(), 10_500),
        1,
        "relay accepts running delta"
    );
    let running_deliveries = network.take_due(10_500);
    assert_eq!(running_deliveries.len(), 1);
    for (_, delivered_frame) in running_deliveries {
        match delivered_frame {
            WireFrame::Delta(received_delta) => {
                let result = observer
                    .apply_delta(&context, &received_delta, 10_500)
                    .expect("apply running delta");
                assert!(result.applied);
                assert!(!result.duplicate);
                assert!(result.enqueued_notifications.is_empty());
            }
            WireFrame::Snapshot(_) => panic!("running delivery contained a snapshot"),
        }
    }
    assert!(poll_visible_panel(&observer, panel_collapsed)
        .expect("poll collapsed panel")
        .is_none());
    assert!(host_store
        .mark_outbox_sent(&monitor_snapshot.stream_id, 2, 10_600)
        .expect("mark running outbox sent"));
    let after_running_outbox = host_store
        .pending_outbox(10)
        .expect("read outbox after running delta");
    assert_eq!(after_running_outbox.len(), 2);
    assert_eq!(after_running_outbox[0].range_id, 3);
    assert_eq!(after_running_outbox[1].range_id, 4);

    slots.set_fake_remote_open(false);
    assert!(!slots.remote_session.active);
    assert!(!slots.remote_session.clipboard_enabled);
    assert!(observer.session.is_connected());
    assert!(observer.session.frame_gate().is_ok());

    network.duplicate_next(1);
    assert_eq!(
        network.send(waiting_frame.clone(), 11_000),
        2,
        "duplicate waiting delta is queued twice"
    );
    let waiting_deliveries = network.take_due(11_000);
    assert_eq!(waiting_deliveries.len(), 2);
    let mut waiting_results = Vec::new();
    for (_, delivered_frame) in waiting_deliveries {
        match delivered_frame {
            WireFrame::Delta(received_delta) => {
                waiting_results.push(
                    observer
                        .apply_delta(&context, &received_delta, 11_000)
                        .expect("apply waiting delta"),
                );
            }
            WireFrame::Snapshot(_) => panic!("waiting delivery contained a snapshot"),
        }
    }
    assert!(waiting_results[0].applied);
    assert!(!waiting_results[0].duplicate);
    assert_eq!(waiting_results[0].enqueued_notifications.len(), 1);
    assert!(!waiting_results[1].applied);
    assert!(waiting_results[1].duplicate);
    assert!(waiting_results[1].enqueued_notifications.is_empty());
    assert!(poll_visible_panel(&observer, panel_collapsed)
        .expect("poll collapsed panel")
        .is_none());
    assert!(host_store
        .mark_outbox_sent(&monitor_snapshot.stream_id, 3, 11_100)
        .expect("mark waiting outbox sent"));
    assert!(!host_store
        .mark_outbox_sent(&monitor_snapshot.stream_id, 3, 11_100)
        .expect("ignore repeated outbox send mark"));
    let remaining_outbox = host_store
        .pending_outbox(10)
        .expect("read remaining outbox");
    assert_eq!(remaining_outbox.len(), 1);
    assert_eq!(remaining_outbox[0].range_id, 4);

    slots.set_fake_remote_open(true);
    assert!(slots.remote_session.active);
    assert!(slots.remote_session.clipboard_enabled);
    slots.set_fake_remote_open(false);
    assert!(!slots.remote_session.active);
    assert!(slots.agent_stream_active);
    assert!(observer.session.is_connected());
    assert_eq!(observer.session.subscription_id, "sub-slice");

    assert_eq!(
        network.send(completed_frame.clone(), 12_000),
        1,
        "relay accepts completed delta"
    );
    let completed_deliveries = network.take_due(12_000);
    assert_eq!(completed_deliveries.len(), 1);
    for (_, delivered_frame) in completed_deliveries {
        match delivered_frame {
            WireFrame::Delta(received_delta) => {
                let result = observer
                    .apply_delta(&context, &received_delta, 12_000)
                    .expect("apply completed delta");
                assert!(result.applied);
                assert!(!result.duplicate);
                assert_eq!(result.enqueued_notifications.len(), 1);
                assert_eq!(
                    result.enqueued_notifications[0].kind,
                    NotificationKind::Completed
                );
            }
            WireFrame::Snapshot(_) => panic!("completed delivery contained a snapshot"),
        }
    }
    assert_eq!(
        network.send(completed_frame.clone(), 12_000),
        1,
        "relay accepts completed resend"
    );
    let resent_completed = network.take_due(12_000);
    assert_eq!(resent_completed.len(), 1);
    for (_, delivered_frame) in resent_completed {
        match delivered_frame {
            WireFrame::Delta(received_delta) => {
                let result = observer
                    .apply_delta(&context, &received_delta, 12_000)
                    .expect("apply completed resend");
                assert!(!result.applied);
                assert!(result.duplicate);
                assert!(result.enqueued_notifications.is_empty());
            }
            WireFrame::Snapshot(_) => panic!("completed resend contained a snapshot"),
        }
    }
    assert!(poll_visible_panel(&observer, panel_collapsed)
        .expect("poll collapsed panel")
        .is_none());
    assert!(host_store
        .mark_outbox_sent(&monitor_snapshot.stream_id, 4, 12_100)
        .expect("mark completed outbox sent"));
    assert!(host_store
        .pending_outbox(10)
        .expect("read drained outbox")
        .is_empty());
    assert_eq!(network.sent_count(), 6);
    assert_eq!(network.delivered_count(), 6);
    assert!(slots.remote_occupant.is_none());
    slots.assert_agent_isolated();
    assert!(observer.session.is_connected());
    assert!(observer.session.frame_gate().is_ok());

    panel_collapsed = false;
    let visible_tasks = poll_visible_panel(&observer, panel_collapsed)
        .expect("poll expanded panel")
        .expect("expanded panel returns tasks");
    assert_eq!(visible_tasks.len(), 1);
    assert_eq!(visible_tasks[0].phase, Phase::Completed);
    assert_eq!(visible_tasks[0].validate(), Ok(()));
    let stored_task = observer
        .store
        .task(&visible_tasks[0].task_id)
        .expect("read stored task")
        .expect("stored task exists");
    assert_eq!(stored_task.projection.phase, Phase::Completed);
    let session_cursor = observer
        .store
        .session_cursor(&visible_tasks[0].canonical_session_id)
        .expect("read session cursor")
        .expect("session cursor exists");
    assert_eq!(session_cursor.task_id, visible_tasks[0].task_id);
    assert_eq!(session_cursor.turn_id, visible_tasks[0].turn_id);

    let notifications = observer
        .store
        .notifications(None)
        .expect("read observer notifications");
    assert_eq!(notifications.len(), 2);
    let waiting_notification = notifications
        .iter()
        .find(|stored| stored.notification.kind == NotificationKind::Waiting)
        .expect("one waiting notification");
    let completed_notification = notifications
        .iter()
        .find(|stored| stored.notification.kind == NotificationKind::Completed)
        .expect("one completed notification");
    assert!(waiting_notification.notification.actionable);
    assert!(!completed_notification.notification.actionable);
    assert_eq!(notifications.len(), 2);
    assert_eq!(
        observer
            .store
            .notifications(Some("pending"))
            .expect("read pending notifications")
            .len(),
        2
    );
    assert_eq!(
        observer
            .deliver_pending_notifications(12_200)
            .expect("deliver pending notifications"),
        2
    );
    assert_eq!(
        observer
            .deliver_pending_notifications(12_300)
            .expect("repeat notification delivery"),
        0
    );
    assert_eq!(observer.delivered_notifications.len(), 2);
    assert!(observer
        .store
        .notifications(Some("pending"))
        .expect("read drained notifications")
        .is_empty());

    let mut privacy_artifacts = vec![
        snapshot_bytes.clone(),
        snapshot_bytes[4..].to_vec(),
        running_bytes.clone(),
        running_bytes[4..].to_vec(),
        waiting_bytes.clone(),
        waiting_bytes[4..].to_vec(),
        completed_bytes.clone(),
        completed_bytes[4..].to_vec(),
        serde_json::to_vec(&provider_snapshot).expect("serialize provider snapshot"),
        serde_json::to_vec(&provider_delta).expect("serialize provider delta"),
        serde_json::to_vec(&monitor_snapshot).expect("serialize monitor snapshot"),
        serde_json::to_vec(&running_delta).expect("serialize running delta"),
        serde_json::to_vec(&waiting_delta).expect("serialize waiting delta"),
        serde_json::to_vec(&completed_delta).expect("serialize completed delta"),
        serde_json::to_vec(&visible_tasks).expect("serialize stored projections"),
    ];
    for outbox_row in &pending_outbox {
        privacy_artifacts.push(outbox_row.payload_json.as_bytes().to_vec());
    }
    assert_no_forbidden_material(
        &privacy_artifacts,
        &[
            "SECRET_",
            "codex-slice-1",
            "turn-slice-1",
            "request-slice-approval",
        ],
    );
}

#[test]
fn same_native_session_distinct_turns_stay_distinct_and_keep_newest_cursor() {
    let alpha_start_event = parse_hook_event(
        &json!({
            "hookEventName": "UserPromptSubmit",
            "sessionId": "codex-same-session-7",
            "turnId": "turn-alpha",
            "safeAlias": "shared session alpha",
            "updatedAtMs": 10000,
            "prompt": "SECRET_DUAL_TURN_ALPHA"
        }),
        10_000,
    )
    .expect("parse alpha start event");
    let beta_start_event = parse_hook_event(
        &json!({
            "hookEventName": "UserPromptSubmit",
            "sessionId": "codex-same-session-7",
            "turnId": "turn-beta",
            "safeAlias": "shared session beta",
            "updatedAtMs": 20000,
            "prompt": "SECRET_DUAL_TURN_BETA"
        }),
        20_000,
    )
    .expect("parse beta start event");
    let alpha_projection = convert_turn_observation(&alpha_start_event.observation, "Shared Host");
    let beta_projection = convert_turn_observation(&beta_start_event.observation, "Shared Host");
    assert_eq!(
        alpha_start_event.observation.correlation_key(),
        beta_start_event.observation.correlation_key()
    );
    assert_eq!(
        alpha_projection.canonical_session_id,
        beta_projection.canonical_session_id
    );
    assert_ne!(alpha_projection.task_id, beta_projection.task_id);
    assert_ne!(alpha_projection.turn_id, beta_projection.turn_id);
    assert_eq!(alpha_projection.validate(), Ok(()));
    assert_eq!(beta_projection.validate(), Ok(()));

    let snapshot = MonitorSnapshot {
        stream_id: "dual-turn-stream".to_string(),
        watermark: 1,
        earliest_replayable: 1,
        generated_at_ms: 20_000,
        sources: vec![monitor_health_for_observation(
            &beta_start_event.observation,
        )],
        records: vec![alpha_projection.clone(), beta_projection.clone()],
    };
    snapshot.validate().expect("dual-turn snapshot validates");

    let beta_wait_event = parse_hook_event(
        &json!({
            "hookEventName": "PermissionRequest",
            "sessionId": "codex-same-session-7",
            "turnId": "turn-beta",
            "requestId": "dual-turn-request",
            "safeAlias": "shared session beta",
            "updatedAtMs": 21000,
            "prompt": "SECRET_DUAL_TURN_BETA_APPROVAL"
        }),
        21_000,
    )
    .expect("parse beta approval event");
    let beta_wait_projection =
        convert_turn_observation(&beta_wait_event.observation, "Shared Host");
    assert_eq!(beta_wait_projection.task_id, beta_projection.task_id);
    assert_eq!(beta_wait_projection.phase, Phase::WaitingApproval);
    assert!(beta_wait_projection.actionable);
    let beta_wait_delta = MonitorDelta {
        stream_id: snapshot.stream_id.clone(),
        range_id: 2,
        watermark: 2,
        observed_at_ms: beta_wait_event.observation.observed_at_ms,
        sources: vec![monitor_health_for_observation(&beta_wait_event.observation)],
        upserted: vec![beta_wait_projection.clone()],
        resolved_task_ids: Vec::new(),
        notifications: Vec::new(),
    };
    beta_wait_delta
        .validate()
        .expect("beta waiting delta validates");

    let alpha_late_event = parse_hook_event(
        &json!({
            "hookEventName": "Stop",
            "sessionId": "codex-same-session-7",
            "turnId": "turn-alpha",
            "fullyIdle": true,
            "safeAlias": "shared session alpha",
            "updatedAtMs": 15000,
            "transcript": "SECRET_DUAL_TURN_ALPHA_TRANSCRIPT"
        }),
        15_000,
    )
    .expect("parse late alpha completion event");
    let alpha_late_projection =
        convert_turn_observation(&alpha_late_event.observation, "Shared Host");
    assert_eq!(alpha_late_projection.task_id, alpha_projection.task_id);
    assert_eq!(alpha_late_projection.phase, Phase::Completed);
    let alpha_late_delta = MonitorDelta {
        stream_id: snapshot.stream_id.clone(),
        range_id: 3,
        watermark: 3,
        observed_at_ms: alpha_late_event.observation.observed_at_ms,
        sources: vec![monitor_health_for_observation(
            &alpha_late_event.observation,
        )],
        upserted: vec![alpha_late_projection.clone()],
        resolved_task_ids: Vec::new(),
        notifications: Vec::new(),
    };
    alpha_late_delta
        .validate()
        .expect("late alpha delta validates");

    let mut observer_store = Store::open_in_memory().expect("open in-memory observer store");
    let grant = issue_m1_grant(&mut observer_store, "host-dual", "observer-dual", 9, 9_000)
        .expect("issue dual-turn M1 grant");
    let mut observer = ObserverEndpoint::in_memory(
        "sub-dual",
        &grant,
        &snapshot.stream_id,
        SendPolicy::FollowOpenuu,
    )
    .expect("create dual-turn observer");
    observer.store = observer_store;
    observer.session.connect(20_000, Some(ObservedPath::Relay));
    assert!(observer.session.frame_gate().is_ok());
    let context = stream_context("host-dual", "sub-dual", 9, &grant, 20_000);

    observer
        .apply_snapshot(&context, &snapshot, 20_000)
        .expect("apply dual-turn snapshot");
    let initial_tasks = observer
        .store
        .tasks(false)
        .expect("read initial dual-turn tasks");
    assert_eq!(initial_tasks.len(), 2);
    let initial_cursor = observer
        .store
        .session_cursor(&alpha_projection.canonical_session_id)
        .expect("read initial session cursor")
        .expect("initial session cursor exists");
    assert_eq!(initial_cursor.task_id, beta_projection.task_id);
    assert_eq!(initial_cursor.turn_id, beta_projection.turn_id);
    assert_eq!(initial_cursor.updated_at_ms, 20_000);

    observer
        .apply_delta(&context, &beta_wait_delta, 21_000)
        .expect("apply beta waiting delta");
    let waiting_tasks = observer
        .store
        .tasks(false)
        .expect("read tasks after beta update");
    assert_eq!(waiting_tasks.len(), 2);
    let waiting_cursor = observer
        .store
        .session_cursor(&alpha_projection.canonical_session_id)
        .expect("read waiting session cursor")
        .expect("waiting session cursor exists");
    assert_eq!(waiting_cursor.task_id, beta_projection.task_id);
    assert_eq!(waiting_cursor.updated_at_ms, 21_000);

    observer
        .apply_delta(&context, &alpha_late_delta, 22_000)
        .expect("apply late alpha delta");
    let final_tasks = observer
        .store
        .tasks(false)
        .expect("read final dual-turn tasks");
    assert_eq!(final_tasks.len(), 2);
    let stored_alpha = observer
        .store
        .task(&alpha_projection.task_id)
        .expect("read alpha task")
        .expect("alpha task remains stored");
    let stored_beta = observer
        .store
        .task(&beta_projection.task_id)
        .expect("read beta task")
        .expect("beta task remains stored");
    assert_eq!(stored_alpha.projection.phase, Phase::Completed);
    assert_eq!(stored_alpha.projection.updated_at_ms, 15_000);
    assert_eq!(stored_beta.projection.phase, Phase::WaitingApproval);
    assert_eq!(stored_beta.projection.updated_at_ms, 21_000);
    let final_cursor = observer
        .store
        .session_cursor(&alpha_projection.canonical_session_id)
        .expect("read final session cursor")
        .expect("final session cursor exists");
    assert_eq!(final_cursor.task_id, beta_projection.task_id);
    assert_eq!(final_cursor.turn_id, beta_projection.turn_id);
    assert_eq!(final_cursor.updated_at_ms, 21_000);
    let notifications = observer
        .store
        .notifications(None)
        .expect("read dual-turn notifications");
    assert_eq!(notifications.len(), 1);
    assert_eq!(
        notifications[0].notification.kind,
        NotificationKind::Waiting
    );
    assert_eq!(
        notifications[0].notification.task_id,
        beta_projection.task_id
    );

    let privacy_artifacts = vec![
        serde_json::to_vec(&alpha_start_event).expect("serialize alpha start"),
        serde_json::to_vec(&beta_start_event).expect("serialize beta start"),
        serde_json::to_vec(&beta_wait_event).expect("serialize beta wait"),
        serde_json::to_vec(&alpha_late_event).expect("serialize alpha late"),
        serde_json::to_vec(&alpha_projection).expect("serialize alpha projection"),
        serde_json::to_vec(&beta_projection).expect("serialize beta projection"),
        serde_json::to_vec(&beta_wait_projection).expect("serialize beta wait projection"),
        serde_json::to_vec(&alpha_late_projection).expect("serialize alpha late projection"),
        serde_json::to_vec(&snapshot).expect("serialize dual snapshot"),
        serde_json::to_vec(&beta_wait_delta).expect("serialize beta wait delta"),
        serde_json::to_vec(&alpha_late_delta).expect("serialize alpha late delta"),
        serde_json::to_vec(
            &final_tasks
                .iter()
                .map(|stored| stored.projection.clone())
                .collect::<Vec<_>>(),
        )
        .expect("serialize final projections"),
    ];
    assert_no_forbidden_material(
        &privacy_artifacts,
        &[
            "SECRET_",
            "codex-same-session-7",
            "turn-alpha",
            "turn-beta",
            "dual-turn-request",
        ],
    );
}
