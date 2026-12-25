use std::collections::{HashMap, HashSet};

use serde_json::Value;

use crate::model::{
    AttentionFlags, BackgroundKnowledge, CorrelationEvidence, NativeActionKind, NativeCorrelation,
    EvidenceConfidence, ObservedPhase, ProbeResult, SourceCapabilities, SourceCoverage,
    SourceEvent, SourceEventKind, SourceHealth, SourceSnapshot, SourceKind, TerminalEvidence,
    TurnObservation, WaitKind, PROVIDER_SCHEMA_VERSION,
};
use crate::redact::{
    event_ref, fallback_safe_alias, normalize_safe_label, opaque_ref, safe_alias_for,
    self_correlation,
};
use crate::replay::{chained_delta, dedupe_events, ScriptedAdapter};
use crate::util::{
    array_at, bool_at, field, normalize_interface, normalize_version, parse_json, runtime_at,
    response_truncated, state_token, str_at, u64_at,
};
use crate::{AdapterError, ProbeStatus as Status, RuntimeKind, SourceAdapter, SourceDelta};

pub const INTERFACE: &str = "codex-app-server-readonly";
pub const SOURCE: SourceKind = SourceKind::Codex;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CodexLoadedThread {
    pub loaded: bool,
    pub session_ref: String,
    pub correlation: NativeCorrelation,
    pub safe_alias: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CodexThreadRead {
    pub session_ref: String,
    pub correlation: NativeCorrelation,
    pub safe_alias: String,
    pub project_alias: Option<String>,
    pub runtime: RuntimeKind,
    pub state_token: String,
    pub waiting_approval: bool,
    pub waiting_input: bool,
    pub pending_request_ref: Option<String>,
    pub active_turn_ref: Option<String>,
    pub current_turn: Option<CodexTurnSummary>,
    pub updated_at_ms: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CodexTurnSummary {
    pub session_ref: String,
    pub turn_ref: String,
    pub turn_id_observed: bool,
    pub status_token: String,
    pub active: bool,
    pub background: BackgroundKnowledge,
    pub terminal_evidence: Option<TerminalEvidence>,
    pub updated_at_ms: Option<u64>,
}

#[derive(Debug, Clone)]
pub struct CodexAdapter {
    replay: ScriptedAdapter,
}

impl CodexAdapter {
    pub fn from_replay_json(raw: &str) -> Result<Self, AdapterError> {
        Ok(Self {
            replay: build_replay(raw)?,
        })
    }

    pub fn inner(&self) -> &ScriptedAdapter {
        &self.replay
    }
}

impl SourceAdapter for CodexAdapter {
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
    opaque_ref("session", "codex-session", raw)
}

fn turn_ref(session: &str, raw: &str) -> String {
    opaque_ref("turn", "codex-turn", &format!("{session}:{raw}"))
}

fn request_ref(session: &str, raw: &str) -> String {
    opaque_ref("request", "codex-request", &format!("{session}:{raw}"))
}

fn response_object(value: &Value) -> &Value {
    field(value, &["response", "result"]).unwrap_or(value)
}

fn response_list<'a>(value: &'a Value, keys: &[&str]) -> Option<&'a Vec<Value>> {
    let value = response_object(value);
    array_at(value, keys).or_else(|| value.as_array())
}

fn text_state(value: &Value) -> String {
    if let Some(raw) = str_at(value, &["status", "state", "phase"]) {
        return state_token(Some(raw));
    }
    if let Some(status) = field(value, &["status", "state", "phase"]) {
        if let Some(raw) = str_at(status, &["type", "state", "kind", "value"]) {
            return state_token(Some(raw));
        }
    }
    String::new()
}

fn parse_background(value: &Value) -> BackgroundKnowledge {
    if bool_at(value, &["backgroundKnown", "background_known"]) == Some(false) {
        return BackgroundKnowledge::Unknown;
    }
    if let Some(active) = bool_at(
        value,
        &[
            "backgroundPending",
            "backgroundActive",
            "background_pending",
            "background_active",
        ],
    ) {
        return if active {
            BackgroundKnowledge::Pending {
                count: u64_at(value, &["backgroundCount", "backgroundTaskCount"])
                    .map(|count| count.min(u32::MAX as u64) as u32),
            }
        } else {
            BackgroundKnowledge::ConfirmedIdle
        };
    }
    if let Some(fully_idle) = bool_at(value, &["fullyIdle", "fully_idle"]) {
        return if fully_idle {
            BackgroundKnowledge::ConfirmedIdle
        } else {
            BackgroundKnowledge::Pending { count: None }
        };
    }
    if let Some(tasks) = array_at(value, &["backgroundTasks", "background_tasks"]) {
        return if tasks.is_empty() {
            BackgroundKnowledge::ConfirmedIdle
        } else {
            BackgroundKnowledge::Pending {
                count: Some(tasks.len().min(u32::MAX as usize) as u32),
            }
        };
    }
    if let Some(count) = u64_at(value, &["backgroundCount", "background_count"]) {
        return if count == 0 {
            BackgroundKnowledge::ConfirmedIdle
        } else {
            BackgroundKnowledge::Pending {
                count: Some(count.min(u32::MAX as u64) as u32),
            }
        };
    }
    BackgroundKnowledge::Unknown
}

fn terminal_for_status(token: &str, evidence: TerminalEvidence) -> Option<(ObservedPhase, TerminalEvidence)> {
    let phase = match token {
        "failed" | "error" | "failure" => ObservedPhase::Failed,
        "cancelled" | "canceled" | "interrupted" => ObservedPhase::Cancelled,
        "limited" | "ratelimited" | "quotaexceeded" | "limitreached" => ObservedPhase::Limited,
        _ => return None,
    };
    Some((phase, evidence))
}

