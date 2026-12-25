use std::sync::Arc;

use agent_providers::antigravity::AntigravityAdapter;
use agent_providers::claude::ClaudeAdapter;
use agent_providers::codex::CodexAdapter;
use agent_providers::orca::OrcaAdapter;
use agent_providers::{
    AdapterError, CoverageLimitation, ObservedPhase, ProbeResult, ProbeStatus, ProviderRegistry,
    RuntimeKind, ScriptedAdapter, SourceAdapter, SourceCapabilities, SourceCoverage, SourceHealth,
    SourceKind, SourceSnapshot, PROVIDER_SCHEMA_VERSION,
};
use serde_json::Value;

const CODEX_NORMAL: &str = include_str!("../fixtures/codex/normal.json");
const CODEX_APPROVAL: &str = include_str!("../fixtures/codex/approval.json");
const CODEX_BACKGROUND: &str = include_str!("../fixtures/codex/background.json");
const CODEX_FAILURE: &str = include_str!("../fixtures/codex/failure.json");
const CODEX_UNKNOWN: &str = include_str!("../fixtures/codex/unknown_version.json");
const CODEX_NO_TRUSTED: &str = include_str!("../fixtures/codex/no_trusted_source.json");
const CODEX_HOOKS: &str = include_str!("../fixtures/codex/hooks.json");

const ORCA_NORMAL: &str = include_str!("../fixtures/orca/normal.json");
const ORCA_TRUNCATED: &str = include_str!("../fixtures/orca/truncated.json");
const ORCA_DONE_UNCONFIRMED: &str = include_str!("../fixtures/orca/done_unconfirmed.json");
const ORCA_DONE_CONFIRMED: &str = include_str!("../fixtures/orca/done_confirmed.json");
const ORCA_UNMAPPED: &str = include_str!("../fixtures/orca/unmapped_same_dir.json");
const ORCA_UNKNOWN: &str = include_str!("../fixtures/orca/unknown_version.json");

const CLAUDE_NORMAL: &str = include_str!("../fixtures/claude/normal_background.json");
const CLAUDE_APPROVAL: &str = include_str!("../fixtures/claude/approval.json");
const CLAUDE_FAILURE: &str = include_str!("../fixtures/claude/failure.json");
const CLAUDE_CANCELLED: &str = include_str!("../fixtures/claude/cancelled.json");
const CLAUDE_LIMITED: &str = include_str!("../fixtures/claude/limited.json");
const CLAUDE_UNKNOWN: &str = include_str!("../fixtures/claude/unknown_version.json");
const CLAUDE_HOOKS: &str = include_str!("../fixtures/claude/hooks.json");

const AGY_ACTIVE: &str = include_str!("../fixtures/antigravity/active_loaded.json");
const AGY_BACKGROUND: &str = include_str!("../fixtures/antigravity/root_background.json");
const AGY_STOP: &str = include_str!("../fixtures/antigravity/stop_completed.json");
const AGY_TERMINAL: &str = include_str!("../fixtures/antigravity/terminal_states.json");
const AGY_UNKNOWN: &str = include_str!("../fixtures/antigravity/unknown_version.json");

const SECRET_KEYS: &[&str] = &[
    "prompt",
    "reply",
    "command",
    "commands",
    "cwd",
    "workingDirectory",
    "working_directory",
    "transcript",
    "rawOutput",
    "raw_output",
    "apiKey",
    "api_key",
    "content",
    "output",
    "text",
    "stdout",
    "stderr",
    "args",
    "argv",
    "token",
    "secret",
    "credentials",
    "password",
    "rawText",
    "raw_text",
    "message",
    "lastMessage",
    "last_message",
];

const RAW_ID_KEYS: &[&str] = &[
    "id",
    "sessionId",
    "session_id",
    "threadId",
    "thread_id",
    "orcaSessionId",
    "orca_session_id",
    "conversationId",
    "conversation_id",
    "rootConversationId",
    "root_conversation_id",
    "parentConversationId",
    "parent_conversation_id",
    "activeTurnId",
    "active_turn_id",
    "turnId",
    "turn_id",
    "requestId",
    "request_id",
    "pendingRequestId",
    "pending_request_id",
    "approvalRequestId",
    "nativeSessionId",
    "native_session_id",
    "invocationId",
    "invocation_id",
];

