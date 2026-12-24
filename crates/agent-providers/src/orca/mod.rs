use std::collections::HashMap;

use serde_json::Value;

use crate::model::{
    AttentionFlags, BackgroundKnowledge, CoverageLimitation, NativeActionKind, ObservedPhase,
    EvidenceConfidence, ProbeResult, ProbeStatus, SourceCapabilities, SourceCoverage, SourceEvent,
    SourceEventKind, SourceHealth, SourceSnapshot, SourceKind, TerminalEvidence, TurnObservation,
    WaitKind, PROVIDER_SCHEMA_VERSION,
};
use crate::redact::{
    event_ref, mapped_correlation, opaque_ref, safe_alias_for,
};
use crate::replay::{chained_delta, dedupe_events, ScriptedAdapter};
use crate::util::{
    array_at, bool_at, field, normalize_interface, normalize_version, parse_json, runtime_at,
    state_token, str_at, u64_at,
};
use crate::{AdapterError, RuntimeKind, SourceAdapter, SourceDelta};

pub const INTERFACE: &str = "orca-agent-list-readonly";
pub const SOURCE: SourceKind = SourceKind::Orca;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OrcaAgentSummary {
    pub session_ref: String,
    pub safe_alias: String,
    pub runtime: RuntimeKind,
    pub state_token: String,
    pub waiting_for: String,
    pub active_turn_ref: Option<String>,
    pub correlation: Option<crate::NativeCorrelation>,
    pub explicit_outcome: Option<String>,
    pub updated_at_ms: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OrcaListResponse {
    pub truncated: bool,
    pub agents: Vec<OrcaAgentSummary>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OrcaShowSummary {
    pub session_ref: String,
    pub turn_ref: Option<String>,
    pub outcome: Option<String>,
    pub state_token: String,
    pub confirmed: bool,
    pub updated_at_ms: Option<u64>,
}

#[derive(Debug, Clone)]
pub struct OrcaAdapter {
    replay: ScriptedAdapter,
}

impl OrcaAdapter {
    pub fn from_replay_json(raw: &str) -> Result<Self, AdapterError> {
        Ok(Self {
            replay: build_replay(raw)?,
        })
    }

    pub fn inner(&self) -> &ScriptedAdapter {
        &self.replay
    }
}

impl SourceAdapter for OrcaAdapter {
    fn kind(&self) -> SourceKind {
        self.replay.kind()
    }

    fn probe(&self) -> ProbeResult {
        self.replay.probe()
    }

    fn snapshot(&self) -> Result<SourceSnapshot, AdapterError> {
        self.replay.snapshot()
    }

    fn subscribe(&self, after_cursor: Option<&str>) -> Result<SourceDelta, AdapterError> {
        self.replay.subscribe(after_cursor)
    }

    fn capabilities(&self, session_ref: &str) -> SourceCapabilities {
        self.replay.capabilities(session_ref)
    }

    fn resolve_target(
        &self,
        session_ref: &str,
    ) -> Result<crate::TargetResolution, AdapterError> {
        self.replay.resolve_target(session_ref)
    }
}

fn session_ref(raw: &str) -> String {
    opaque_ref("session", "orca-session", raw)
}

fn turn_ref(session: &str, raw: &str) -> String {
    opaque_ref("turn", "orca-turn", &format!("{session}:{raw}"))
}

fn response_object(value: &Value) -> &Value {
    field(value, &["response", "result"]).unwrap_or(value)
}

fn unwrap_list(value: &Value) -> &Value {
    let response = response_object(value);
    field(response, &["result"]).unwrap_or(response)
}

fn parse_runtime_for_kind(entry: &Value, fallback: RuntimeKind) -> RuntimeKind {
    let explicit = runtime_at(entry, RuntimeKind::Unknown);
    if explicit != RuntimeKind::Unknown {
        return explicit;
    }
    match state_token(str_at(entry, &["kind"])).as_str() {
        "chat" => RuntimeKind::OrcaChat,
        "terminal" | "term" => RuntimeKind::OrcaTerminal,
        _ => fallback,
    }
}

fn parse_mapping(entry: &Value) -> Option<crate::NativeCorrelation> {
    let mapping = field(
        entry,
        &[
            "nativeMapping",
            "explicitNativeMapping",
            "explicit_native_mapping",
            "trustedHostMapping",
        ],
    )?;
    if !bool_at(mapping, &["verified", "mapped", "trusted"]).unwrap_or(false) {
        return None;
    }
    let provider_raw = str_at(mapping, &["provider", "agent", "source"])?;
    let provider = SourceKind::parse(provider_raw)?;
    let raw_native = str_at(
        mapping,
        &["nativeSessionId", "native_session_id", "sessionId", "threadId"],
    )?;
    if raw_native.trim().is_empty() {
        return None;
    }
    Some(mapped_correlation(provider, raw_native))
}

fn parse_outcome_from_object(value: &Value) -> Option<String> {
    if let Some(main_agent) = field(value, &["mainAgent", "main_agent"]) {
        if let Some(outcome) = str_at(main_agent, &["outcome", "status", "terminationReason"]) {
            let token = state_token(Some(outcome));
            if !token.is_empty() {
                return Some(token);
            }
        }
    }
    str_at(
        value,
        &["outcome", "terminationReason", "terminalOutcome", "resultOutcome"],
    )
    .map(|raw| state_token(Some(raw)))
    .filter(|token| !token.is_empty())
}

pub fn parse_list_response(
    value: &Value,
    fallback_runtime: RuntimeKind,
) -> Result<OrcaListResponse, AdapterError> {
    let result = unwrap_list(value);
    let Some(agents) = array_at(result, &["agents"])
        .or_else(|| array_at(value, &["agents"]))
        .or_else(|| result.as_array())
    else {
        return Err(AdapterError::InvalidPayload {
            field: "result.agents".to_string(),
        });
    };
    let truncated = bool_at(result, &["truncated"])
        .or_else(|| bool_at(value, &["truncated"]))
        .unwrap_or(false);

    let mut parsed = Vec::with_capacity(agents.len());
    for entry in agents {
        let agent_obj = field(entry, &["agent"]).filter(|v| v.is_object()).unwrap_or(entry);
        let raw_id = str_at(
            agent_obj,
            &["orcaSessionId", "orca_session_id", "sessionId", "id"],
        )
        .ok_or_else(|| AdapterError::InvalidPayload {
            field: "result.agents.orcaSessionId".to_string(),
        })?;
        let opaque_session = session_ref(raw_id);
        let raw_turn = str_at(
            agent_obj,
            &[
                "activeTurnId",
                "currentTurnId",
                "latestTurnId",
                "turnId",
            ],
        )
        .or_else(|| {
            field(agent_obj, &["latestTurn", "currentTurn"]).and_then(|turn| {
                ["id", "turnId"]
                    .iter()
                    .find_map(|key| turn.get(*key).and_then(Value::as_str))
            })
        })
        .filter(|raw| !raw.trim().is_empty());
        parsed.push(OrcaAgentSummary {
            session_ref: opaque_session.clone(),
            safe_alias: safe_alias_for(
                SOURCE,
                str_at(agent_obj, &["safeAlias", "safe_alias"]),
                &opaque_session,
            ),
            runtime: parse_runtime_for_kind(agent_obj, fallback_runtime),
            state_token: state_token(
                str_at(agent_obj, &["state", "status"])
                    .or_else(|| str_at(entry, &["state", "status"])),
            ),
            waiting_for: state_token(str_at(
                agent_obj,
                &["waitingFor", "waiting_for", "waitReason"],
            )),
            active_turn_ref: raw_turn.map(|raw| turn_ref(&opaque_session, raw)),
            correlation: parse_mapping(agent_obj).or_else(|| parse_mapping(entry)),
            explicit_outcome: parse_outcome_from_object(agent_obj)
                .or_else(|| parse_outcome_from_object(entry)),
            updated_at_ms: u64_at(
                agent_obj,
                &["updatedAtMs", "updated_at_ms", "updatedAt"],
            ),
        });
    }
    Ok(OrcaListResponse {
        truncated,
        agents: parsed,
    })
}

pub fn parse_show_response(value: &Value) -> Result<OrcaShowSummary, AdapterError> {
    let root = unwrap_list(value);
    let agent = field(root, &["agent"]).filter(|v| v.is_object()).unwrap_or(root);
    let raw_id = str_at(
        agent,
        &["orcaSessionId", "orca_session_id", "sessionId", "id"],
    )
    .or_else(|| str_at(root, &["orcaSessionId", "orca_session_id", "sessionId"]))
    .ok_or_else(|| AdapterError::InvalidPayload {
        field: "showResponse.orcaSessionId".to_string(),
    })?;
    let opaque_session = session_ref(raw_id);
    let latest = field(agent, &["latestTurn", "currentTurn"]).unwrap_or(agent);
    let raw_turn = str_at(latest, &["turnId", "turn_id", "id"])
        .or_else(|| str_at(agent, &["turnId", "turn_id", "activeTurnId"]))
        .filter(|raw| !raw.trim().is_empty());
    let outcome = parse_outcome_from_object(latest)
        .or_else(|| parse_outcome_from_object(agent))
        .or_else(|| parse_outcome_from_object(root));
    let state_token = state_token(
        str_at(latest, &["status", "state", "outcome"])
            .or_else(|| str_at(agent, &["status", "state"]))
            .or_else(|| str_at(root, &["status", "state"])),
    );
    let root_confirmed = bool_at(root, &["confirmed", "turnConfirmed"]);
    let explicit_confirmed = match (
        bool_at(agent, &["confirmed", "turnConfirmed"]),
        bool_at(latest, &["confirmed", "terminalConfirmed"]),
        root_confirmed,
    ) {
        (Some(false), _, _) | (_, Some(false), _) | (_, _, Some(false)) => Some(false),
        (Some(true), _, _) | (_, Some(true), _) | (_, _, Some(true)) => Some(true),
        _ => None,
    };
    let inferred_confirmed = outcome
        .as_deref()
        .is_some_and(|outcome| outcome != "unknown" && outcome != "unconfirmed")
        || matches!(
            state_token.as_str(),
            "completed"
                | "success"
                | "failed"
                | "error"
                | "cancelled"
                | "canceled"
                | "interrupted"
                | "limited"
                | "ratelimited"
        );
    let confirmed = explicit_confirmed.unwrap_or(inferred_confirmed);
    Ok(OrcaShowSummary {
        session_ref: opaque_session.clone(),
        turn_ref: raw_turn.map(|raw| turn_ref(&opaque_session, raw)),
        outcome,
        state_token,
        confirmed,
        updated_at_ms: u64_at(
            latest,
            &["updatedAtMs", "updated_at_ms", "completedAtMs", "updatedAt"],
        ),
    })
}

fn phase_from_terminal_token(token: &str) -> Option<(ObservedPhase, TerminalEvidence)> {
    match token {
        "success" | "completed" | "done" | "complete" => {
            Some((ObservedPhase::Completed, TerminalEvidence::ShowResponseConfirmed))
        }
        "failed" | "error" | "failure" => {
            Some((ObservedPhase::Failed, TerminalEvidence::ShowResponseConfirmed))
        }
        "cancelled" | "canceled" | "interrupted" | "stopped_by_user" => {
            Some((ObservedPhase::Cancelled, TerminalEvidence::ShowResponseConfirmed))
        }
        "limited" | "ratelimited" | "rate_limit" | "quotaexceeded" | "usage_limit" => {
            Some((ObservedPhase::Limited, TerminalEvidence::ShowResponseConfirmed))
        }
        _ => None,
    }
}

fn build_observation(
    agent: &OrcaAgentSummary,
    show: Option<&OrcaShowSummary>,
    config: &ReplayConfig,
    health: SourceHealth,
    base_coverage: &SourceCoverage,
    capabilities: &SourceCapabilities,
    list_truncated: bool,
) -> TurnObservation {
    let show = show.filter(|show| show.session_ref == agent.session_ref);
    let mut coverage = base_coverage.clone();
    coverage.observed_count = 1;
    if list_truncated {
        coverage.complete = false;
        coverage.truncated = true;
        coverage.add_limitation(CoverageLimitation::TruncatedList);
        coverage.add_limitation(CoverageLimitation::PartialList);
    }

    let show_matches_turn = |show: &OrcaShowSummary| match (
        agent.active_turn_ref.as_deref(),
        show.turn_ref.as_deref(),
    ) {
        (Some(expected), Some(actual)) => expected == actual,
        (Some(_), None) => false,
        (None, _) => true,
    };
    let mut selected_turn = agent.active_turn_ref.clone();
    let mut turn_id_observed = selected_turn.is_some();
    if let Some(show) = show {
        if show_matches_turn(show) {
            if let Some(turn) = &show.turn_ref {
                selected_turn = Some(turn.clone());
                turn_id_observed = true;
            }
        }
    }
    let turn_ref = selected_turn.unwrap_or_else(|| {
        turn_id_observed = false;
        opaque_ref("turn", "orca-unidentified-turn", &agent.session_ref)
    });

    let mut phase;
    let mut wait_kind = None;
    let mut attention = AttentionFlags::default();
    let mut terminal_evidence = None;
    let mut confidence = EvidenceConfidence::DirectObservation;
    let mut coverage_for_result = coverage.clone();

    match agent.state_token.as_str() {
        "working" | "running" | "inprogress" | "active" => {
            phase = ObservedPhase::Running;
        }
        "blocked" | "waiting" => {
            if matches!(
                agent.waiting_for.as_str(),
                "approval" | "permission" | "permissionrequest" | "toolapproval"
            ) {
                phase = ObservedPhase::WaitingApproval;
                wait_kind = Some(WaitKind::Approval);
                attention.approval = true;
            } else if matches!(
                agent.waiting_for.as_str(),
                "input" | "userinput" | "question" | "answer"
            ) {
                phase = ObservedPhase::WaitingInput;
                wait_kind = Some(WaitKind::UserInput);
                attention.input = true;
            } else {
                phase = ObservedPhase::Blocked;
                wait_kind = Some(WaitKind::Blocked);
            }
        }
        "failed" | "error" => {
            phase = ObservedPhase::Failed;
            terminal_evidence = Some(TerminalEvidence::MainAgentOutcome);
            confidence = EvidenceConfidence::Confirmed;
        }
        "limited" | "ratelimited" | "quotaexceeded" => {
            phase = ObservedPhase::Limited;
            terminal_evidence = Some(TerminalEvidence::MainAgentOutcome);
            confidence = EvidenceConfidence::Confirmed;
        }
        "cancelled" | "canceled" | "interrupted" => {
            phase = ObservedPhase::Cancelled;
            terminal_evidence = Some(TerminalEvidence::MainAgentOutcome);
            confidence = EvidenceConfidence::Confirmed;
        }
        "stopped" => {
            phase = ObservedPhase::StoppedUnconfirmed;
            confidence = EvidenceConfidence::Inferred;
            coverage_for_result.add_limitation(CoverageLimitation::MissingTerminalEvidence);
        }
        "idle" | "loaded" => {
            phase = ObservedPhase::Loaded;
        }
        "done" | "completed" => {
            phase = ObservedPhase::StoppedUnconfirmed;
            confidence = EvidenceConfidence::Inferred;
            coverage_for_result.add_limitation(CoverageLimitation::MissingTerminalEvidence);
            let show_matches =
                show.is_some_and(|show| show_matches_turn(show) && show.confirmed);
            let candidate_outcome = if show_matches {
                show.and_then(|show| {
                    show.outcome
                        .as_deref()
                        .or_else(|| Some(show.state_token.as_str()))
                })
            } else {
                None
            }
            .or(agent.explicit_outcome.as_deref());
            if let Some(token) = candidate_outcome {
                if let Some((terminal_phase, evidence)) = phase_from_terminal_token(token) {
                    phase = terminal_phase;
                    terminal_evidence = Some(if show_matches {
                        TerminalEvidence::ShowResponseConfirmed
                    } else {
                        TerminalEvidence::MainAgentOutcome
                    });
                    confidence = EvidenceConfidence::Confirmed;
                    coverage_for_result
                        .limitations
                        .retain(|limitation| *limitation != CoverageLimitation::MissingTerminalEvidence);
                    let _ = evidence;
                }
            }
        }
        _ => {
            phase = ObservedPhase::Unknown;
            confidence = EvidenceConfidence::Unknown;
            coverage_for_result.add_limitation(CoverageLimitation::MissingTerminalEvidence);
        }
    }

    if !phase.is_terminal() {
        if let Some(outcome) = agent.explicit_outcome.as_deref() {
            if let Some((terminal_phase, _)) = phase_from_terminal_token(outcome) {
                phase = terminal_phase;
                terminal_evidence = Some(TerminalEvidence::MainAgentOutcome);
                confidence = EvidenceConfidence::Confirmed;
                coverage_for_result
                    .limitations
                    .retain(|limitation| *limitation != CoverageLimitation::MissingTerminalEvidence);
            }
        }
    }

    if !config.supported {
        phase = ObservedPhase::Unknown;
        confidence = EvidenceConfidence::Unknown;
        terminal_evidence = None;
        coverage_for_result.add_limitation(CoverageLimitation::UnsupportedVersion);
    }

    TurnObservation {
        schema_version: PROVIDER_SCHEMA_VERSION,
        source: SOURCE,
        session_ref: agent.session_ref.clone(),
        turn_ref,
        turn_id_observed,
        root_session_ref: None,
        safe_alias: agent.safe_alias.clone(),
        project_alias: None,
        runtime: agent.runtime,
        phase,
        source_health: if config.supported {
            health
        } else {
            SourceHealth::UnsupportedVersion
        },
        confidence,
        attention,
        wait_kind,
        pending_request_ref: None,
        background: BackgroundKnowledge::Unknown,
        terminal_evidence,
        correlation: agent.correlation.clone(),
        source_version: config.version.clone(),
        observed_at_ms: config.observed_at_ms,
        source_updated_at_ms: agent
            .updated_at_ms
            .or_else(|| show.and_then(|show| show.updated_at_ms)),
        coverage: coverage_for_result,
        capabilities: capabilities.clone(),
    }
}

fn event_from_agent_value(
    value: &Value,
    config: &ReplayConfig,
    health: SourceHealth,
    coverage: &SourceCoverage,
    capabilities: &SourceCapabilities,
) -> Result<SourceEvent, AdapterError> {
    let candidate = field(value, &["agent"]).filter(|v| v.is_object()).unwrap_or(value);
    let raw_id = str_at(
        candidate,
        &["orcaSessionId", "orca_session_id", "sessionId", "id"],
    )
    .ok_or_else(|| AdapterError::InvalidPayload {
        field: "orcaEvent.orcaSessionId".to_string(),
    })?;
    let opaque_session = session_ref(raw_id);
    let raw_turn = str_at(candidate, &["turnId", "activeTurnId", "latestTurnId"])
        .filter(|raw| !raw.trim().is_empty());
    let outcome = parse_outcome_from_object(candidate);
    let state = state_token(str_at(candidate, &["state", "status"]));
    let summary = OrcaAgentSummary {
        session_ref: opaque_session.clone(),
        safe_alias: safe_alias_for(
            SOURCE,
            str_at(candidate, &["safeAlias", "safe_alias"]).or_else(|| str_at(value, &["safeAlias"])),
            &opaque_session,
        ),
        runtime: parse_runtime_for_kind(candidate, config.runtime),
        state_token: if state.is_empty() {
            outcome.clone().unwrap_or_default()
        } else {
            state
        },
        waiting_for: state_token(str_at(candidate, &["waitingFor", "waitReason"])),
        active_turn_ref: raw_turn.map(|raw| turn_ref(&opaque_session, raw)),
        correlation: parse_mapping(candidate),
        explicit_outcome: outcome,
        updated_at_ms: u64_at(candidate, &["updatedAtMs", "updated_at", "updatedAt"]),
    };
    let show = field(value, &["showResponse", "detail"])
        .and_then(|detail| parse_show_response(detail).ok())
        .filter(|show| show.session_ref == opaque_session);
    let observation = build_observation(
        &summary,
        show.as_ref(),
        config,
        health,
        coverage,
        capabilities,
        false,
    );
    let event_kind = if observation.phase.is_terminal() {
        SourceEventKind::TerminalObserved
    } else {
        SourceEventKind::HookObserved
    };
    Ok(SourceEvent {
        schema_version: PROVIDER_SCHEMA_VERSION,
        source: SOURCE,
        event_id: event_ref(
            SOURCE,
            &observation.session_ref,
            &observation.turn_ref,
            &format!("{:?}", observation.phase),
            config.observed_at_ms,
        ),
        kind: event_kind,
        observation,
    })
}

pub fn parse_status_changed_event(
    value: &Value,
    observed_at_ms: u64,
) -> Result<SourceEvent, AdapterError> {
    let config = ReplayConfig {
        version: normalize_version(str_at(value, &["version"])),
        supported: true,
        interface: INTERFACE.to_string(),
        runtime: RuntimeKind::OrcaChat,
        observed_at_ms,
        visible: true,
        truncated: false,
    };
    let coverage = SourceCoverage::complete(SOURCE, INTERFACE);
    let capabilities = SourceCapabilities::read_only(true, true)
        .with_possible_action(NativeActionKind::Prompt);
    event_from_agent_value(value, &config, SourceHealth::Ok, &coverage, &capabilities)
}

struct ReplayConfig {
    version: Option<String>,
    supported: bool,
    interface: String,
    runtime: RuntimeKind,
    observed_at_ms: u64,
    visible: bool,
    truncated: bool,
}

fn build_replay(raw: &str) -> Result<ScriptedAdapter, AdapterError> {
    let root = parse_json(raw)?;
    let list_response = field(&root, &["listResponse", "agentsResponse"])
        .ok_or_else(|| AdapterError::InvalidPayload {
            field: "listResponse".to_string(),
        })?;
    let mut list = parse_list_response(list_response, runtime_at(&root, RuntimeKind::MacOsNative))?;
    let truncated =
        bool_at(&root, &["truncated"]).unwrap_or(false) || list.truncated;
    let config = ReplayConfig {
        version: normalize_version(str_at(&root, &["version", "sourceVersion"])),
        supported: bool_at(&root, &["supported", "versionSupported"]).unwrap_or(true),
        interface: normalize_interface(str_at(&root, &["interface"]), INTERFACE),
        runtime: runtime_at(&root, RuntimeKind::MacOsNative),
        observed_at_ms: u64_at(&root, &["observedAtMs", "observed_at_ms"]).unwrap_or(0),
        visible: bool_at(&root, &["visible", "orcaVisible"]).unwrap_or(true),
        truncated,
    };
    let capabilities = SourceCapabilities::read_only(
        root.get("events").is_some(),
        root.get("events").is_some(),
    )
    .with_possible_action(NativeActionKind::Prompt);
    let (status, health) = if !config.visible {
        (ProbeStatus::NoTrustedSource, SourceHealth::NoTrustedSource)
    } else if !config.supported {
        (
            ProbeStatus::UnsupportedVersion {
                detected: config.version.clone(),
                supported: Some("orca-agent-list schema v1".to_string()),
            },
            SourceHealth::UnsupportedVersion,
        )
    } else if config.truncated {
        (ProbeStatus::Available, SourceHealth::Degraded)
    } else {
        (ProbeStatus::Available, SourceHealth::Ok)
    };
    let probe = ProbeResult {
        source: SOURCE,
        status,
        health,
        version: config.version.clone(),
        interface: config.interface.clone(),
        runtime: config.runtime,
        probed_at_ms: config.observed_at_ms,
        detail_code: (!config.visible).then_some("no_visible_orca_host".to_string()),
    };

    let truncated = config.truncated || list.truncated;
    let mut base_coverage = SourceCoverage::complete(SOURCE, &config.interface);
    if truncated {
        base_coverage.complete = false;
        base_coverage.truncated = true;
        base_coverage.add_limitation(CoverageLimitation::TruncatedList);
        base_coverage.add_limitation(CoverageLimitation::PartialList);
    }
    if !config.visible {
        base_coverage.complete = false;
        base_coverage.add_limitation(CoverageLimitation::NoTrustedSource);
    }
    if !config.supported {
        base_coverage.complete = false;
        base_coverage.add_limitation(CoverageLimitation::UnsupportedVersion);
    }

    let mut shows = HashMap::new();
    for show_value in array_at(&root, &["showResponses", "details"]).into_iter().flatten() {
        let parsed = parse_show_response(show_value)?;
        shows.insert(parsed.session_ref.clone(), parsed);
    }

    let mut observations = Vec::new();
    if config.visible {
        for agent in &list.agents {
            observations.push(build_observation(
                agent,
                shows.get(&agent.session_ref),
                &config,
                health,
                &base_coverage,
                &capabilities,
                truncated,
            ));
        }
    }
    list.agents.clear();
    observations.sort_by(|left, right| left.session_ref.cmp(&right.session_ref));
    base_coverage.observed_count = observations.len();

    let stream_id = format!(
        "orca:{}",
        opaque_ref("stream", "orca-stream", &config.interface)
    );
    let snapshot = SourceSnapshot {
        schema_version: PROVIDER_SCHEMA_VERSION,
        source: SOURCE,
        stream_id: stream_id.clone(),
        cursor: Some(format!("orca:snapshot:{}", config.observed_at_ms)),
        observed_at_ms: config.observed_at_ms,
        complete: base_coverage.complete && !truncated,
        health,
        coverage: base_coverage.clone(),
        observations,
    };

    let mut events = Vec::new();
    for event_value in array_at(&root, &["events"]).into_iter().flatten() {
        let mut event = event_from_agent_value(
            event_value,
            &config,
            health,
            &base_coverage,
            &capabilities,
        )?;
        if config.observed_at_ms > 0 {
            event.observation.observed_at_ms =
                u64_at(event_value, &["observedAtMs", "observed_at_ms"])
                    .unwrap_or(config.observed_at_ms);
        }
        events.push(event);
    }
    let events = dedupe_events(events);
    let deltas = if events.is_empty() {
        Vec::new()
    } else {
        vec![chained_delta(
            SOURCE,
            stream_id,
            &snapshot,
            config.observed_at_ms,
            base_coverage,
            events,
        )]
    };
    Ok(ScriptedAdapter::new(
        SOURCE,
        probe,
        snapshot,
        deltas,
        capabilities,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    const NORMAL: &str = include_str!("../../fixtures/orca/normal.json");
    const TRUNCATED: &str = include_str!("../../fixtures/orca/truncated.json");
    const DONE_UNCONFIRMED: &str = include_str!("../../fixtures/orca/done_unconfirmed.json");
    const DONE_CONFIRMED: &str = include_str!("../../fixtures/orca/done_confirmed.json");
    const UNMAPPED: &str = include_str!("../../fixtures/orca/unmapped_same_dir.json");
    const UNKNOWN_VERSION: &str = include_str!("../../fixtures/orca/unknown_version.json");

    #[test]
    fn normal_covers_chat_and_terminal_with_shapless_runtime() {
        let adapter = OrcaAdapter::from_replay_json(NORMAL).unwrap();
        let snapshot = adapter.snapshot().unwrap();
        assert_eq!(snapshot.observations.len(), 2);
        assert!(snapshot
            .observations
            .iter()
            .all(|obs| obs.phase == ObservedPhase::Running));
        assert!(snapshot
            .observations
            .iter()
            .any(|obs| obs.runtime == RuntimeKind::OrcaChat));
        assert!(snapshot
            .observations
            .iter()
            .any(|obs| obs.runtime == RuntimeKind::OrcaTerminal));
    }

    #[test]
    fn truncated_list_is_partial_and_never_infers_missing_sessions_done() {
        let adapter = OrcaAdapter::from_replay_json(TRUNCATED).unwrap();
        let snapshot = adapter.snapshot().unwrap();
        assert!(!snapshot.complete);
        assert!(snapshot.coverage.truncated);
        assert!(snapshot
            .coverage
            .limitations
            .contains(&CoverageLimitation::TruncatedList));
        assert_eq!(snapshot.observations.len(), 1);
        assert_eq!(snapshot.observations[0].phase, ObservedPhase::Running);
        assert_eq!(snapshot.health, SourceHealth::Degraded);
    }

    #[test]
    fn bare_done_is_stopped_unconfirmed() {
        let adapter = OrcaAdapter::from_replay_json(DONE_UNCONFIRMED).unwrap();
        let observation = &adapter.snapshot().unwrap().observations[0];
        assert_eq!(observation.phase, ObservedPhase::StoppedUnconfirmed);
        assert!(!observation.phase.is_terminal());
        assert!(observation
            .coverage
            .limitations
            .contains(&CoverageLimitation::MissingTerminalEvidence));
    }

    #[test]
    fn show_response_confirms_terminal_without_retaining_reply_text() {
        let adapter = OrcaAdapter::from_replay_json(DONE_CONFIRMED).unwrap();
        let observation = &adapter.snapshot().unwrap().observations[0];
        assert_eq!(observation.phase, ObservedPhase::Completed);
        assert_eq!(
            observation.terminal_evidence,
            Some(TerminalEvidence::ShowResponseConfirmed)
        );
        let json = serde_json::to_string(observation).unwrap();
        assert!(!json.contains("SECRET_REPLY"));
    }

    #[test]
    fn explicit_mapping_merges_with_native_correlation_but_same_cwd_does_not() {
        let mapped = OrcaAdapter::from_replay_json(DONE_CONFIRMED).unwrap();
        let mapped_obs = &mapped.snapshot().unwrap().observations[0];
        let correlation = mapped_obs.correlation.as_ref().unwrap();
        assert_eq!(correlation.provider, SourceKind::Codex);
        assert_eq!(
            correlation.evidence,
            crate::CorrelationEvidence::TrustedHostMapping
        );
        assert!(mapped_obs.correlation_key().starts_with("native:codex:"));

        let unmapped = OrcaAdapter::from_replay_json(UNMAPPED).unwrap();
        let snapshot = unmapped.snapshot().unwrap();
        assert_eq!(snapshot.observations.len(), 2);
        assert!(snapshot
            .observations
            .iter()
            .all(|obs| obs.correlation.is_none()));
        assert_ne!(
            snapshot.observations[0].correlation_key(),
            snapshot.observations[1].correlation_key()
        );
    }

    #[test]
    fn unknown_version_degrades_to_unknown() {
        let adapter = OrcaAdapter::from_replay_json(UNKNOWN_VERSION).unwrap();
        let snapshot = adapter.snapshot().unwrap();
        assert_eq!(snapshot.health, SourceHealth::UnsupportedVersion);
        assert!(snapshot
            .observations
            .iter()
            .all(|obs| obs.phase == ObservedPhase::Unknown));
    }

    #[test]
    fn invisible_host_and_unverified_mapping_do_not_invent_state() {
        let hidden = OrcaAdapter::from_replay_json(
            r#"{
              "version": "1.4.0",
              "visible": false,
              "observedAtMs": 1700000106000,
              "listResponse": {"agents": []}
            }"#,
        )
        .unwrap();
        assert!(matches!(hidden.probe().status, ProbeStatus::NoTrustedSource));
        let hidden_snapshot = hidden.snapshot().unwrap();
        assert!(hidden_snapshot.observations.is_empty());
        assert!(hidden_snapshot
            .coverage
            .limitations
            .contains(&CoverageLimitation::NoTrustedSource));

        let unverified = OrcaAdapter::from_replay_json(
            r#"{
              "version": "1.4.0",
              "observedAtMs": 1700000107000,
              "listResponse": {"agents": [{
                "orcaSessionId": "orca-unverified-1",
                "kind": "chat",
                "state": "done",
                "activeTurnId": "turn-unverified-1",
                "explicitNativeMapping": {
                  "verified": false,
                  "provider": "codex",
                  "nativeSessionId": "codex-normal-1"
                }
              }]}
            }"#,
        )
        .unwrap();
        let observation = &unverified.snapshot().unwrap().observations[0];
        assert_eq!(observation.phase, ObservedPhase::StoppedUnconfirmed);
        assert!(observation.correlation.is_none());
    }

    #[test]
    fn terminal_plugin_event_can_confirm_a_new_turn() {
        let event = parse_status_changed_event(
            &serde_json::json!({
                "type": "agent.status.changed",
                "agent": {
                    "orcaSessionId": "orca-event",
                    "kind": "chat",
                    "state": "working",
                    "turnId": "turn-9",
                    "mainAgent": {"outcome": "success"},
                    "safeAlias": "event task",
                    "reply": "SECRET_EVENT_TEXT"
                }
            }),
            1700000004000,
        )
        .unwrap();
        assert_eq!(event.observation.phase, ObservedPhase::Completed);
        assert_eq!(
            event.observation.terminal_evidence,
            Some(TerminalEvidence::MainAgentOutcome)
        );
        assert!(event.observation.turn_id_observed);
        assert!(!serde_json::to_string(&event).unwrap().contains("SECRET"));
    }

    #[test]
    fn working_state_without_terminal_outcome_stays_running() {
        let base = serde_json::json!({
            "type": "agent.status.changed",
            "agent": {
                "orcaSessionId": "orca-working",
                "kind": "terminal",
                "state": "working",
                "turnId": "turn-10",
                "safeAlias": "working task"
            }
        });
        let running = parse_status_changed_event(&base, 1_700_000_000_500).unwrap();
        assert_eq!(running.observation.phase, ObservedPhase::Running);
        assert_eq!(running.observation.terminal_evidence, None);

        let mut non_terminal = base;
        non_terminal["agent"]["mainAgent"] = serde_json::json!({"outcome": "running"});
        let still_running =
            parse_status_changed_event(&non_terminal, 1_700_000_000_600).unwrap();
        assert_eq!(still_running.observation.phase, ObservedPhase::Running);
        assert_eq!(still_running.observation.terminal_evidence, None);
    }

    #[test]
    fn explicit_unconfirmed_show_and_missing_turn_id_stay_unconfirmed() {
        let vetoed = OrcaAdapter::from_replay_json(
            r#"{
              "version": "1.4.0",
              "observedAtMs": 1700000108000,
              "listResponse": {"agents": [{
                "orcaSessionId": "orca-confirmed-false-1",
                "kind": "chat",
                "state": "done",
                "activeTurnId": "turn-confirmed-false-1"
              }]},
              "showResponses": [{
                "agent": {
                  "orcaSessionId": "orca-confirmed-false-1",
                  "turnId": "turn-confirmed-false-1",
                  "outcome": "success",
                  "confirmed": false
                }
              }]
            }"#,
        )
        .unwrap();
        let vetoed_obs = &vetoed.snapshot().unwrap().observations[0];
        assert_eq!(vetoed_obs.phase, ObservedPhase::StoppedUnconfirmed);
        assert!(!vetoed_obs.phase.is_terminal());
        assert!(vetoed_obs
            .coverage
            .limitations
            .contains(&CoverageLimitation::MissingTerminalEvidence));

        let missing_turn = OrcaAdapter::from_replay_json(
            r#"{
              "version": "1.4.0",
              "observedAtMs": 1700000109000,
              "listResponse": {"agents": [{
                "orcaSessionId": "orca-missing-show-turn-1",
                "kind": "chat",
                "state": "done",
                "activeTurnId": "turn-known-1"
              }]},
              "showResponses": [{
                "agent": {
                  "orcaSessionId": "orca-missing-show-turn-1",
                  "outcome": "success",
                  "confirmed": true
                }
              }]
            }"#,
        )
        .unwrap();
        let missing_obs = &missing_turn.snapshot().unwrap().observations[0];
        assert_eq!(missing_obs.phase, ObservedPhase::StoppedUnconfirmed);
        assert!(missing_obs
            .coverage
            .limitations
            .contains(&CoverageLimitation::MissingTerminalEvidence));
    }

    #[test]
    fn inner_truncated_list_degrades_probe_and_snapshot_health() {
        let adapter = OrcaAdapter::from_replay_json(
            r#"{
              "version": "1.4.0",
              "observedAtMs": 1700000110000,
              "listResponse": {
                "truncated": true,
                "agents": [{
                  "orcaSessionId": "orca-inner-truncated-1",
                  "kind": "terminal",
                  "state": "working",
                  "activeTurnId": "turn-inner-truncated-1"
                }]
              }
            }"#,
        )
        .unwrap();
        assert_eq!(adapter.probe().health, SourceHealth::Degraded);
        let snapshot = adapter.snapshot().unwrap();
        assert_eq!(snapshot.health, SourceHealth::Degraded);
        assert!(snapshot.coverage.truncated);
        assert!(!snapshot.complete);
        assert!(snapshot
            .coverage
            .limitations
            .contains(&CoverageLimitation::TruncatedList));
        assert_eq!(snapshot.observations.len(), 1);
        assert_eq!(snapshot.observations[0].phase, ObservedPhase::Running);
    }
}
