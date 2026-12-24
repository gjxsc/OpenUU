use serde_json::Value;

use crate::model::{
    AttentionFlags, BackgroundKnowledge, CorrelationEvidence, CoverageLimitation,
    EvidenceConfidence, NativeActionKind, ObservedPhase, ProbeResult, ProbeStatus,
    SourceCapabilities, SourceCoverage, SourceEvent, SourceEventKind, SourceHealth,
    SourceSnapshot, SourceKind, TerminalEvidence, TurnObservation, WaitKind, PROVIDER_SCHEMA_VERSION,
};
use crate::redact::{
    event_ref, normalize_safe_label, opaque_ref, safe_alias_for, self_correlation,
};
use crate::replay::{chained_delta, dedupe_events, ScriptedAdapter};
use crate::util::{
    array_at, bool_at, field, normalize_interface, normalize_version, object_at, parse_json,
    response_truncated, runtime_at, state_token, str_at, u64_at,
};
use crate::{AdapterError, RuntimeKind, SourceAdapter, SourceDelta};

pub const INTERFACE: &str = "claude-agents-json-readonly";
pub const SOURCE: SourceKind = SourceKind::Claude;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ClaudeSessionSummary {
    pub session_ref: String,
    pub correlation: crate::NativeCorrelation,
    pub safe_alias: String,
    pub project_alias: Option<String>,
    pub runtime: RuntimeKind,
    pub state_token: String,
    pub status_token: String,
    pub waiting_for: String,
    pub failure_kind: String,
    pub stop_reason: String,
    pub turn_ref: String,
    pub turn_id_observed: bool,
    pub turn_status_token: String,
    pub main_reply_complete: bool,
    pub background: BackgroundKnowledge,
    pub pending_request_ref: Option<String>,
    pub updated_at_ms: Option<u64>,
}

#[derive(Debug, Clone)]
pub struct ClaudeAdapter {
    replay: ScriptedAdapter,
}

impl ClaudeAdapter {
    pub fn from_replay_json(raw: &str) -> Result<Self, AdapterError> {
        Ok(Self {
            replay: build_replay(raw)?,
        })
    }

    pub fn inner(&self) -> &ScriptedAdapter {
        &self.replay
    }
}

impl SourceAdapter for ClaudeAdapter {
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
    opaque_ref("session", "claude-session", raw)
}

fn turn_ref(session: &str, raw: &str) -> String {
    opaque_ref("turn", "claude-turn", &format!("{session}:{raw}"))
}

fn request_ref(session: &str, raw: &str) -> String {
    opaque_ref("request", "claude-request", &format!("{session}:{raw}"))
}

fn unwrap_response(value: &Value) -> &Value {
    field(value, &["response", "result"]).unwrap_or(value)
}