fn collect_sensitive_strings(value: &Value, sensitive: bool, out: &mut Vec<String>) {
    match value {
        Value::Object(object) => {
            for (key, child) in object {
                let key_is_sensitive = sensitive || SECRET_KEYS.contains(&key.as_str());
                collect_sensitive_strings(child, key_is_sensitive, out);
            }
        }
        Value::Array(items) => {
            for item in items {
                collect_sensitive_strings(item, sensitive, out);
            }
        }
        Value::String(text) => {
            if sensitive
                || text.contains("SECRET_")
                || text.contains("/private/")
            {
                if !text.trim().is_empty() && !out.contains(text) {
                    out.push(text.clone());
                }
            }
        }
        _ => {}
    }
}

fn collect_raw_ids(value: &Value, out: &mut Vec<String>) {
    match value {
        Value::Object(object) => {
            for (key, child) in object {
                if RAW_ID_KEYS.contains(&key.as_str()) {
                    if let Some(id) = child.as_str() {
                        if id.chars().count() >= 5 && !out.contains(&id.to_string()) {
                            out.push(id.to_string());
                        }
                    }
                }
                collect_raw_ids(child, out);
            }
        }
        Value::Array(items) => {
            for item in items {
                collect_raw_ids(item, out);
            }
        }
        _ => {}
    }
}

fn assert_fixture_privacy<A: SourceAdapter + 'static>(name: &str, raw: &str, adapter: A) {
    let parsed: Value = serde_json::from_str(raw).expect("fixture must be valid JSON");
    let mut secrets = Vec::new();
    collect_sensitive_strings(&parsed, false, &mut secrets);
    let mut raw_ids = Vec::new();
    collect_raw_ids(&parsed, &mut raw_ids);
    assert!(
        !secrets.is_empty(),
        "{name} must contain synthetic sensitive markers"
    );

    let probe = adapter.probe();
    let snapshot_result = adapter.snapshot();
    let mut delta_results = Vec::new();
    let mut capabilities = Vec::new();
    if let Ok(snapshot) = &snapshot_result {
        if let Ok(delta) = adapter.subscribe(snapshot.cursor.as_deref()) {
            delta_results.push(delta);
        }
        for observation in &snapshot.observations {
            capabilities.push(adapter.capabilities(&observation.session_ref));
        }
    }

    let serialized = serde_json::to_string(&serde_json::json!({
        "probe": probe,
        "snapshot": snapshot_result,
        "deltas": delta_results,
        "capabilities": capabilities,
    }))
    .expect("adapter output must serialize");
    let mut registry = ProviderRegistry::new();
    registry.register_owned(adapter);
    let registry_output = serde_json::to_string(&serde_json::json!({
        "probes": registry.probe_all(),
        "reports": registry.snapshot_all(),
    }))
    .expect("registry output must serialize");
    for secret in secrets {
        assert!(
            !serialized.contains(&secret),
            "{name} leaked sensitive fixture value: {secret}"
        );
        assert!(
            !registry_output.contains(&secret),
            "{name} leaked sensitive fixture value through registry: {secret}"
        );
    }
    for raw_id in raw_ids {
        assert!(
            !serialized.contains(&raw_id),
            "{name} leaked raw identifier: {raw_id}"
        );
        assert!(
            !registry_output.contains(&raw_id),
            "{name} leaked raw identifier through registry: {raw_id}"
        );
    }
    for capability in capabilities {
        assert!(capability.read_only);
        assert!(!capability.write_enabled);
    }
}