fn parse_turn_object(
    turn: &Value,
    session: &str,
    evidence: TerminalEvidence,
    default_active: bool,
) -> Result<CodexTurnSummary, AdapterError> {
    if !turn.is_object() {
        return Err(AdapterError::InvalidPayload {
            field: "turn".to_string(),
        });
    }
    let raw_id = str_at(turn, &["id", "turnId", "turn_id"]).filter(|raw| !raw.trim().is_empty());
    let (turn_ref, turn_id_observed) = match raw_id {
        Some(raw) => (turn_ref(session, raw), true),
        None => (
            opaque_ref("turn", "codex-unidentified-turn", session),
            false,
        ),
    };
    let status_token = text_state(turn);
    let background = parse_background(turn);
    let active = bool_at(turn, &["isActive", "active", "current"]).unwrap_or(default_active);
    let terminal_evidence = terminal_for_status(&status_token, evidence)
        .map(|(_, evidence)| evidence)
        .or_else(|| {
            matches!(
                status_token.as_str(),
                "completed" | "done" | "success"
            )
            .then_some(evidence)
        });
    Ok(CodexTurnSummary {
        session_ref: session.to_string(),
        turn_ref,
        turn_id_observed,
        status_token,
        active,
        background,
        terminal_evidence,
        updated_at_ms: u64_at(
            turn,
            &[
                "updatedAtMs",
                "updated_at_ms",
                "completedAtMs",
                "completed_at_ms",
                "updatedAt",
            ],
        ),
    })
}

pub fn parse_loaded_list_response(value: &Value) -> Result<Vec<CodexLoadedThread>, AdapterError> {
    let Some(items) = response_list(value, &["data", "threads", "items"]) else {
        return Err(AdapterError::InvalidPayload {
            field: "loadedList".to_string(),
        });
    };
    let mut threads = Vec::new();
    for item in items {
        let Some(raw_id) = str_at(item, &["threadId", "thread_id", "id"]) else {
            return Err(AdapterError::InvalidPayload {
                field: "loadedList.threadId".to_string(),
            });
        };
        let opaque_session = session_ref(raw_id);
        threads.push(CodexLoadedThread {
            loaded: bool_at(item, &["loaded"]).unwrap_or(true),
            safe_alias: safe_alias_for(
                SOURCE,
                str_at(item, &["safeAlias", "safe_alias"]),
                &opaque_session,
            ),
            correlation: self_correlation(
                SOURCE,
                raw_id,
                CorrelationEvidence::ExplicitNativeId,
            ),
            session_ref: opaque_session,
        });
    }
    Ok(threads)
}

pub fn parse_thread_read_response(
    value: &Value,
    fallback_runtime: RuntimeKind,
) -> Result<CodexThreadRead, AdapterError> {
    let value = response_object(value);
    let thread = field(value, &["thread"]).unwrap_or(value);
    let Some(raw_id) = str_at(thread, &["id", "threadId", "thread_id"]) else {
        return Err(AdapterError::InvalidPayload {
            field: "threadRead.threadId".to_string(),
        });
    };
    let opaque_session = session_ref(raw_id);
    let waiting_approval = bool_at(thread, &["waitingOnApproval", "waiting_on_approval"])
        .unwrap_or(false);
    let waiting_input =
        bool_at(thread, &["waitingOnUserInput", "waiting_on_user_input"]).unwrap_or(false);
    let pending_raw = str_at(
        thread,
        &[
            "pendingRequestId",
            "pending_request_id",
            "approvalRequestId",
            "requestId",
        ],
    );
    let raw_active_turn =
        str_at(thread, &["activeTurnId", "active_turn_id", "currentTurnId"]).filter(|s| !s.is_empty());
    let active_turn_ref = raw_active_turn.map(|raw| turn_ref(&opaque_session, raw));
    let current_turn = field(thread, &["currentTurn", "current_turn"])
        .filter(|value| value.is_object())
        .map(|value| {
            parse_turn_object(
                value,
                &opaque_session,
                TerminalEvidence::HostReportedStatus,
                true,
            )
        })
        .transpose()?;

    Ok(CodexThreadRead {
        safe_alias: safe_alias_for(
            SOURCE,
            str_at(thread, &["safeAlias", "safe_alias"]),
            &opaque_session,
        ),
        project_alias: normalize_safe_label(str_at(
            thread,
            &["projectAlias", "project_alias"],
        )),
        runtime: runtime_at(thread, fallback_runtime),
        state_token: text_state(thread),
        waiting_approval,
        waiting_input,
        pending_request_ref: pending_raw
            .map(|raw| request_ref(&opaque_session, raw)),
        active_turn_ref,
        current_turn,
        updated_at_ms: u64_at(
            thread,
            &["updatedAtMs", "updated_at_ms", "updatedAt"],
        ),
        correlation: self_correlation(
            SOURCE,
            raw_id,
            CorrelationEvidence::ExplicitNativeId,
        ),
        session_ref: opaque_session,
    })
}

pub fn parse_turns_list_response(
    value: &Value,
    opaque_session_ref: &str,
) -> Result<Vec<CodexTurnSummary>, AdapterError> {
    let Some(items) = response_list(value, &["data", "turns", "items"]) else {
        return Err(AdapterError::InvalidPayload {
            field: "turnsList".to_string(),
        });
    };
    items
        .iter()
        .map(|turn| {
            parse_turn_object(
                turn,
                opaque_session_ref,
                TerminalEvidence::HostReportedStatus,
                false,
            )
        })
        .collect()
}

fn hook_name(value: &Value) -> String {
    let raw = str_at(
        value,
        &["hook", "hookEventName", "hook_event_name", "event", "method"],
    )
    .unwrap_or_default();
    state_token(Some(raw))
}