fn parse_background(value: &Value) -> BackgroundKnowledge {
    if bool_at(value, &["backgroundKnown", "background_known"]) == Some(false) {
        return BackgroundKnowledge::Unknown;
    }
    if let Some(background) = field(value, &["background"]) {
        if let Some(active) = background.as_bool() {
            return if active {
                BackgroundKnowledge::Pending { count: None }
            } else {
                BackgroundKnowledge::ConfirmedIdle
            };
        }
        if background.is_object() {
            if bool_at(background, &["known"]) == Some(false) {
                return BackgroundKnowledge::Unknown;
            }
            if let Some(active) = bool_at(background, &["active", "running", "pending"]) {
                return if active {
                    BackgroundKnowledge::Pending {
                        count: u64_at(background, &["count", "taskCount"])
                            .map(|count| count.min(u32::MAX as u64) as u32),
                    }
                } else {
                    BackgroundKnowledge::ConfirmedIdle
                };
            }
            if let Some(tasks) = array_at(background, &["tasks", "items"]) {
                return if tasks.is_empty() {
                    BackgroundKnowledge::ConfirmedIdle
                } else {
                    BackgroundKnowledge::Pending {
                        count: Some(tasks.len().min(u32::MAX as usize) as u32),
                    }
                };
            }
        }
    }
    if let Some(active) = bool_at(
        value,
        &[
            "backgroundActive",
            "backgroundPending",
            "background_active",
            "background_pending",
        ],
    ) {
        return if active {
            BackgroundKnowledge::Pending { count: None }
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
    BackgroundKnowledge::Unknown
}

pub fn parse_agents_response(
    value: &Value,
    fallback_runtime: RuntimeKind,
) -> Result<Vec<ClaudeSessionSummary>, AdapterError> {
    let root = unwrap_response(value);
    let agents = array_at(root, &["agents", "data", "items"])
        .or_else(|| array_at(value, &["agents", "data", "items"]))
        .or_else(|| root.as_array())
        .ok_or_else(|| AdapterError::InvalidPayload {
            field: "agents".to_string(),
        })?;
    let mut sessions = Vec::with_capacity(agents.len());
    for entry in agents {
        let Some(raw_id) = str_at(
            entry,
            &["sessionId", "session_id", "processSessionId", "id"],
        ) else {
            return Err(AdapterError::InvalidPayload {
                field: "agents.sessionId".to_string(),
            });
        };
        let opaque_session = session_ref(raw_id);
        let active_raw = str_at(
            entry,
            &["activeTurnId", "active_turn_id", "currentTurnId", "current_turn_id"],
        )
        .filter(|raw| !raw.trim().is_empty());
        let latest_turn = object_at(entry, &["latestTurn", "latest_turn"]);
        let current_turn = object_at(entry, &["currentTurn", "current_turn"]);
        let latest_turn_id = latest_turn.and_then(|turn| {
            let object = Value::Object(turn.clone());
            str_at(&object, &["turnId", "turn_id", "id"]).map(str::to_string)
        });
        let current_turn_id = current_turn.and_then(|turn| {
            let object = Value::Object(turn.clone());
            str_at(&object, &["turnId", "turn_id", "id"]).map(str::to_string)
        });
        let selected_raw = active_raw
            .map(str::to_string)
            .or(current_turn_id.clone())
            .or_else(|| {
                str_at(entry, &["turnId", "turn_id", "latestTurnId"])
                    .map(str::to_string)
            })
            .or(latest_turn_id.clone());
        let (turn_ref, turn_id_observed) = match selected_raw.as_deref() {
            Some(raw) => (turn_ref(&opaque_session, raw), true),
            None => (
                opaque_ref("turn", "claude-unidentified-turn", &opaque_session),
                false,
            ),
        };
        let turn_status_token = if let Some(current) = current_turn {
            let object = Value::Object(current.clone());
            state_token(str_at(&object, &["status", "state"]))
        } else if let Some(active) = active_raw {
            let matches_active = latest_turn_id.as_deref() == Some(active);
            if matches_active {
                latest_turn
                    .map(|turn| {
                        let object = Value::Object(turn.clone());
                        state_token(str_at(&object, &["status", "state"]))
                    })
                    .unwrap_or_default()
            } else {
                String::new()
            }
        } else if let Some(latest) = latest_turn {
            let object = Value::Object(latest.clone());
            state_token(str_at(&object, &["status", "state"]))
        } else {
            state_token(str_at(entry, &["turnStatus", "turn_status"]))
                .chars()
                .collect()
        };

        sessions.push(ClaudeSessionSummary {
            session_ref: opaque_session.clone(),
            correlation: self_correlation(
                SOURCE,
                raw_id,
                CorrelationEvidence::ExplicitNativeId,
            ),
            safe_alias: safe_alias_for(
                SOURCE,
                str_at(entry, &["safeAlias", "safe_alias"]),
                &opaque_session,
            ),
            project_alias: normalize_safe_label(str_at(
                entry,
                &["projectAlias", "project_alias"],
            )),
            runtime: runtime_at(entry, fallback_runtime),
            state_token: state_token(str_at(entry, &["state"])),
            status_token: state_token(str_at(entry, &["status"])),
            waiting_for: state_token(str_at(
                entry,
                &["waitingFor", "waiting_for", "waitReason"],
            )),
            failure_kind: state_token(str_at(
                entry,
                &["failureType", "failure_type", "failureKind", "failureReason"],
            )),
            stop_reason: state_token(str_at(
                entry,
                &["stopReason", "stop_reason", "interruptReason"],
            )),
            turn_ref,
            turn_id_observed,
            turn_status_token,
            main_reply_complete: bool_at(entry, &["mainReplyComplete", "main_reply_complete"])
                .unwrap_or(false),
            background: parse_background(entry),
            pending_request_ref: str_at(
                entry,
                &[
                    "pendingRequestId",
                    "pending_request_id",
                    "approvalRequestId",
                    "requestId",
                ],
            )
            .map(|raw| request_ref(&opaque_session, raw)),
            updated_at_ms: u64_at(
                entry,
                &["updatedAtMs", "updated_at_ms", "updatedAt"],
            ),
        });
    }
    Ok(sessions)
}

fn is_limit_failure(token: &str) -> bool {
    matches!(
        token,
        "ratelimit"
            | "ratelimited"
            | "rate_limit"
            | "quota"
            | "quotaexceeded"
            | "usage_limit"
            | "usage_limit_exceeded"
            | "token_limit"
            | "limitreached"
    )
}

fn is_cancel_reason(token: &str) -> bool {
    matches!(
        token,
        "interrupt"
            | "interrupted"
            | "cancel"
            | "cancelled"
            | "canceled"
            | "userinterrupt"
            | "usercancelled"
            | "stoppedbyuser"
    )
}

fn build_observation(
    session: &ClaudeSessionSummary,
    config: &ReplayConfig,
    health: SourceHealth,
    base_coverage: &SourceCoverage,
    capabilities: &SourceCapabilities,
    truncated: bool,
) -> TurnObservation {
    let mut coverage = base_coverage.clone();
    coverage.observed_count = 1;
    if truncated {
        coverage.complete = false;
        coverage.truncated = true;
        coverage.add_limitation(CoverageLimitation::TruncatedList);
    }

    let mut attention = AttentionFlags::default();
    let mut wait_kind = None;
    let mut phase;
    let mut terminal_evidence = None;
    let mut confidence = EvidenceConfidence::DirectObservation;
    let primary_state = if session.state_token.is_empty() {
        session.status_token.as_str()
    } else {
        session.state_token.as_str()
    };
    let background = session.background;

    if matches!(
        session.waiting_for.as_str(),
        "approval" | "permission" | "permissionrequest" | "toolapproval"
    ) {
        phase = ObservedPhase::WaitingApproval;
        attention.approval = true;
        wait_kind = Some(WaitKind::Approval);
    } else if matches!(
        session.waiting_for.as_str(),
        "input" | "userinput" | "question" | "answer"
    ) {
        phase = ObservedPhase::WaitingInput;
        attention.input = true;
        wait_kind = Some(WaitKind::UserInput);
    } else if primary_state == "blocked" || primary_state == "waiting" {
        phase = ObservedPhase::Blocked;
        wait_kind = Some(WaitKind::Blocked);
    } else if session.main_reply_complete && background.is_pending() {
        phase = ObservedPhase::Background;
        wait_kind = Some(WaitKind::Background);
    } else {
        match primary_state {
            "working" | "running" | "inprogress" | "active" => {
                phase = ObservedPhase::Running;
                if session.main_reply_complete {
                    phase = ObservedPhase::Background;
                    wait_kind = Some(WaitKind::Background);
                }
            }
            "background" => {
                phase = ObservedPhase::Background;
                wait_kind = Some(WaitKind::Background);
            }
            "idle" | "loaded" | "ready" | "" => {
                if background.is_pending() {
                    phase = ObservedPhase::Background;
                    wait_kind = Some(WaitKind::Background);
                } else {
                    phase = ObservedPhase::Loaded;
                }
            }
            "done" | "completed" => {
                let turn = session.turn_status_token.as_str();
                let explicit_terminal = match turn {
                    "failed" | "error" | "failure" => Some(if is_limit_failure(&session.failure_kind)
                    {
                        ObservedPhase::Limited
                    } else {
                        ObservedPhase::Failed
                    }),
                    "limited" | "ratelimited" | "quotaexceeded" | "limitreached" => {
                        Some(ObservedPhase::Limited)
                    }
                    "cancelled" | "canceled" | "interrupted" => Some(ObservedPhase::Cancelled),
                    _ => None,
                };
                if let Some(terminal_phase) = explicit_terminal {
                    phase = terminal_phase;
                    terminal_evidence = Some(TerminalEvidence::HostReportedStatus);
                    confidence = EvidenceConfidence::Confirmed;
                } else {
                    match background {
                        BackgroundKnowledge::Pending { .. } => {
                            phase = ObservedPhase::Background;
                            wait_kind = Some(WaitKind::Background);
                        }
                        BackgroundKnowledge::Unknown => {
                            phase = ObservedPhase::StoppedUnconfirmed;
                            confidence = EvidenceConfidence::Inferred;
                            coverage.add_limitation(CoverageLimitation::MissingBackgroundStatus);
                            coverage.add_limitation(CoverageLimitation::MissingTerminalEvidence);
                        }
                        BackgroundKnowledge::NoneKnown
                        | BackgroundKnowledge::ConfirmedIdle => {
                            if is_limit_failure(&session.failure_kind) {
                                phase = ObservedPhase::Limited;
                                terminal_evidence = Some(TerminalEvidence::HostReportedStatus);
                                confidence = EvidenceConfidence::Confirmed;
                            } else if matches!(turn, "" | "completed" | "done" | "success" | "complete")
                            {
                                phase = ObservedPhase::Completed;
                                terminal_evidence = Some(TerminalEvidence::HostReportedStatus);
                                confidence = EvidenceConfidence::Confirmed;
                            } else {
                                phase = ObservedPhase::StoppedUnconfirmed;
                                confidence = EvidenceConfidence::Inferred;
                                coverage.add_limitation(
                                    CoverageLimitation::MissingTerminalEvidence,
                                );
                            }
                        }
                    }
                }
            }
            "failed" | "error" | "failure" => {
                phase = if is_limit_failure(&session.failure_kind) {
                    ObservedPhase::Limited
                } else {
                    ObservedPhase::Failed
                };
                terminal_evidence = Some(TerminalEvidence::HostReportedStatus);
                confidence = EvidenceConfidence::Confirmed;
            }
            "limited" | "ratelimited" | "quotaexceeded" => {
                phase = ObservedPhase::Limited;
                terminal_evidence = Some(TerminalEvidence::HostReportedStatus);
                confidence = EvidenceConfidence::Confirmed;
            }
            "stopped" => {
                if is_cancel_reason(&session.stop_reason) {
                    phase = ObservedPhase::Cancelled;
                    terminal_evidence = Some(TerminalEvidence::HostReportedStatus);
                    confidence = EvidenceConfidence::Confirmed;
                } else {
                    phase = ObservedPhase::StoppedUnconfirmed;
                    confidence = EvidenceConfidence::Inferred;
                    coverage.add_limitation(CoverageLimitation::MissingTerminalEvidence);
                }
            }
            "cancelled" | "canceled" | "interrupted" => {
                phase = ObservedPhase::Cancelled;
                terminal_evidence = Some(TerminalEvidence::HostReportedStatus);
                confidence = EvidenceConfidence::Confirmed;
            }
            _ => {
                phase = ObservedPhase::Unknown;
                confidence = EvidenceConfidence::Unknown;
                coverage.add_limitation(CoverageLimitation::MissingTerminalEvidence);
            }
        }
    }

    if phase == ObservedPhase::Background {
        wait_kind = Some(WaitKind::Background);
    } else if phase == ObservedPhase::Limited {
        wait_kind = Some(WaitKind::Limit);
    } else if phase == ObservedPhase::Cancelled {
        wait_kind = Some(WaitKind::Interruption);
    }

    if !config.supported {
        phase = ObservedPhase::Unknown;
        confidence = EvidenceConfidence::Unknown;
        terminal_evidence = None;
        coverage.add_limitation(CoverageLimitation::UnsupportedVersion);
    }

    TurnObservation {
        schema_version: PROVIDER_SCHEMA_VERSION,
        source: SOURCE,
        session_ref: session.session_ref.clone(),
        turn_ref: session.turn_ref.clone(),
        turn_id_observed: session.turn_id_observed,
        root_session_ref: None,
        safe_alias: session.safe_alias.clone(),
        project_alias: session.project_alias.clone(),
        runtime: session.runtime,
        phase,
        source_health: if config.supported {
            health
        } else {
            SourceHealth::UnsupportedVersion
        },
        confidence,
        attention,
        wait_kind,
        pending_request_ref: session.pending_request_ref.clone(),
        background,
        terminal_evidence,
        correlation: Some(session.correlation.clone()),
        source_version: config.version.clone(),
        observed_at_ms: config.observed_at_ms,
        source_updated_at_ms: session.updated_at_ms,
        coverage,
        capabilities: capabilities.clone(),
    }
}

fn hook_event_name(value: &Value) -> String {
    state_token(str_at(
        value,
        &["hook_event_name", "hookEventName", "hook", "event", "method"],
    ))
}

pub fn parse_hook_event(value: &Value, observed_at_ms: u64) -> Result<SourceEvent, AdapterError> {
    let raw_session = str_at(
        value,
        &["session_id", "sessionId", "thread_id", "threadId"],
    )
    .ok_or_else(|| AdapterError::InvalidPayload {
        field: "claudeHook.sessionId".to_string(),
    })?;
    let opaque_session = session_ref(raw_session);
    let raw_turn = str_at(value, &["turn_id", "turnId", "activeTurnId"])
        .filter(|raw| !raw.trim().is_empty());
    let (turn_ref, turn_id_observed) = match raw_turn {
        Some(raw) => (turn_ref(&opaque_session, raw), true),
        None => (
            opaque_ref("turn", "claude-hook-turn", &opaque_session),
            false,
        ),
    };
    let background = parse_background(value);
    let request = str_at(
        value,
        &[
            "request_id",
            "requestId",
            "permissionRequestId",
            "tool_use_id",
            "toolUseId",
        ],
    )
    .map(|raw| request_ref(&opaque_session, raw));
    let event = hook_event_name(value);
    let mut attention = AttentionFlags::default();
    let phase;
    let mut wait_kind = None;
    let mut terminal_evidence = None;
    let mut confidence = EvidenceConfidence::DirectObservation;
    let mut coverage = SourceCoverage::complete(SOURCE, INTERFACE);

    match event.as_str() {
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
        "userpromptsubmit" | "userprompt" | "usermessage" => {
            phase = ObservedPhase::Running;
        }
        "stop" => match background {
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
                coverage.add_limitation(CoverageLimitation::MissingBackgroundStatus);
            }
        },
        "stopfailure" => {
            let failure = state_token(str_at(
                value,
                &["failure_type", "failureType", "reason", "error_type"],
            ));
            if is_limit_failure(&failure) {
                phase = ObservedPhase::Limited;
            } else if is_cancel_reason(&failure) {
                phase = ObservedPhase::Cancelled;
            } else {
                phase = ObservedPhase::Failed;
            }
            terminal_evidence = Some(TerminalEvidence::HookFailure);
            confidence = EvidenceConfidence::Confirmed;
        }
        "interrupt" | "interrupted" => {
            phase = ObservedPhase::Cancelled;
            terminal_evidence = Some(TerminalEvidence::HookInterrupt);
            confidence = EvidenceConfidence::Confirmed;
        }
        _ => {
            phase = ObservedPhase::Unknown;
            confidence = EvidenceConfidence::Unknown;
            coverage.add_limitation(CoverageLimitation::MissingTerminalEvidence);
        }
    }

    let capabilities = SourceCapabilities::read_only(true, true)
        .with_possible_action(NativeActionKind::Decision)
        .with_possible_action(NativeActionKind::Answer);
    let observation = TurnObservation {
        schema_version: PROVIDER_SCHEMA_VERSION,
        source: SOURCE,
        session_ref: opaque_session.clone(),
        turn_ref: turn_ref.clone(),
        turn_id_observed,
        root_session_ref: None,
        safe_alias: safe_alias_for(
            SOURCE,
            str_at(value, &["safe_alias", "safeAlias"]),
            &opaque_session,
        ),
        project_alias: normalize_safe_label(str_at(
            value,
            &["project_alias", "projectAlias"],
        )),
        runtime: runtime_at(value, RuntimeKind::MacOsNative),
        phase,
        source_health: SourceHealth::Ok,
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
        source_version: normalize_version(str_at(value, &["version"])),
        observed_at_ms,
        source_updated_at_ms: u64_at(value, &["updated_at_ms", "timestamp_ms"]),
        coverage,
        capabilities,
    };
    Ok(SourceEvent {
        schema_version: PROVIDER_SCHEMA_VERSION,
        source: SOURCE,
        event_id: event_ref(
            SOURCE,
            &observation.session_ref,
            &turn_ref,
            &format!("{:?}", observation.phase),
            observed_at_ms,
        ),
        kind: if observation.phase.is_terminal() {
            SourceEventKind::TerminalObserved
        } else {
            SourceEventKind::HookObserved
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

fn build_replay(raw: &str) -> Result<ScriptedAdapter, AdapterError> {
    let root = parse_json(raw)?;
    let agents_response = field(&root, &["agentsResponse", "listResponse", "agents"])
        .ok_or_else(|| AdapterError::InvalidPayload {
            field: "agentsResponse".to_string(),
        })?;
    let truncated = bool_at(&root, &["truncated", "listTruncated"]).unwrap_or(false)
        || response_truncated(agents_response);
    let config = ReplayConfig {
        version: normalize_version(str_at(&root, &["version", "sourceVersion"])),
        supported: bool_at(&root, &["supported", "versionSupported"]).unwrap_or(true),
        interface: normalize_interface(str_at(&root, &["interface"]), INTERFACE),
        runtime: runtime_at(&root, RuntimeKind::MacOsNative),
        observed_at_ms: u64_at(&root, &["observedAtMs", "observed_at_ms"]).unwrap_or(0),
        visible: bool_at(&root, &["visible", "agentsVisible"]).unwrap_or(true),
        truncated,
    };
    let hooks_present = root.get("hooks").is_some();
    let capabilities = SourceCapabilities::read_only(hooks_present, hooks_present)
        .with_possible_action(NativeActionKind::Decision)
        .with_possible_action(NativeActionKind::Answer);
    let (status, health) = if !config.visible {
        (ProbeStatus::NoTrustedSource, SourceHealth::NoTrustedSource)
    } else if !config.supported {
        (
            ProbeStatus::UnsupportedVersion {
                detected: config.version.clone(),
                supported: Some("claude-agents-json schema v1".to_string()),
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
        detail_code: (!config.visible).then_some("no_visible_claude_host".to_string()),
    };

    let sessions = parse_agents_response(agents_response, config.runtime)?;
    let mut base_coverage = SourceCoverage::complete(SOURCE, &config.interface);
    if config.truncated {
        base_coverage.complete = false;
        base_coverage.truncated = true;
        base_coverage.add_limitation(CoverageLimitation::TruncatedList);
    }
    if !config.visible {
        base_coverage.complete = false;
        base_coverage.add_limitation(CoverageLimitation::NoTrustedSource);
    }
    if !config.supported {
        base_coverage.complete = false;
        base_coverage.add_limitation(CoverageLimitation::UnsupportedVersion);
    }
    let mut observations = Vec::new();
    if config.visible {
        for session in &sessions {
            observations.push(build_observation(
                session,
                &config,
                health,
                &base_coverage,
                &capabilities,
                config.truncated,
            ));
        }
    }
    observations.sort_by(|left, right| left.session_ref.cmp(&right.session_ref));
    base_coverage.observed_count = observations.len();

    let stream_id = format!(
        "claude:{}",
        opaque_ref("stream", "claude-stream", &config.interface)
    );
    let snapshot = SourceSnapshot {
        schema_version: PROVIDER_SCHEMA_VERSION,
        source: SOURCE,
        stream_id: stream_id.clone(),
        cursor: Some(format!("claude:snapshot:{}", config.observed_at_ms)),
        observed_at_ms: config.observed_at_ms,
        complete: base_coverage.complete,
        health,
        coverage: base_coverage.clone(),
        observations,
    };

    let mut events = Vec::new();
    for hook in array_at(&root, &["hooks", "events"]).into_iter().flatten() {
        let mut event = parse_hook_event(
            hook,
            u64_at(hook, &["observed_at_ms", "observedAtMs"])
                .unwrap_or(config.observed_at_ms),
        )?;
        event.observation.source_version = config.version.clone();
        event.observation.capabilities = capabilities.clone();
        if !config.supported {
            event.observation.phase = ObservedPhase::Unknown;
            event.observation.confidence = EvidenceConfidence::Unknown;
            event.observation.terminal_evidence = None;
            event.observation.source_health = SourceHealth::UnsupportedVersion;
            event
                .observation
                .coverage
                .add_limitation(CoverageLimitation::UnsupportedVersion);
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

    const NORMAL_BACKGROUND: &str = include_str!("../../fixtures/claude/normal_background.json");
    const APPROVAL: &str = include_str!("../../fixtures/claude/approval.json");
    const FAILURE: &str = include_str!("../../fixtures/claude/failure.json");
    const CANCELLED: &str = include_str!("../../fixtures/claude/cancelled.json");
    const LIMITED: &str = include_str!("../../fixtures/claude/limited.json");
    const UNKNOWN_VERSION: &str = include_str!("../../fixtures/claude/unknown_version.json");
    const HOOKS: &str = include_str!("../../fixtures/claude/hooks.json");

    #[test]
    fn idle_is_loaded_and_background_stays_background() {
        let adapter = ClaudeAdapter::from_replay_json(NORMAL_BACKGROUND).unwrap();
        let snapshot = adapter.snapshot().unwrap();
        assert_eq!(snapshot.observations.len(), 3);
        let phases: Vec<_> = snapshot
            .observations
            .iter()
            .map(|obs| obs.phase)
            .collect();
        assert!(phases.contains(&ObservedPhase::Running));
        assert!(phases.contains(&ObservedPhase::Loaded));
        assert!(phases.contains(&ObservedPhase::Background));
        assert!(!phases.contains(&ObservedPhase::Completed));
    }

    #[test]
    fn approval_is_waiting_approval_not_completion() {
        let adapter = ClaudeAdapter::from_replay_json(APPROVAL).unwrap();
        let observation = &adapter.snapshot().unwrap().observations[0];
        assert_eq!(observation.phase, ObservedPhase::WaitingApproval);
        assert!(observation.attention.approval);
        assert_eq!(observation.wait_kind, Some(WaitKind::Approval));
        assert!(observation.pending_request_ref.is_some());
    }

    #[test]
    fn failed_cancelled_and_limited_are_distinct() {
        let failed = ClaudeAdapter::from_replay_json(FAILURE).unwrap();
        let cancelled = ClaudeAdapter::from_replay_json(CANCELLED).unwrap();
        let limited = ClaudeAdapter::from_replay_json(LIMITED).unwrap();
        assert_eq!(
            failed.snapshot().unwrap().observations[0].phase,
            ObservedPhase::Failed
        );
        assert_eq!(
            cancelled.snapshot().unwrap().observations[0].phase,
            ObservedPhase::Cancelled
        );
        assert_eq!(
            limited.snapshot().unwrap().observations[0].phase,
            ObservedPhase::Limited
        );
    }

    #[test]
    fn unknown_version_degrades_to_unknown() {
        let adapter = ClaudeAdapter::from_replay_json(UNKNOWN_VERSION).unwrap();
        let snapshot = adapter.snapshot().unwrap();
        assert_eq!(snapshot.health, SourceHealth::UnsupportedVersion);
        assert!(snapshot
            .observations
            .iter()
            .all(|obs| obs.phase == ObservedPhase::Unknown));
    }

    #[test]
    fn question_state_and_invisible_host_are_explicit() {
        let waiting = ClaudeAdapter::from_replay_json(
            r#"{
              "version": "2.1.0",
              "observedAtMs": 1700000211000,
              "agentsResponse": {"agents": [{
                "sessionId": "claude-question-1",
                "state": "working",
                "activeTurnId": "turn-question-1",
                "waitingFor": "question",
                "background": {"known": true, "active": false}
              }]}
            }"#,
        )
        .unwrap();
        let observation = &waiting.snapshot().unwrap().observations[0];
        assert_eq!(observation.phase, ObservedPhase::WaitingInput);
        assert!(observation.attention.input);
        assert_eq!(observation.wait_kind, Some(WaitKind::UserInput));

        let hidden = ClaudeAdapter::from_replay_json(
            r#"{
              "version": "2.1.0",
              "visible": false,
              "observedAtMs": 1700000212000,
              "agentsResponse": {"agents": []}
            }"#,
        )
        .unwrap();
        assert!(matches!(hidden.probe().status, ProbeStatus::NoTrustedSource));
        let snapshot = hidden.snapshot().unwrap();
        assert!(snapshot.observations.is_empty());
        assert!(snapshot
            .coverage
            .limitations
            .contains(&CoverageLimitation::NoTrustedSource));
    }

    #[test]
    fn hooks_cover_approval_stop_and_interrupt_without_history_spam() {
        let adapter = ClaudeAdapter::from_replay_json(HOOKS).unwrap();
        let snapshot = adapter.snapshot().unwrap();
        let delta = adapter.subscribe(snapshot.cursor.as_deref()).unwrap();
        assert_eq!(delta.events.len(), 3);
        assert!(delta
            .events
            .iter()
            .any(|event| event.observation.phase == ObservedPhase::WaitingApproval));
        assert!(delta
            .events
            .iter()
            .any(|event| event.observation.phase == ObservedPhase::Completed));
        assert!(delta
            .events
            .iter()
            .any(|event| event.observation.phase == ObservedPhase::Cancelled));
    }

    #[test]
    fn stale_latest_turn_does_not_complete_new_active_turn() {
        let raw = r#"{
          "version": "2.1.0",
          "observedAtMs": 1700000000000,
          "agentsResponse": {
            "agents": [{
              "sessionId": "s-new",
              "state": "working",
              "activeTurnId": "turn-new",
              "latestTurn": {"id": "turn-old", "status": "completed"},
              "background": {"active": false, "known": true}
            }]
          }
        }"#;
        let adapter = ClaudeAdapter::from_replay_json(raw).unwrap();
        let observation = &adapter.snapshot().unwrap().observations[0];
        assert_eq!(observation.phase, ObservedPhase::Running);
        assert!(!observation.phase.is_terminal());
    }

    #[test]
    fn done_without_background_status_stays_unconfirmed() {
        let raw = r#"{
          "version": "2.1.0",
          "observedAtMs": 1700000000000,
          "agentsResponse": {
            "agents": [{
              "sessionId": "s-unknown-bg",
              "state": "done",
              "latestTurn": {"id": "turn-1", "status": "completed"}
            }]
          }
        }"#;
        let adapter = ClaudeAdapter::from_replay_json(raw).unwrap();
        let observation = &adapter.snapshot().unwrap().observations[0];
        assert_eq!(observation.phase, ObservedPhase::StoppedUnconfirmed);
    }

    #[test]
    fn done_turn_limit_and_unknown_turn_status_are_not_completed() {
        let limited = ClaudeAdapter::from_replay_json(
            r#"{
              "version": "2.1.0",
              "observedAtMs": 1700000213000,
              "agentsResponse": {"agents": [{
                "sessionId": "claude-done-limited-1",
                "state": "done",
                "activeTurnId": "turn-done-limited-1",
                "currentTurn": {"id": "turn-done-limited-1", "status": "limited"},
                "background": {"known": true, "active": false}
              }]}
            }"#,
        )
        .unwrap();
        let limited_obs = &limited.snapshot().unwrap().observations[0];
        assert_eq!(limited_obs.phase, ObservedPhase::Limited);
        assert_eq!(
            limited_obs.terminal_evidence,
            Some(TerminalEvidence::HostReportedStatus)
        );

        let unknown_turn = ClaudeAdapter::from_replay_json(
            r#"{
              "version": "2.1.0",
              "observedAtMs": 1700000214000,
              "agentsResponse": {"agents": [{
                "sessionId": "claude-done-queued-1",
                "state": "done",
                "activeTurnId": "turn-done-queued-1",
                "currentTurn": {"id": "turn-done-queued-1", "status": "queued"},
                "background": {"known": true, "active": false}
              }]}
            }"#,
        )
        .unwrap();
        let unknown_obs = &unknown_turn.snapshot().unwrap().observations[0];
        assert_eq!(unknown_obs.phase, ObservedPhase::StoppedUnconfirmed);
        assert!(!unknown_obs.phase.is_terminal());
        assert!(unknown_obs
            .coverage
            .limitations
            .contains(&CoverageLimitation::MissingTerminalEvidence));

        let latest_limited = ClaudeAdapter::from_replay_json(
            r#"{
              "version": "2.1.0",
              "observedAtMs": 1700000214500,
              "agentsResponse": {"agents": [{
                "sessionId": "claude-latest-limited-1",
                "state": "done",
                "latestTurn": {"id": "turn-latest-limited-1", "status": "limited"},
                "background": {"known": true, "active": false}
              }]}
            }"#,
        )
        .unwrap();
        let latest_obs = &latest_limited.snapshot().unwrap().observations[0];
        assert_eq!(latest_obs.phase, ObservedPhase::Limited);
    }

    #[test]
    fn underscored_user_message_hook_is_running() {
        let adapter = ClaudeAdapter::from_replay_json(
            r#"{
              "version": "2.1.0",
              "observedAtMs": 1700000215000,
              "agentsResponse": {"agents": []},
              "hooks": [{
                "hook_event_name": "user_message",
                "session_id": "claude-user-message-1",
                "turn_id": "turn-user-message-1"
              }]
            }"#,
        )
        .unwrap();
        let snapshot = adapter.snapshot().unwrap();
        let delta = adapter.subscribe(snapshot.cursor.as_deref()).unwrap();
        assert_eq!(delta.events.len(), 1);
        assert_eq!(delta.events[0].observation.phase, ObservedPhase::Running);
    }

    #[test]
    fn inner_truncated_agents_response_degrades_health() {
        let adapter = ClaudeAdapter::from_replay_json(
            r#"{
              "version": "2.1.0",
              "observedAtMs": 1700000216000,
              "agentsResponse": {
                "truncated": true,
                "agents": [{
                  "sessionId": "claude-inner-truncated-1",
                  "state": "idle",
                  "background": {"known": true, "active": false}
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
    }
}