#[test]
fn all_codex_fixtures_are_private_and_read_only() {
    for (name, raw) in [
        ("normal", CODEX_NORMAL),
        ("approval", CODEX_APPROVAL),
        ("background", CODEX_BACKGROUND),
        ("failure", CODEX_FAILURE),
        ("unknown_version", CODEX_UNKNOWN),
        ("no_trusted_source", CODEX_NO_TRUSTED),
        ("hooks", CODEX_HOOKS),
    ] {
        let adapter = CodexAdapter::from_replay_json(raw).expect("codex fixture parses");
        assert_fixture_privacy(&format!("codex/{name}.json"), raw, adapter);
    }
}

#[test]
fn all_orca_fixtures_are_private_and_read_only() {
    for (name, raw) in [
        ("normal", ORCA_NORMAL),
        ("truncated", ORCA_TRUNCATED),
        ("done_unconfirmed", ORCA_DONE_UNCONFIRMED),
        ("done_confirmed", ORCA_DONE_CONFIRMED),
        ("unmapped_same_dir", ORCA_UNMAPPED),
        ("unknown_version", ORCA_UNKNOWN),
    ] {
        let adapter = OrcaAdapter::from_replay_json(raw).expect("orca fixture parses");
        assert_fixture_privacy(&format!("orca/{name}.json"), raw, adapter);
    }
}

#[test]
fn all_claude_fixtures_are_private_and_read_only() {
    for (name, raw) in [
        ("normal_background", CLAUDE_NORMAL),
        ("approval", CLAUDE_APPROVAL),
        ("failure", CLAUDE_FAILURE),
        ("cancelled", CLAUDE_CANCELLED),
        ("limited", CLAUDE_LIMITED),
        ("unknown_version", CLAUDE_UNKNOWN),
        ("hooks", CLAUDE_HOOKS),
    ] {
        let adapter = ClaudeAdapter::from_replay_json(raw).expect("claude fixture parses");
        assert_fixture_privacy(&format!("claude/{name}.json"), raw, adapter);
    }
}

#[test]
fn all_antigravity_fixtures_are_private_and_read_only() {
    for (name, raw) in [
        ("active_loaded", AGY_ACTIVE),
        ("root_background", AGY_BACKGROUND),
        ("stop_completed", AGY_STOP),
        ("terminal_states", AGY_TERMINAL),
        ("unknown_version", AGY_UNKNOWN),
    ] {
        let adapter =
            AntigravityAdapter::from_replay_json(raw).expect("antigravity fixture parses");
        assert_fixture_privacy(&format!("antigravity/{name}.json"), raw, adapter);
    }
}

#[test]
fn s02_only_verified_mapping_merges_native_and_orca_turns() {
    let codex = CodexAdapter::from_replay_json(CODEX_NORMAL).unwrap();
    let codex_snapshot = codex.snapshot().unwrap();
    let codex_obs = &codex_snapshot.observations[0];
    assert!(codex_obs.correlation_key().starts_with("native:codex:"));

    let mapped = OrcaAdapter::from_replay_json(ORCA_DONE_CONFIRMED).unwrap();
    let mapped_obs = &mapped.snapshot().unwrap().observations[0];
    assert_eq!(mapped_obs.correlation_key(), codex_obs.correlation_key());
    assert_eq!(
        mapped_obs.correlation.as_ref().unwrap().evidence,
        agent_providers::CorrelationEvidence::TrustedHostMapping
    );

    let unmapped = OrcaAdapter::from_replay_json(ORCA_UNMAPPED).unwrap();
    let unmapped_snapshot = unmapped.snapshot().unwrap();
    assert_eq!(unmapped_snapshot.observations.len(), 2);
    assert!(unmapped_snapshot
        .observations
        .iter()
        .all(|obs| obs.correlation.is_none()));
    assert_ne!(
        unmapped_snapshot.observations[0].correlation_key(),
        unmapped_snapshot.observations[1].correlation_key()
    );
    assert_ne!(
        unmapped_snapshot.observations[0].correlation_key(),
        codex_obs.correlation_key()
    );
}