fn parse_hook_observation(
    value: &Value,
    observed_at_ms: u64,
    supported: bool,
    base_health: SourceHealth,
    base_coverage: &SourceCoverage,
    version: Option<&str>,
    capabilities: &SourceCapabilities,
) -> Result<(SourceEventKind, TurnObservation), AdapterError> {
    let event_name = hook_name(value);
    let raw_session = str_at(
        value,
        &["sessionId", "session_id", "threadId", "thread_id"],
    )
    .ok_or_else(|| AdapterError::InvalidPayload {
        field: "hook.sessionId".to_string(),
    })?;
    let opaque_session = session_ref(raw_session);
    let raw_turn = str_at(value, &["turnId", "turn_id", "turn"]).filter(|s| !s.is_empty());
    let (turn, turn_id_observed) = match raw_turn {
        Some(raw) => (turn_ref(&opaque_session, raw), true),
        None => (
            opaque_ref("turn", "codex-hook-turn", &opaque_session),
            false,
        ),
    };
    let background = parse_background(value);
    let request = str_at(
        value,
        &["requestId", "request_id", "approvalRequestId", "toolUseId"],
    )
    .map(|raw| request_ref(&opaque_session, raw));

    let mut attention = AttentionFlags::default();
    let mut phase;
    let mut wait_kind = None;
    let mut terminal_evidence = None;
    let mut confidence = EvidenceConfidence::DirectObservation;
    let mut coverage = base_coverage.clone();

    match event_name.as_str() {
        "permissionrequest" | "approvalrequest" => {
            phase = ObservedPhase::WaitingApproval;
            attention.approval = true;
            wait_kind = Some(WaitKind::Approval);
        }
        "userinputrequest" | "questionrequest" => {
            phase = ObservedPhase::WaitingInput;
            attention.input = true;
            wait_kind = Some(WaitKind::UserInput);
        }
        "userpromptsubmit" | "turnstarted" | "userprompt" => {
            phase = ObservedPhase::Running;
        }
        "stop" | "turncompleted" => match background {
            BackgroundKnowledge::Pending { .. } => {
                phase = ObservedPhase::Background;
                wait_kind = Some(WaitKind::Background);
            }
            BackgroundKnowledge::NoneKnown | BackgroundKnowledge::ConfirmedIdle => {
                phase = ObservedPhase::Completed;
                terminal_evidence = Some(TerminalEvidence::HookStop);
                confidence = EvidenceConfidence::Confirmed;
            }
            BackgroundKnowledge::Unknown => {
                phase = ObservedPhase::StoppedUnconfirmed;
                terminal_evidence = Some(TerminalEvidence::HookStop);
                confidence = EvidenceConfidence::Inferred;
                coverage.add_limitation(crate::CoverageLimitation::MissingBackgroundStatus);
            }
        },
        "stopfailure" | "turnfailed" => {
            let failure = state_token(str_at(value, &["failureType", "failure_type", "reason"]));
            if matches!(
                failure.as_str(),
                "ratelimit"
                    | "ratelimited"
                    | "quotaexceeded"
                    | "limitreached"
                    | "usagelimit"
                    | "tokenlimit"
                    | "tokenbudget"
                    | "calllimit"
            ) {
                phase = ObservedPhase::Limited;
                terminal_evidence = Some(TerminalEvidence::HookFailure);
            } else if matches!(
                failure.as_str(),
                "cancelled" | "canceled" | "interrupted" | "cancel" | "usercancelled"
            ) {
                phase = ObservedPhase::Cancelled;
                terminal_evidence = Some(TerminalEvidence::HookFailure);
            } else {
                phase = ObservedPhase::Failed;
                terminal_evidence = Some(TerminalEvidence::HookFailure);
            }
            confidence = EvidenceConfidence::Confirmed;
        }
        "interrupt" | "interrupted" | "turninterrupted" => {
            phase = ObservedPhase::Cancelled;
            terminal_evidence = Some(TerminalEvidence::HookInterrupt);
            confidence = EvidenceConfidence::Confirmed;
        }
        _ => {
            phase = ObservedPhase::Unknown;
            confidence = EvidenceConfidence::Unknown;
            coverage.add_limitation(crate::CoverageLimitation::MissingTerminalEvidence);
        }
    }

    if !supported {
        phase = ObservedPhase::Unknown;
        confidence = EvidenceConfidence::Unknown;
        terminal_evidence = None;
        coverage.add_limitation(crate::CoverageLimitation::UnsupportedVersion);
    }

    let safe_alias = safe_alias_for(
        SOURCE,
        str_at(value, &["safeAlias", "safe_alias"]),
        &opaque_session,
    );
    let observation = TurnObservation {
        schema_version: PROVIDER_SCHEMA_VERSION,
        source: SOURCE,
        session_ref: opaque_session.clone(),
        turn_ref: turn,
        turn_id_observed,
        root_session_ref: None,
        safe_alias,
        project_alias: normalize_safe_label(str_at(
            value,
            &["projectAlias", "project_alias"],
        )),
        runtime: runtime_at(value, RuntimeKind::Unknown),
        phase,
        source_health: if supported {
            base_health
        } else {
            SourceHealth::UnsupportedVersion
        },
        confidence,
        attention,
        wait_kind,
        pending_request_ref: request,
        background,
        terminal_evidence,
        correlation: Some(self_correlation(
            SOURCE,
            raw_session,
            CorrelationEvidence::ExplicitNativeId,
        )),
        source_version: version.map(str::to_string),
        observed_at_ms,
        source_updated_at_ms: u64_at(
            value,
            &["updatedAtMs", "updated_at_ms", "timestampMs"],
        ),
        coverage,
        capabilities: capabilities.clone(),
    };
    let event_kind = if phase.is_terminal() {
        SourceEventKind::TerminalObserved
    } else {
        SourceEventKind::HookObserved
    };
    Ok((event_kind, observation))
}

pub fn parse_hook_event(value: &Value, observed_at_ms: u64) -> Result<SourceEvent, AdapterError> {
    let coverage = SourceCoverage::complete(SOURCE, INTERFACE);
    let capabilities = SourceCapabilities::read_only(true, true);
    let (event_kind, observation) = parse_hook_observation(
        value,
        observed_at_ms,
        true,
        SourceHealth::Ok,
        &coverage,
        None,
        &capabilities,
    )?;
    Ok(SourceEvent {
        schema_version: PROVIDER_SCHEMA_VERSION,
        source: SOURCE,
        event_id: event_ref(
            SOURCE,
            &observation.session_ref,
            &observation.turn_ref,
            &format!("{:?}", observation.phase),
            observed_at_ms,
        ),
        kind: event_kind,
        observation,
    })
}