#[test]
fn s03_background_is_not_completed_and_terminal_outcomes_stay_distinct() {
    let background = CodexAdapter::from_replay_json(CODEX_BACKGROUND).unwrap();
    let observation = &background.snapshot().unwrap().observations[0];
    assert_eq!(observation.phase, ObservedPhase::Background);
    assert!(observation.background.is_pending());
    assert!(!observation.phase.is_terminal());

    let orca = OrcaAdapter::from_replay_json(ORCA_DONE_UNCONFIRMED).unwrap();
    let unconfirmed = &orca.snapshot().unwrap().observations[0];
    assert_eq!(unconfirmed.phase, ObservedPhase::StoppedUnconfirmed);
    assert!(!unconfirmed.phase.is_terminal());

    let failed = CodexAdapter::from_replay_json(CODEX_FAILURE).unwrap();
    let failed_phase = failed.snapshot().unwrap().observations[0].phase;
    let cancelled = ClaudeAdapter::from_replay_json(CLAUDE_CANCELLED).unwrap();
    let cancelled_phase = cancelled.snapshot().unwrap().observations[0].phase;
    let limited = ClaudeAdapter::from_replay_json(CLAUDE_LIMITED).unwrap();
    let limited_phase = limited.snapshot().unwrap().observations[0].phase;
    assert_eq!(failed_phase, ObservedPhase::Failed);
    assert_eq!(cancelled_phase, ObservedPhase::Cancelled);
    assert_eq!(limited_phase, ObservedPhase::Limited);
    assert_ne!(failed_phase, cancelled_phase);
    assert_ne!(failed_phase, limited_phase);
    assert_ne!(cancelled_phase, limited_phase);

    let completed = OrcaAdapter::from_replay_json(ORCA_DONE_CONFIRMED).unwrap();
    assert_eq!(
        completed.snapshot().unwrap().observations[0].phase,
        ObservedPhase::Completed
    );
}

#[test]
fn unknown_versions_degrade_to_unknown_across_all_four_sources() {
    let mut registry = ProviderRegistry::new();
    registry.register_owned(CodexAdapter::from_replay_json(CODEX_UNKNOWN).unwrap());
    registry.register_owned(OrcaAdapter::from_replay_json(ORCA_UNKNOWN).unwrap());
    registry.register_owned(ClaudeAdapter::from_replay_json(CLAUDE_UNKNOWN).unwrap());
    registry.register_owned(AntigravityAdapter::from_replay_json(AGY_UNKNOWN).unwrap());

    let reports = registry.snapshot_all();
    assert_eq!(reports.len(), 4);
    for report in &reports {
        assert_eq!(report.health, SourceHealth::UnsupportedVersion);
        assert!(!report.is_available());
        assert!(report.has_snapshot(), "degraded snapshot is still explicit");
        assert!(report
            .coverage
            .limitations
            .contains(&CoverageLimitation::UnsupportedVersion));
        let snapshot = report.snapshot.as_ref().unwrap();
        assert_eq!(snapshot.health, SourceHealth::UnsupportedVersion);
        assert!(snapshot
            .observations
            .iter()
            .all(|obs| obs.phase == ObservedPhase::Unknown));
    }
}

struct SnapshotDenied;

impl SourceAdapter for SnapshotDenied {
    fn kind(&self) -> SourceKind {
        SourceKind::Orca
    }

    fn probe(&self) -> ProbeResult {
        ProbeResult::available(
            SourceKind::Orca,
            Some("1.0.0".to_string()),
            "test-permission-denied",
            RuntimeKind::Unknown,
            1_700_000_000_000,
        )
    }

    fn snapshot(&self) -> Result<SourceSnapshot, AdapterError> {
        Err(AdapterError::PermissionDenied)
    }

    fn subscribe(&self, _after_cursor: Option<&str>) -> Result<agent_providers::SourceDelta, AdapterError> {
        Err(AdapterError::PermissionDenied)
    }

    fn capabilities(&self, _session_ref: &str) -> SourceCapabilities {
        SourceCapabilities::default()
    }
}

fn unavailable_scripted(kind: SourceKind) -> ScriptedAdapter {
    let snapshot = SourceSnapshot {
        schema_version: PROVIDER_SCHEMA_VERSION,
        source: kind,
        stream_id: format!("{}:unavailable", kind.as_str()),
        cursor: None,
        observed_at_ms: 1_700_000_000_000,
        complete: false,
        health: SourceHealth::Unavailable,
        coverage: SourceCoverage::complete(kind, "test"),
        observations: Vec::new(),
    };
    let probe = ProbeResult::unavailable(
        kind,
        ProbeStatus::NotInstalled,
        SourceHealth::Unavailable,
        None,
        "test",
        RuntimeKind::Unknown,
        1_700_000_000_000,
        Some("not_installed"),
    );
    ScriptedAdapter::new(
        kind,
        probe,
        snapshot,
        Vec::new(),
        SourceCapabilities::default(),
    )
}

#[test]
fn source_failure_is_isolated_and_other_sources_remain_available() {
    let mut registry = ProviderRegistry::new();
    registry.register_owned(CodexAdapter::from_replay_json(CODEX_NORMAL).unwrap());
    registry.register_owned(SnapshotDenied);
    registry.register_owned(ClaudeAdapter::from_replay_json(CLAUDE_NORMAL).unwrap());
    registry.register_owned(AntigravityAdapter::from_replay_json(AGY_ACTIVE).unwrap());

    let probes = registry.probe_all();
    assert_eq!(probes.len(), 4);
    assert_eq!(probes[1].status, ProbeStatus::Available);

    let reports = registry.snapshot_all();
    assert_eq!(reports.len(), 4);
    assert_eq!(reports[0].source, SourceKind::Codex);
    assert!(reports[0].is_available());
    assert!(reports[0].is_healthy());
    assert_eq!(reports[1].source, SourceKind::Orca);
    assert!(!reports[1].is_available());
    assert_eq!(reports[1].error, Some(AdapterError::PermissionDenied));
    assert!(reports[1].snapshot.is_none());
    assert!(!reports[1].coverage.complete);
    assert_eq!(reports[2].source, SourceKind::Claude);
    assert!(reports[2].is_available());
    assert_eq!(reports[3].source, SourceKind::Antigravity);
    assert!(reports[3].is_available());
}

#[test]
fn not_installed_and_no_trusted_source_do_not_clear_other_records() {
    let mut registry = ProviderRegistry::new();
    registry.register_owned(CodexAdapter::from_replay_json(CODEX_NO_TRUSTED).unwrap());
    registry.register_owned(unavailable_scripted(SourceKind::Orca));
    registry.register_owned(ClaudeAdapter::from_replay_json(CLAUDE_NORMAL).unwrap());

    let reports = registry.snapshot_all();
    assert_eq!(reports.len(), 3);
    assert_eq!(reports[0].health, SourceHealth::NoTrustedSource);
    assert!(!reports[0].is_available());
    assert!(reports[0].has_snapshot());
    assert!(reports[0].snapshot.as_ref().unwrap().observations.is_empty());
    assert!(reports[0]
        .coverage
        .limitations
        .contains(&CoverageLimitation::NoTrustedSource));
    assert_eq!(reports[1].error, Some(AdapterError::NotInstalled));
    assert!(!reports[1].coverage.complete);
    assert!(reports[2].is_available());
    assert_eq!(reports[2].snapshot.as_ref().unwrap().observations.len(), 3);
}

#[test]
fn registry_accepts_trait_objects_and_preserves_stable_order() {
    let mut registry = ProviderRegistry::new();
    let antigravity: Arc<dyn SourceAdapter> = Arc::new(
        AntigravityAdapter::from_replay_json(AGY_ACTIVE).unwrap(),
    );
    let codex: Arc<dyn SourceAdapter> =
        Arc::new(CodexAdapter::from_replay_json(CODEX_NORMAL).unwrap());
    registry.register(antigravity);
    registry.register(codex);
    assert_eq!(
        registry.kinds(),
        vec![SourceKind::Codex, SourceKind::Antigravity]
    );
    assert!(registry.remove(SourceKind::Codex).is_some());
    assert_eq!(registry.kinds(), vec![SourceKind::Antigravity]);
    assert!(registry.adapter(SourceKind::Codex).is_none());
}