pub fn parse_turn_completed_event(
    value: &Value,
    observed_at_ms: u64,
) -> Result<SourceEvent, AdapterError> {
    let params = field(value, &["params"]).unwrap_or(value);
    let turn = field(params, &["turn"]).unwrap_or(params);
    let Some(raw_session) = str_at(params, &["threadId", "sessionId", "thread_id"]) else {
        return Err(AdapterError::InvalidPayload {
            field: "turnCompleted.threadId".to_string(),
        });
    };
    let opaque_session = session_ref(raw_session);
    let summary = parse_turn_object(
        turn,
        &opaque_session,
        TerminalEvidence::TurnCompletedEvent,
        false,
    )?;
    let (phase, terminal_evidence, confidence) = match summary.status_token.as_str() {
        "completed" | "done" | "success" => match summary.background {
            BackgroundKnowledge::Pending { .. } => (
                ObservedPhase::Background,
                None,
                EvidenceConfidence::DirectObservation,
            ),
            BackgroundKnowledge::NoneKnown | BackgroundKnowledge::ConfirmedIdle => (
                ObservedPhase::Completed,
                summary.terminal_evidence,
                EvidenceConfidence::Confirmed,
            ),
            BackgroundKnowledge::Unknown => (
                ObservedPhase::StoppedUnconfirmed,
                summary.terminal_evidence,
                EvidenceConfidence::Inferred,
            ),
        },
        "failed" | "error" | "failure" => (
            ObservedPhase::Failed,
            summary.terminal_evidence,
            EvidenceConfidence::Confirmed,
        ),
        "cancelled" | "canceled" | "interrupted" => (
            ObservedPhase::Cancelled,
            summary.terminal_evidence,
            EvidenceConfidence::Confirmed,
        ),
        "limited" | "ratelimited" | "quotaexceeded" => (
            ObservedPhase::Limited,
            summary.terminal_evidence,
            EvidenceConfidence::Confirmed,
        ),
        "inprogress" | "running" | "working" | "active" => (
            ObservedPhase::Running,
            None,
            EvidenceConfidence::DirectObservation,
        ),
        "waitingapproval" => (
            ObservedPhase::WaitingApproval,
            None,
            EvidenceConfidence::DirectObservation,
        ),
        "waitinguserinput" | "waitinginput" => (
            ObservedPhase::WaitingInput,
            None,
            EvidenceConfidence::DirectObservation,
        ),
        "background" => (
            ObservedPhase::Background,
            None,
            EvidenceConfidence::DirectObservation,
        ),
        _ => (
            ObservedPhase::Unknown,
            None,
            EvidenceConfidence::Unknown,
        ),
    };
    let mut coverage = SourceCoverage::complete(SOURCE, INTERFACE);
    if phase == ObservedPhase::StoppedUnconfirmed {
        coverage.add_limitation(crate::CoverageLimitation::MissingBackgroundStatus);
    }
    if phase == ObservedPhase::Unknown {
        coverage.add_limitation(crate::CoverageLimitation::MissingTerminalEvidence);
    }
    let capabilities = SourceCapabilities::read_only(true, true);
    let observation = TurnObservation {
        schema_version: PROVIDER_SCHEMA_VERSION,
        source: SOURCE,
        session_ref: opaque_session.clone(),
        turn_ref: summary.turn_ref.clone(),
        turn_id_observed: summary.turn_id_observed,
        root_session_ref: None,
        safe_alias: safe_alias_for(
            SOURCE,
            str_at(params, &["safeAlias", "safe_alias"]),
            &opaque_session,
        ),
        project_alias: normalize_safe_label(str_at(
            params,
            &["projectAlias", "project_alias"],
        )),
        runtime: runtime_at(params, RuntimeKind::Unknown),
        phase,
        source_health: SourceHealth::Ok,
        confidence,
        attention: AttentionFlags::default(),
        wait_kind: None,
        pending_request_ref: None,
        background: summary.background,
        terminal_evidence,
        correlation: Some(self_correlation(
            SOURCE,
            raw_session,
            CorrelationEvidence::ExplicitNativeId,
        )),
        source_version: normalize_version(str_at(params, &["version"])),
        observed_at_ms,
        source_updated_at_ms: summary.updated_at_ms,
        coverage,
        capabilities,
    };
    Ok(SourceEvent {
        schema_version: PROVIDER_SCHEMA_VERSION,
        source: SOURCE,
        event_id: event_ref(
            SOURCE,
            &observation.session_ref,
            &observation.turn_ref,
            &format!("{:?}", observation.phase),
            observed_at_ms,
        ),
        kind: if phase.is_terminal() {
            SourceEventKind::TerminalObserved
        } else {
            SourceEventKind::StateChanged
        },
        observation,
    })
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

fn parse_replay_config(root: &Value) -> ReplayConfig {
    ReplayConfig {
        version: normalize_version(str_at(root, &["version", "sourceVersion"])),
        supported: bool_at(root, &["supported", "versionSupported"]).unwrap_or(true),
        interface: normalize_interface(str_at(root, &["interface"]), INTERFACE),
        runtime: runtime_at(root, RuntimeKind::MacOsNative),
        observed_at_ms: u64_at(root, &["observedAtMs", "observed_at_ms"]).unwrap_or(0),
        visible: bool_at(root, &["appServerVisible", "visible"]).unwrap_or(true),
        truncated: bool_at(root, &["truncated", "listTruncated"]).unwrap_or(false),
    }
}

fn read_raw_thread_id(response: &Value) -> Option<&str> {
    let response = response_object(response);
    let thread = field(response, &["thread"]).unwrap_or(response);
    str_at(thread, &["id", "threadId", "thread_id"])
}

fn build_observation(
    loaded: Option<&CodexLoadedThread>,
    read: Option<&CodexThreadRead>,
    turns: &[CodexTurnSummary],
    config: &ReplayConfig,
    base_health: SourceHealth,
    base_coverage: &SourceCoverage,
    capabilities: &SourceCapabilities,
    hooks_present: bool,
) -> Option<TurnObservation> {
    let opaque_session = read
        .map(|read| read.session_ref.clone())
        .or_else(|| loaded.map(|loaded| loaded.session_ref.clone()))?;
    let correlation = read
        .map(|read| read.correlation.clone())
        .or_else(|| loaded.map(|loaded| loaded.correlation.clone()))?;
    let safe_alias = read
        .map(|read| read.safe_alias.clone())
        .or_else(|| loaded.map(|loaded| loaded.safe_alias.clone()))
        .unwrap_or_else(|| fallback_safe_alias(SOURCE, &opaque_session));
    let runtime = read
        .map(|read| read.runtime)
        .filter(|runtime| *runtime != RuntimeKind::Unknown)
        .unwrap_or(config.runtime);
    let mut coverage = base_coverage.clone();
    coverage.observed_count = 1;
    if hooks_present {
        coverage.add_limitation(crate::CoverageLimitation::HookOnly);
    }

    let selected_turn = if let Some(active_ref) = read.and_then(|read| read.active_turn_ref.as_deref()) {
        turns
            .iter()
            .find(|turn| turn.turn_ref == active_ref)
            .cloned()
            .or_else(|| {
                read.and_then(|read| read.current_turn.clone())
                    .filter(|turn| turn.turn_ref == active_ref)
            })
    } else {
        turns
            .iter()
            .find(|turn| turn.active)
            .cloned()
            .or_else(|| read.and_then(|read| read.current_turn.clone()))
    };

    let waiting_approval = read.is_some_and(|read| read.waiting_approval);
    let waiting_input = read.is_some_and(|read| read.waiting_input);
    let read_state = read.map(|read| read.state_token.as_str()).unwrap_or("");
    let (turn_ref, turn_id_observed) = match &selected_turn {
        Some(turn) => (turn.turn_ref.clone(), turn.turn_id_observed),
        None => (
            opaque_ref("turn", "codex-loaded-only", &opaque_session),
            false,
        ),
    };

    let background = selected_turn
        .as_ref()
        .map(|turn| turn.background)
        .unwrap_or(BackgroundKnowledge::Unknown);
    let mut terminal_evidence = selected_turn
        .as_ref()
        .and_then(|turn| turn.terminal_evidence);
    let mut confidence = EvidenceConfidence::DirectObservation;
    let mut phase = if waiting_approval {
        ObservedPhase::WaitingApproval
    } else if waiting_input {
        ObservedPhase::WaitingInput
    } else if let Some(turn) = selected_turn.as_ref() {
        match turn.status_token.as_str() {
            "completed" | "done" | "success" => match turn.background {
                BackgroundKnowledge::Pending { .. } => ObservedPhase::Background,
                BackgroundKnowledge::NoneKnown | BackgroundKnowledge::ConfirmedIdle => {
                    confidence = EvidenceConfidence::Confirmed;
                    ObservedPhase::Completed
                }
                BackgroundKnowledge::Unknown => {
                    confidence = EvidenceConfidence::Inferred;
                    coverage.add_limitation(
                        crate::CoverageLimitation::MissingBackgroundStatus,
                    );
                    coverage.add_limitation(
                        crate::CoverageLimitation::MissingTerminalEvidence,
                    );
                    ObservedPhase::StoppedUnconfirmed
                }
            },
            "failed" | "error" | "failure" => {
                confidence = EvidenceConfidence::Confirmed;
                ObservedPhase::Failed
            }
            "cancelled" | "canceled" | "interrupted" => {
                confidence = EvidenceConfidence::Confirmed;
                ObservedPhase::Cancelled
            }
            "limited" | "ratelimited" | "quotaexceeded" | "limitreached" => {
                confidence = EvidenceConfidence::Confirmed;
                ObservedPhase::Limited
            }
            "background" => ObservedPhase::Background,
            "waitingapproval" => ObservedPhase::WaitingApproval,
            "waitinguserinput" | "waitinginput" => ObservedPhase::WaitingInput,
            "inprogress" | "running" | "working" | "active" => ObservedPhase::Running,
            "idle" | "loaded" => ObservedPhase::Loaded,
            "stopped" | "doneunconfirmed" => {
                confidence = EvidenceConfidence::Inferred;
                coverage.add_limitation(
                    crate::CoverageLimitation::MissingTerminalEvidence,
                );
                ObservedPhase::StoppedUnconfirmed
            }
            _ => {
                confidence = EvidenceConfidence::Unknown;
                coverage.add_limitation(
                    crate::CoverageLimitation::MissingTerminalEvidence,
                );
                ObservedPhase::Unknown
            }
        }
    } else {
        match read_state {
            "running" | "inprogress" | "working" | "active" => ObservedPhase::Running,
            "waitingapproval" => ObservedPhase::WaitingApproval,
            "waitinguserinput" | "waitinginput" => ObservedPhase::WaitingInput,
            "mainreplycomplete" | "background" => ObservedPhase::Background,
            "failed" | "error" => {
                confidence = EvidenceConfidence::Confirmed;
                terminal_evidence = Some(TerminalEvidence::HostReportedStatus);
                ObservedPhase::Failed
            }
            "limited" | "ratelimited" => {
                confidence = EvidenceConfidence::Confirmed;
                terminal_evidence = Some(TerminalEvidence::HostReportedStatus);
                ObservedPhase::Limited
            }
            "cancelled" | "canceled" | "interrupted" => {
                confidence = EvidenceConfidence::Confirmed;
                terminal_evidence = Some(TerminalEvidence::HostReportedStatus);
                ObservedPhase::Cancelled
            }
            "idle" | "loaded" | "notloaded" => {
                if read.is_none() {
                    coverage.add_limitation(
                        crate::CoverageLimitation::LoadedWithoutState,
                    );
                }
                ObservedPhase::Loaded
            }
            "done" | "completed" | "stopped" => {
                confidence = EvidenceConfidence::Inferred;
                coverage.add_limitation(
                    crate::CoverageLimitation::MissingBackgroundStatus,
                );
                coverage.add_limitation(
                    crate::CoverageLimitation::MissingTerminalEvidence,
                );
                ObservedPhase::StoppedUnconfirmed
            }
            _ if read.is_none() => {
                coverage.add_limitation(
                    crate::CoverageLimitation::LoadedWithoutState,
                );
                ObservedPhase::Loaded
            }
            _ => {
                confidence = EvidenceConfidence::Unknown;
                ObservedPhase::Unknown
            }
        }
    };

    let attention = AttentionFlags {
        approval: waiting_approval,
        input: waiting_input,
    };
    let wait_kind = if waiting_approval {
        Some(WaitKind::Approval)
    } else if waiting_input {
        Some(WaitKind::UserInput)
    } else if phase == ObservedPhase::Background {
        Some(WaitKind::Background)
    } else if phase == ObservedPhase::Limited {
        Some(WaitKind::Limit)
    } else {
        None
    };
    let pending_request_ref = read.and_then(|read| read.pending_request_ref.clone());

    if phase == ObservedPhase::Background {
        terminal_evidence = None;
    }

    if !config.supported {
        phase = ObservedPhase::Unknown;
        confidence = EvidenceConfidence::Unknown;
        terminal_evidence = None;
        coverage.add_limitation(crate::CoverageLimitation::UnsupportedVersion);
    }

    Some(TurnObservation {
        schema_version: PROVIDER_SCHEMA_VERSION,
        source: SOURCE,
        session_ref: opaque_session,
        turn_ref,
        turn_id_observed,
        root_session_ref: None,
        safe_alias,
        project_alias: read.and_then(|read| read.project_alias.clone()),
        runtime,
        phase,
        source_health: if config.supported {
            base_health
        } else {
            SourceHealth::UnsupportedVersion
        },
        confidence,
        attention,
        wait_kind,
        pending_request_ref,
        background,
        terminal_evidence,
        correlation: Some(correlation),
        source_version: config.version.clone(),
        observed_at_ms: config.observed_at_ms,
        source_updated_at_ms: read.and_then(|read| read.updated_at_ms),
        coverage,
        capabilities: capabilities.clone(),
    })
}

fn build_replay(raw: &str) -> Result<ScriptedAdapter, AdapterError> {
    let root = parse_json(raw)?;
    let mut config = parse_replay_config(&root);
    let loaded_list_value = field(&root, &["loadedListResponse", "loadedList"]);
    if loaded_list_value.is_some_and(response_truncated) {
        config.truncated = true;
    }
    let hooks = array_at(&root, &["hooks", "events"]).cloned().unwrap_or_default();
    let capabilities = SourceCapabilities::read_only(!hooks.is_empty(), !hooks.is_empty())
        .with_possible_action(NativeActionKind::Decision)
        .with_possible_action(NativeActionKind::Answer)
        .with_possible_action(NativeActionKind::Prompt);

    let (probe_status, health) = if !config.visible {
        (Status::NoTrustedSource, SourceHealth::NoTrustedSource)
    } else if !config.supported {
        (
            Status::UnsupportedVersion {
                detected: config.version.clone(),
                supported: Some("app-server read-only schema v1".to_string()),
            },
            SourceHealth::UnsupportedVersion,
        )
    } else if config.truncated {
        (Status::Available, SourceHealth::Degraded)
    } else {
        (Status::Available, SourceHealth::Ok)
    };
    let probe = ProbeResult {
        source: SOURCE,
        status: probe_status,
        health,
        version: config.version.clone(),
        interface: config.interface.clone(),
        runtime: config.runtime,
        probed_at_ms: config.observed_at_ms,
        detail_code: (!config.visible).then_some("no_trusted_app_server".to_string()),
    };

    let loaded = match loaded_list_value {
        Some(value) => parse_loaded_list_response(value)?,
        None => Vec::new(),
    };
    let mut reads = HashMap::new();
    for response in array_at(&root, &["threadReadResponses", "threadReads"])
        .into_iter()
        .flatten()
    {
        let parsed = parse_thread_read_response(response, config.runtime)?;
        reads.insert(parsed.session_ref.clone(), parsed);
    }
    let mut turns_by_session: HashMap<String, Vec<CodexTurnSummary>> = HashMap::new();
    for wrapper in array_at(&root, &["turnsListResponses", "turnsLists"])
        .into_iter()
        .flatten()
    {
        let raw_thread = str_at(wrapper, &["threadId", "sessionId", "thread_id"])
            .or_else(|| field(wrapper, &["response"]).and_then(read_raw_thread_id))
            .ok_or_else(|| AdapterError::InvalidPayload {
                field: "turnsListResponses.threadId".to_string(),
            })?;
        let opaque_session = session_ref(raw_thread);
        let response = field(wrapper, &["response"]).unwrap_or(wrapper);
        let mut parsed = parse_turns_list_response(response, &opaque_session)?;
        turns_by_session
            .entry(opaque_session)
            .or_default()
            .append(&mut parsed);
    }

    let mut base_coverage = SourceCoverage::complete(SOURCE, &config.interface);
    if config.truncated {
        base_coverage.complete = false;
        base_coverage.truncated = true;
        base_coverage.add_limitation(crate::CoverageLimitation::TruncatedList);
    }
    if !config.visible {
        base_coverage.complete = false;
        base_coverage.add_limitation(crate::CoverageLimitation::NoTrustedSource);
    }
    if !hooks.is_empty() {
        base_coverage.add_limitation(crate::CoverageLimitation::HookOnly);
    }
    if !config.supported {
        base_coverage.complete = false;
        base_coverage.add_limitation(crate::CoverageLimitation::UnsupportedVersion);
    }

    let mut observations = Vec::new();
    if config.visible {
        let mut seen = HashSet::new();
        for thread in &loaded {
            seen.insert(thread.session_ref.clone());
            let read = reads.get(&thread.session_ref);
            let turns = turns_by_session
                .get(&thread.session_ref)
                .map(Vec::as_slice)
                .unwrap_or(&[]);
            if let Some(observation) = build_observation(
                Some(thread),
                read,
                turns,
                &config,
                health,
                &base_coverage,
                &capabilities,
                !hooks.is_empty(),
            ) {
                observations.push(observation);
            }
        }
        for (opaque_session, read) in &reads {
            if seen.contains(opaque_session) {
                continue;
            }
            let turns = turns_by_session
                .get(opaque_session)
                .map(Vec::as_slice)
                .unwrap_or(&[]);
            if let Some(observation) = build_observation(
                None,
                Some(read),
                turns,
                &config,
                health,
                &base_coverage,
                &capabilities,
                !hooks.is_empty(),
            ) {
                observations.push(observation);
            }
        }
    }
    observations.sort_by(|left, right| left.session_ref.cmp(&right.session_ref));
    base_coverage.observed_count = observations.len();

    let stream_id = format!("codex:{}", opaque_ref("stream", "codex-stream", &config.interface));
    let snapshot = SourceSnapshot {
        schema_version: PROVIDER_SCHEMA_VERSION,
        source: SOURCE,
        stream_id: stream_id.clone(),
        cursor: Some(format!("codex:snapshot:{}", config.observed_at_ms)),
        observed_at_ms: config.observed_at_ms,
        complete: base_coverage.complete,
        health,
        coverage: base_coverage.clone(),
        observations,
    };

    let mut events = Vec::new();
    for hook in hooks {
        let (event_kind, observation) = parse_hook_observation(
            &hook,
            u64_at(&hook, &["observedAtMs", "observed_at_ms"])
                .unwrap_or(config.observed_at_ms),
            config.supported,
            health,
            &base_coverage,
            config.version.as_deref(),
            &capabilities,
        )?;
        events.push(SourceEvent {
            schema_version: PROVIDER_SCHEMA_VERSION,
            source: SOURCE,
            event_id: event_ref(
                SOURCE,
                &observation.session_ref,
                &observation.turn_ref,
                &format!("{:?}", observation.phase),
                observation.observed_at_ms,
            ),
            kind: event_kind,
            observation,
        });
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
    use crate::ProbeStatus;

    const NORMAL: &str = include_str!("../../fixtures/codex/normal.json");
    const APPROVAL: &str = include_str!("../../fixtures/codex/approval.json");
    const BACKGROUND: &str = include_str!("../../fixtures/codex/background.json");
    const FAILURE: &str = include_str!("../../fixtures/codex/failure.json");
    const UNKNOWN_VERSION: &str = include_str!("../../fixtures/codex/unknown_version.json");
    const NO_TRUSTED_SOURCE: &str = include_str!("../../fixtures/codex/no_trusted_source.json");
    const HOOKS: &str = include_str!("../../fixtures/codex/hooks.json");

    #[test]
    fn normal_replay_distinguishes_loaded_from_running() {
        let adapter = CodexAdapter::from_replay_json(NORMAL).unwrap();
        let snapshot = adapter.snapshot().unwrap();
        assert_eq!(snapshot.observations.len(), 1);
        let running = &snapshot.observations[0];
        assert_eq!(running.phase, ObservedPhase::Running);
        assert_eq!(running.runtime, RuntimeKind::MacOsNative);
        assert!(running.capabilities.read_only);
        assert!(!running.capabilities.write_enabled);
        assert_eq!(running.safe_alias, "api refactor");
    }

    #[test]
    fn loaded_without_state_is_not_inferred_running() {
        let raw = r#"{
          "version": "0.172.0",
          "observedAtMs": 1700000000000,
          "loadedListResponse": {"data": [{"threadId": "only-loaded"}]}
        }"#;
        let adapter = CodexAdapter::from_replay_json(raw).unwrap();
        let snapshot = adapter.snapshot().unwrap();
        assert_eq!(snapshot.observations.len(), 1);
        let observation = &snapshot.observations[0];
        assert_eq!(observation.phase, ObservedPhase::Loaded);
        assert!(!observation.phase.is_terminal());
        assert!(observation
            .coverage
            .limitations
            .contains(&crate::CoverageLimitation::LoadedWithoutState));
    }

    #[test]
    fn completed_thread_without_turn_or_background_evidence_stays_unconfirmed() {
        let raw = r#"{
          "version": "0.172.0",
          "observedAtMs": 1700000000000,
          "loadedListResponse": {"data": [{"threadId": "read-done"}]},
          "threadReadResponses": [{
            "thread": {"id": "read-done", "status": "completed"}
          }]
        }"#;
        let adapter = CodexAdapter::from_replay_json(raw).unwrap();
        let snapshot = adapter.snapshot().unwrap();
        let observation = &snapshot.observations[0];
        assert_eq!(observation.phase, ObservedPhase::StoppedUnconfirmed);
        assert!(!observation.phase.is_terminal());
        assert!(observation
            .coverage
            .limitations
            .contains(&crate::CoverageLimitation::MissingBackgroundStatus));
        assert!(observation
            .coverage
            .limitations
            .contains(&crate::CoverageLimitation::MissingTerminalEvidence));
    }

    #[test]
    fn approval_preserves_separate_attention_flags_and_request_ref() {
        let adapter = CodexAdapter::from_replay_json(APPROVAL).unwrap();
        let observation = &adapter.snapshot().unwrap().observations[0];
        assert_eq!(observation.phase, ObservedPhase::WaitingApproval);
        assert!(observation.attention.approval);
        assert!(!observation.attention.input);
        assert_eq!(observation.wait_kind, Some(WaitKind::Approval));
        assert!(observation.pending_request_ref.is_some());
    }

    #[test]
    fn main_reply_complete_with_background_is_not_completed() {
        let adapter = CodexAdapter::from_replay_json(BACKGROUND).unwrap();
        let observation = &adapter.snapshot().unwrap().observations[0];
        assert_eq!(observation.phase, ObservedPhase::Background);
        assert!(observation.background.is_pending());
        assert!(!observation.phase.is_terminal());
        assert_eq!(observation.terminal_evidence, None);
    }

    #[test]
    fn failure_is_an_explicit_terminal_state() {
        let adapter = CodexAdapter::from_replay_json(FAILURE).unwrap();
        let observation = &adapter.snapshot().unwrap().observations[0];
        assert_eq!(observation.phase, ObservedPhase::Failed);
        assert!(observation.phase.is_terminal());
        assert_eq!(observation.confidence, EvidenceConfidence::Confirmed);
    }

    #[test]
    fn unknown_version_degrades_without_claiming_completion() {
        let adapter = CodexAdapter::from_replay_json(UNKNOWN_VERSION).unwrap();
        assert!(matches!(
            adapter.probe().status,
            ProbeStatus::UnsupportedVersion { .. }
        ));
        let snapshot = adapter.snapshot().unwrap();
        assert_eq!(snapshot.health, SourceHealth::UnsupportedVersion);
        assert!(snapshot
            .observations
            .iter()
            .all(|obs| obs.phase == ObservedPhase::Unknown));
        assert!(snapshot
            .coverage
            .limitations
            .contains(&crate::CoverageLimitation::UnsupportedVersion));
    }

    #[test]
    fn no_trusted_source_reports_gap_and_no_observations() {
        let adapter = CodexAdapter::from_replay_json(NO_TRUSTED_SOURCE).unwrap();
        assert!(matches!(
            adapter.probe().status,
            ProbeStatus::NoTrustedSource
        ));
        let snapshot = adapter.snapshot().unwrap();
        assert!(snapshot.observations.is_empty());
        assert!(snapshot
            .coverage
            .limitations
            .contains(&crate::CoverageLimitation::NoTrustedSource));
    }

    #[test]
    fn hooks_emit_sanitized_terminal_event_once() {
        let adapter = CodexAdapter::from_replay_json(HOOKS).unwrap();
        let snapshot = adapter.snapshot().unwrap();
        let delta = adapter.subscribe(snapshot.cursor.as_deref()).unwrap();
        assert_eq!(delta.events.len(), 2);
        assert!(delta
            .events
            .iter()
            .any(|event| event.observation.phase == ObservedPhase::WaitingApproval));
        assert!(delta.events.iter().any(|event| {
            event.observation.phase == ObservedPhase::Completed
                && event.observation.terminal_evidence == Some(TerminalEvidence::HookStop)
        }));
    }

    #[test]
    fn completion_without_background_evidence_stays_unconfirmed() {
        let raw = r#"{
          "version": "0.172.0",
          "observedAtMs": 1700000000000,
          "loadedListResponse": {"data": [{"threadId": "t-unknown-bg"}]},
          "threadReadResponses": [{"thread": {"id": "t-unknown-bg", "status": "idle"}}],
          "turnsListResponses": [{
            "threadId": "t-unknown-bg",
            "response": {"data": [{"id": "turn-1", "status": "completed", "isActive": true}]}
          }]
        }"#;
        let adapter = CodexAdapter::from_replay_json(raw).unwrap();
        let observation = &adapter.snapshot().unwrap().observations[0];
        assert_eq!(observation.phase, ObservedPhase::StoppedUnconfirmed);
        assert!(observation
            .coverage
            .limitations
            .contains(&crate::CoverageLimitation::MissingBackgroundStatus));
    }

    #[test]
    fn stale_turn_is_not_applied_to_different_active_turn() {
        let raw = r#"{
          "version": "0.172.0",
          "observedAtMs": 1700000000000,
          "loadedListResponse": {"data": [{"threadId": "t-stale"}]},
          "threadReadResponses": [{
            "thread": {"id": "t-stale", "status": "running", "activeTurnId": "turn-new"}
          }],
          "turnsListResponses": [{
            "threadId": "t-stale",
            "response": {"data": [{"id": "turn-old", "status": "completed", "fullyIdle": true}]}
          }]
        }"#;
        let adapter = CodexAdapter::from_replay_json(raw).unwrap();
        let observation = &adapter.snapshot().unwrap().observations[0];
        assert_eq!(observation.phase, ObservedPhase::Running);
        assert!(!observation.phase.is_terminal());
    }

    #[test]
    fn historical_unmarked_turn_cannot_complete_running_thread() {
        let raw = r#"{
          "version": "0.172.0",
          "observedAtMs": 1700000000000,
          "loadedListResponse": {"data": [{"threadId": "t-history"}]},
          "threadReadResponses": [{
            "thread": {"id": "t-history", "status": "running"}
          }],
          "turnsListResponses": [{
            "threadId": "t-history",
            "response": {"data": [{
              "id": "turn-old",
              "status": "completed",
              "fullyIdle": true,
              "isActive": false
            }]}
          }]
        }"#;
        let adapter = CodexAdapter::from_replay_json(raw).unwrap();
        let observation = &adapter.snapshot().unwrap().observations[0];
        assert_eq!(observation.phase, ObservedPhase::Running);
        assert!(!observation.phase.is_terminal());
        assert_eq!(observation.terminal_evidence, None);
    }

    #[test]
    fn read_state_terminal_branches_carry_host_evidence() {
        for (status, expected) in [
            ("failed", ObservedPhase::Failed),
            ("limited", ObservedPhase::Limited),
            ("cancelled", ObservedPhase::Cancelled),
        ] {
            let raw = format!(
                r#"{{
                  "version": "0.172.0",
                  "observedAtMs": 1700000000000,
                  "loadedListResponse": {{"data": [{{"threadId": "t-{status}"}}]}},
                  "threadReadResponses": [{{
                    "thread": {{"id": "t-{status}", "status": "{status}"}}
                  }}]
                }}"#
            );
            let adapter = CodexAdapter::from_replay_json(&raw).unwrap();
            let observation = &adapter.snapshot().unwrap().observations[0];
            assert_eq!(observation.phase, expected);
            assert_eq!(
                observation.terminal_evidence,
                Some(TerminalEvidence::HostReportedStatus)
            );
            assert_eq!(observation.confidence, EvidenceConfidence::Confirmed);
        }
    }

    #[test]
    fn inner_truncated_loaded_list_degrades_health() {
        let raw = r#"{
          "version": "0.172.0",
          "observedAtMs": 1700000000000,
          "loadedListResponse": {
            "truncated": true,
            "data": [{"threadId": "t-inner-truncated"}]
          }
        }"#;
        let adapter = CodexAdapter::from_replay_json(raw).unwrap();
        assert_eq!(adapter.probe().health, SourceHealth::Degraded);
        let snapshot = adapter.snapshot().unwrap();
        assert_eq!(snapshot.health, SourceHealth::Degraded);
        assert!(snapshot.coverage.truncated);
        assert!(!snapshot.complete);
        assert!(snapshot
            .coverage
            .limitations
            .contains(&crate::CoverageLimitation::TruncatedList));
    }

    #[test]
    fn distinct_pending_requests_are_not_collapsed_by_dedupe() {
        let raw = r#"{
          "version": "0.172.0",
          "observedAtMs": 1700000000000,
          "hooks": [
            {
              "hookEventName": "PermissionRequest",
              "sessionId": "t-requests",
              "turnId": "turn-requests",
              "requestId": "req-a"
            },
            {
              "hookEventName": "PermissionRequest",
              "sessionId": "t-requests",
              "turnId": "turn-requests",
              "requestId": "req-b"
            },
            {
              "hookEventName": "PermissionRequest",
              "sessionId": "t-requests",
              "turnId": "turn-requests",
              "requestId": "req-a"
            }
          ]
        }"#;
        let adapter = CodexAdapter::from_replay_json(raw).unwrap();
        let snapshot = adapter.snapshot().unwrap();
        let delta = adapter.subscribe(snapshot.cursor.as_deref()).unwrap();
        assert_eq!(delta.events.len(), 2);
        assert_ne!(
            delta.events[0].observation.pending_request_ref,
            delta.events[1].observation.pending_request_ref
        );
        assert!(delta.events.iter().all(|event| {
            event.observation.phase == ObservedPhase::WaitingApproval
        }));
    }
}
