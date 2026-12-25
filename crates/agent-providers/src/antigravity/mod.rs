use std::collections::BTreeMap;

use serde_json::Value;

use crate::model::{
    AttentionFlags, BackgroundKnowledge, CorrelationEvidence, CoverageLimitation,
    EvidenceConfidence, ObservedPhase, ProbeResult, ProbeStatus, SourceCapabilities,
    SourceCoverage, SourceEvent, SourceEventKind, SourceHealth, SourceSnapshot, SourceKind,
    TerminalEvidence, TurnObservation, WaitKind, PROVIDER_SCHEMA_VERSION,
};
use crate::redact::{
    event_ref, normalize_safe_label, opaque_ref, safe_alias_for, self_correlation,
};
use crate::replay::{chained_delta, dedupe_events, ScriptedAdapter};
use crate::util::{
    array_at, bool_at, field, normalize_interface, normalize_version, parse_json, runtime_at,
    state_token, str_at, u64_at,
};
use crate::{AdapterError, RuntimeKind, SourceAdapter, SourceDelta};

pub const INTERFACE: &str = "antigravity-conversations-readonly";
pub const SOURCE: SourceKind = SourceKind::Antigravity;
pub const ROOT_CONVERSATION_MIN_VERSION: (u32, u32, u32) = (2, 38, 0);

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AgyConversationSummary {
    pub session_ref: String,
    pub root_session_ref: Option<String>,
    pub root_uncertain: bool,
    pub safe_alias: String,
    pub project_alias: Option<String>,
    pub runtime: RuntimeKind,
    pub turn_ref: String,
    pub turn_id_observed: bool,
    pub phase: ObservedPhase,
    pub attention: AttentionFlags,
    pub wait_kind: Option<WaitKind>,
    pub background: BackgroundKnowledge,
    pub terminal_evidence: Option<TerminalEvidence>,
    pub confidence: EvidenceConfidence,
    pub correlation: crate::NativeCorrelation,
    pub updated_at_ms: Option<u64>,
    pub coverage_limited: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AgyConversationsResponse {
    pub truncated: bool,
    pub conversations: Vec<AgyConversationSummary>,
}

#[derive(Debug, Clone)]
pub struct AntigravityAdapter {
    replay: ScriptedAdapter,
}

impl AntigravityAdapter {
    pub fn from_replay_json(raw: &str) -> Result<Self, AdapterError> {
        Ok(Self {
            replay: build_replay(raw)?,
        })
    }

    pub fn inner(&self) -> &ScriptedAdapter {
        &self.replay
    }
}

impl SourceAdapter for AntigravityAdapter {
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

fn parse_semver(raw: &str) -> Option<(u32, u32, u32)> {
    let clean = raw.trim().trim_start_matches(['v', 'V']);
    let core = clean.split(['-', '+']).next()?;
    let mut parts = core.split('.');
    let major = parts.next()?.parse().ok()?;
    let minor = parts.next().unwrap_or("0").parse().ok()?;
    let patch = parts.next().unwrap_or("0").parse().ok()?;
    Some((major, minor, patch))
}

pub fn version_supports_root_conversation(version: Option<&str>) -> bool {
    match version.and_then(parse_semver) {
        Some(version) => version >= ROOT_CONVERSATION_MIN_VERSION,
        None => false,
    }
}

fn conversation_ref(raw: &str) -> String {
    opaque_ref("session", "antigravity-session", raw)
}

fn root_ref(raw: &str) -> String {
    opaque_ref("root-session", "antigravity-root", raw)
}

fn turn_ref(session: &str, raw: &str) -> String {
    opaque_ref("turn", "antigravity-turn", &format!("{session}:{raw}"))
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
            if let Some(active) = bool_at(background, &["active", "pending", "running"]) {
                return if active {
                    BackgroundKnowledge::Pending {
                        count: u64_at(background, &["count", "taskCount"])
                            .map(|count| count.min(u32::MAX as u64) as u32),
                    }
                } else {
                    BackgroundKnowledge::ConfirmedIdle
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

fn phase_from_termination_reason(
    reason: &str,
    background: BackgroundKnowledge,
) -> (ObservedPhase, Option<TerminalEvidence>, EvidenceConfidence) {
    let token = state_token(Some(reason));
    match token.as_str() {
        "error" | "systemerror" | "failed" | "failure" => (
            ObservedPhase::Failed,
            Some(TerminalEvidence::StopHook),
            EvidenceConfidence::Confirmed,
        ),
        "cancelled" | "canceled" | "interrupted" | "cancel" | "usercancelled" => (
            ObservedPhase::Cancelled,
            Some(TerminalEvidence::StopHook),
            EvidenceConfidence::Confirmed,
        ),
        "ratelimit"
        | "ratelimited"
        | "quota"
        | "quotaexceeded"
        | "calllimit"
        | "invocationlimit"
        | "tokenbudget"
        | "usage_limit"
        | "token_limit"
        | "usagelimit" => (
            ObservedPhase::Limited,
            Some(TerminalEvidence::StopHook),
            EvidenceConfidence::Confirmed,
        ),
        "completed" | "complete" | "done" | "normal" | "success" => match background {
            BackgroundKnowledge::Pending { .. } => (
                ObservedPhase::Background,
                None,
                EvidenceConfidence::DirectObservation,
            ),
            BackgroundKnowledge::NoneKnown | BackgroundKnowledge::ConfirmedIdle => (
                ObservedPhase::Completed,
                Some(TerminalEvidence::StopHook),
                EvidenceConfidence::Confirmed,
            ),
            BackgroundKnowledge::Unknown => (
                ObservedPhase::StoppedUnconfirmed,
                Some(TerminalEvidence::StopHook),
                EvidenceConfidence::Inferred,
            ),
        },
        _ => (
            ObservedPhase::StoppedUnconfirmed,
            Some(TerminalEvidence::StopHook),
            EvidenceConfidence::Inferred,
        ),
    }
}

fn phase_from_status(
    status: &str,
    active: bool,
    background: BackgroundKnowledge,
) -> (ObservedPhase, Option<TerminalEvidence>, EvidenceConfidence) {
    match status {
        "" | "active" | "open" | "idle" | "loaded" => {
            if background.is_pending() {
                (
                    ObservedPhase::Background,
                    None,
                    EvidenceConfidence::DirectObservation,
                )
            } else if active || !status.is_empty() {
                (
                    ObservedPhase::Loaded,
                    None,
                    EvidenceConfidence::DirectObservation,
                )
            } else {
                (ObservedPhase::Unknown, None, EvidenceConfidence::Unknown)
            }
        }
        "running" | "inprogress" | "invoking" | "working" | "executing" => (
            ObservedPhase::Running,
            None,
            EvidenceConfidence::DirectObservation,
        ),
        "waitingapproval" => (
            ObservedPhase::WaitingApproval,
            None,
            EvidenceConfidence::DirectObservation,
        ),
        "waitinginput" | "waitinguserinput" => (
            ObservedPhase::WaitingInput,
            None,
            EvidenceConfidence::DirectObservation,
        ),
        "background" => (
            ObservedPhase::Background,
            None,
            EvidenceConfidence::DirectObservation,
        ),
        "failed" | "error" | "systemerror" => (
            ObservedPhase::Failed,
            Some(TerminalEvidence::StopHook),
            EvidenceConfidence::Confirmed,
        ),
        "cancelled" | "canceled" | "interrupted" => (
            ObservedPhase::Cancelled,
            Some(TerminalEvidence::StopHook),
            EvidenceConfidence::Confirmed,
        ),
        "limited" | "ratelimited" | "calllimit" | "tokenbudget" | "quotaexceeded" => (
            ObservedPhase::Limited,
            Some(TerminalEvidence::StopHook),
            EvidenceConfidence::Confirmed,
        ),
        "completed" | "completedpendingidle" | "done" | "normal" | "success" => {
            phase_from_termination_reason("completed", background)
        }
        "stopped" => (
            ObservedPhase::StoppedUnconfirmed,
            None,
            EvidenceConfidence::Inferred,
        ),
        _ => (ObservedPhase::Unknown, None, EvidenceConfidence::Unknown),
    }
}

pub fn parse_conversations_response(
    value: &Value,
    fallback_runtime: RuntimeKind,
    root_id_supported: bool,
) -> Result<AgyConversationsResponse, AdapterError> {
    let root = unwrap_response(value);
    let conversations = array_at(root, &["conversations", "items", "data"])
        .or_else(|| array_at(value, &["conversations", "items", "data"]))
        .or_else(|| root.as_array())
        .ok_or_else(|| AdapterError::InvalidPayload {
            field: "conversations".to_string(),
        })?;
    let truncated = bool_at(root, &["truncated"])
        .or_else(|| bool_at(value, &["truncated"]))
        .unwrap_or(false);

    let mut parsed = Vec::with_capacity(conversations.len());
    for entry in conversations {
        let raw_id = str_at(
            entry,
            &[
                "conversationId",
                "conversation_id",
                "rootConversationId",
                "sessionId",
                "id",
            ],
        )
        .ok_or_else(|| AdapterError::InvalidPayload {
            field: "conversations.conversationId".to_string(),
        })?;
        let raw_root = if root_id_supported {
            str_at(entry, &["rootConversationId", "root_conversation_id"])
                .filter(|raw| !raw.trim().is_empty())
        } else {
            None
        };
        let has_parent = str_at(entry, &["parentConversationId", "parent_conversation_id"])
            .is_some_and(|raw| !raw.trim().is_empty())
            || bool_at(entry, &["subtask", "isSubtask"]).unwrap_or(false);
        let root_uncertain = has_parent && raw_root.is_none();
        let opaque_self = conversation_ref(raw_id);
        let root_session_ref = raw_root.map(root_ref);
        let canonical_root_raw = if root_id_supported && !root_uncertain {
            Some(raw_root.unwrap_or(raw_id))
        } else {
            None
        };
        let session_ref = canonical_root_raw
            .map(root_ref)
            .unwrap_or_else(|| opaque_self.clone());
        let raw_turn = str_at(
            entry,
            &["turnId", "turn_id", "currentTurnId", "invocationId"],
        )
        .filter(|raw| !raw.trim().is_empty());
        let (turn_ref, turn_id_observed) = match raw_turn {
            Some(raw) => (turn_ref(&session_ref, raw), true),
            None => (
                opaque_ref("turn", "antigravity-unidentified-turn", &session_ref),
                false,
            ),
        };
        let background = parse_background(entry);
        let status = state_token(str_at(entry, &["status", "state", "phase"]));
        let active = bool_at(entry, &["active", "isActive"]).unwrap_or(false);
        let mut phase;
        let terminal_evidence;
        let confidence;
        let live_status = matches!(
            status.as_str(),
            "running"
                | "inprogress"
                | "invoking"
                | "working"
                | "executing"
                | "waitingapproval"
                | "waitinginput"
                | "waitinguserinput"
                | "background"
        );
        if let Some(reason) = str_at(
            entry,
            &["terminationReason", "termination_reason", "outcome"],
        ) {
            if live_status {
                (phase, terminal_evidence, confidence) =
                    phase_from_status(&status, active, background);
            } else {
                (phase, terminal_evidence, confidence) =
                    phase_from_termination_reason(reason, background);
            }
        } else {
            (phase, terminal_evidence, confidence) =
                phase_from_status(&status, active, background);
        }

        let mut attention = AttentionFlags::default();
        let mut wait_kind = None;
        if matches!(
            status.as_str(),
            "waitingapproval" | "approval" | "waitingpermission"
        ) {
            attention.approval = true;
            wait_kind = Some(WaitKind::Approval);
            phase = ObservedPhase::WaitingApproval;
        } else if matches!(
            status.as_str(),
            "waitinginput" | "waitinguserinput" | "question"
        ) {
            attention.input = true;
            wait_kind = Some(WaitKind::UserInput);
            phase = ObservedPhase::WaitingInput;
        } else if phase == ObservedPhase::Background {
            wait_kind = Some(WaitKind::Background);
        } else if phase == ObservedPhase::Limited {
            wait_kind = Some(WaitKind::Limit);
        } else if phase == ObservedPhase::Cancelled {
            wait_kind = Some(WaitKind::Interruption);
        }

        let correlation = if let Some(root_raw) = canonical_root_raw {
            self_correlation(
                SOURCE,
                root_raw,
                if raw_root.is_some() {
                    CorrelationEvidence::RootConversationId
                } else {
                    CorrelationEvidence::ExplicitNativeId
                },
            )
        } else {
            self_correlation(
                SOURCE,
                raw_id,
                CorrelationEvidence::ExplicitNativeId,
            )
        };

        parsed.push(AgyConversationSummary {
            session_ref,
            root_session_ref,
            root_uncertain,
            safe_alias: safe_alias_for(
                SOURCE,
                str_at(entry, &["safeAlias", "safe_alias"]),
                &opaque_self,
            ),
            project_alias: normalize_safe_label(str_at(
                entry,
                &["projectAlias", "project_alias"],
            )),
            runtime: runtime_at(entry, fallback_runtime),
            turn_ref,
            turn_id_observed,
            phase,
            attention,
            wait_kind,
            background,
            terminal_evidence,
            confidence,
            correlation,
            updated_at_ms: u64_at(
                entry,
                &["updatedAtMs", "updated_at_ms", "updatedAt"],
            ),
            coverage_limited: root_uncertain,
        });
    }
    Ok(AgyConversationsResponse {
        truncated,
        conversations: parsed,
    })
}

fn merge_phase(group: &[&AgyConversationSummary]) -> ObservedPhase {
    if group
        .iter()
        .any(|item| item.phase == ObservedPhase::WaitingApproval)
    {
        return ObservedPhase::WaitingApproval;
    }
    if group
        .iter()
        .any(|item| item.phase == ObservedPhase::WaitingInput)
    {
        return ObservedPhase::WaitingInput;
    }
    if group.iter().any(|item| item.phase == ObservedPhase::Running) {
        return ObservedPhase::Running;
    }
    if group.iter().any(|item| item.phase == ObservedPhase::Background)
        || group
            .iter()
            .any(|item| item.background.is_pending())
    {
        return ObservedPhase::Background;
    }
    if group.iter().any(|item| item.phase == ObservedPhase::Failed) {
        return ObservedPhase::Failed;
    }
    if group.iter().any(|item| item.phase == ObservedPhase::Limited) {
        return ObservedPhase::Limited;
    }
    if group.iter().any(|item| item.phase == ObservedPhase::Cancelled) {
        return ObservedPhase::Cancelled;
    }
    if group
        .iter()
        .any(|item| item.phase == ObservedPhase::StoppedUnconfirmed)
    {
        return ObservedPhase::StoppedUnconfirmed;
    }
    if group.iter().any(|item| item.phase == ObservedPhase::Unknown) {
        return ObservedPhase::Unknown;
    }
    if group.iter().any(|item| item.phase == ObservedPhase::Loaded) {
        return ObservedPhase::Loaded;
    }
    ObservedPhase::Completed
}

fn merge_group(
    group: &[&AgyConversationSummary],
    config: &ReplayConfig,
    health: SourceHealth,
    base_coverage: &SourceCoverage,
    capabilities: &SourceCapabilities,
    truncated: bool,
    uncertain_root: bool,
) -> TurnObservation {
    let first = group[0];
    let representative = group
        .iter()
        .copied()
        .max_by(|left, right| {
            left.updated_at_ms
                .unwrap_or(0)
                .cmp(&right.updated_at_ms.unwrap_or(0))
                .then_with(|| left.turn_id_observed.cmp(&right.turn_id_observed))
        })
        .unwrap_or(first);
    let phase = merge_phase(group);
    let approval = group.iter().any(|item| item.attention.approval);
    let input = group.iter().any(|item| item.attention.input);
    let all_background_idle = group
        .iter()
        .all(|item| item.background == BackgroundKnowledge::ConfirmedIdle);
    let any_background_pending = group
        .iter()
        .any(|item| item.background.is_pending());
    let background = if any_background_pending || phase == ObservedPhase::Background {
        let count = group
            .iter()
            .filter_map(|item| match item.background {
                BackgroundKnowledge::Pending { count } => count,
                _ => None,
            })
            .reduce(|left, right| left.saturating_add(right));
        BackgroundKnowledge::Pending { count }
    } else if all_background_idle {
        BackgroundKnowledge::ConfirmedIdle
    } else {
        BackgroundKnowledge::Unknown
    };
    let wait_kind = if approval {
        Some(WaitKind::Approval)
    } else if input {
        Some(WaitKind::UserInput)
    } else if phase == ObservedPhase::Background {
        Some(WaitKind::Background)
    } else if phase == ObservedPhase::Limited {
        Some(WaitKind::Limit)
    } else if phase == ObservedPhase::Cancelled {
        Some(WaitKind::Interruption)
    } else {
        None
    };
    let terminal_evidence = if phase.is_terminal() {
        group
            .iter()
            .find(|item| item.phase == phase)
            .and_then(|item| item.terminal_evidence)
    } else {
        None
    };
    let confidence = if !phase.is_terminal() {
        if group
            .iter()
            .any(|item| item.confidence == EvidenceConfidence::DirectObservation)
        {
            EvidenceConfidence::DirectObservation
        } else {
            EvidenceConfidence::Inferred
        }
    } else if group
        .iter()
        .filter(|item| item.phase == phase)
        .all(|item| item.confidence == EvidenceConfidence::Confirmed)
    {
        EvidenceConfidence::Confirmed
    } else {
        EvidenceConfidence::Inferred
    };

    let mut coverage = base_coverage.clone();
    coverage.observed_count = 1;
    if truncated {
        coverage.complete = false;
        coverage.truncated = true;
        coverage.add_limitation(CoverageLimitation::TruncatedList);
    }
    if uncertain_root {
        coverage.complete = false;
        coverage.add_limitation(CoverageLimitation::UnknownRootConversation);
    }
    if matches!(
        phase,
        ObservedPhase::StoppedUnconfirmed | ObservedPhase::Unknown
    ) {
        coverage.add_limitation(CoverageLimitation::MissingTerminalEvidence);
    }

    let turn_id_observed = group.iter().any(|item| item.turn_id_observed);
    let mut canonical_phase = phase;
    let mut canonical_evidence = terminal_evidence;
    let mut canonical_confidence = confidence;
    if !config.supported {
        canonical_phase = ObservedPhase::Unknown;
        canonical_evidence = None;
        canonical_confidence = EvidenceConfidence::Unknown;
        coverage.add_limitation(CoverageLimitation::UnsupportedVersion);
    } else if uncertain_root && canonical_phase == ObservedPhase::Completed {
        canonical_phase = ObservedPhase::StoppedUnconfirmed;
        canonical_evidence = None;
        canonical_confidence = EvidenceConfidence::Inferred;
        coverage.add_limitation(CoverageLimitation::MissingTerminalEvidence);
    }
    let root_merged = group.len() > 1;
    TurnObservation {
        schema_version: PROVIDER_SCHEMA_VERSION,
        source: SOURCE,
        session_ref: first.session_ref.clone(),
        turn_ref: representative.turn_ref.clone(),
        turn_id_observed,
        root_session_ref: root_merged
            .then(|| first.session_ref.clone())
            .or_else(|| first.root_session_ref.clone()),
        safe_alias: first.safe_alias.clone(),
        project_alias: group
            .iter()
            .find_map(|item| item.project_alias.clone()),
        runtime: first.runtime,
        phase: canonical_phase,
        source_health: if config.supported {
            health
        } else {
            SourceHealth::UnsupportedVersion
        },
        confidence: canonical_confidence,
        attention: AttentionFlags {
            approval,
            input,
        },
        wait_kind,
        pending_request_ref: None,
        background,
        terminal_evidence: canonical_evidence,
        correlation: Some(first.correlation.clone()),
        source_version: config.version.clone(),
        observed_at_ms: config.observed_at_ms,
        source_updated_at_ms: group.iter().filter_map(|item| item.updated_at_ms).max(),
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
        &[
            "conversationId",
            "conversation_id",
            "rootConversationId",
            "root_conversation_id",
            "sessionId",
        ],
    )
    .ok_or_else(|| AdapterError::InvalidPayload {
        field: "agyHook.conversationId".to_string(),
    })?;
    let raw_root = str_at(value, &["rootConversationId", "root_conversation_id"])
        .filter(|raw| !raw.trim().is_empty());
    let root_session_ref = raw_root.map(root_ref);
    let session_ref = root_session_ref
        .clone()
        .unwrap_or_else(|| conversation_ref(raw_session));
    let raw_turn = str_at(
        value,
        &["turnId", "turn_id", "invocationId", "currentTurnId"],
    )
    .filter(|raw| !raw.trim().is_empty());
    let (turn_ref, turn_id_observed) = match raw_turn {
        Some(raw) => (turn_ref(&session_ref, raw), true),
        None => (
            opaque_ref("turn", "antigravity-hook-turn", &session_ref),
            false,
        ),
    };
    let background = parse_background(value);
    let event = hook_event_name(value);
    let mut attention = AttentionFlags::default();
    let mut wait_kind = None;
    let mut coverage = SourceCoverage::complete(SOURCE, INTERFACE);
    let (phase, terminal_evidence, confidence) = match event.as_str() {
        "preinvocation" | "invocationstarted" | "invocation" => (
            ObservedPhase::Running,
            None,
            EvidenceConfidence::DirectObservation,
        ),
        "stop" | "invocationcompleted" => {
            let reason = str_at(
                value,
                &["terminationReason", "termination_reason", "reason", "outcome"],
            );
            match reason {
                Some(reason) => phase_from_termination_reason(reason, background),
                None => (
                    ObservedPhase::StoppedUnconfirmed,
                    Some(TerminalEvidence::StopHook),
                    EvidenceConfidence::Inferred,
                ),
            }
        }
        "stopfailure" => {
            let reason = state_token(str_at(
                value,
                &[
                    "terminationReason",
                    "termination_reason",
                    "failureType",
                    "failure_type",
                    "reason",
                    "outcome",
                ],
            ));
            let failure_phase = match reason.as_str() {
                "ratelimit"
                | "ratelimited"
                | "quota"
                | "quotaexceeded"
                | "calllimit"
                | "invocationlimit"
                | "tokenbudget"
                | "usagelimit"
                | "tokenlimit" => ObservedPhase::Limited,
                "cancelled" | "canceled" | "interrupted" | "cancel" | "usercancelled" => {
                    ObservedPhase::Cancelled
                }
                _ => ObservedPhase::Failed,
            };
            (
                failure_phase,
                Some(TerminalEvidence::HookFailure),
                EvidenceConfidence::Confirmed,
            )
        }
        "interrupt" | "interrupted" => (
            ObservedPhase::Cancelled,
            Some(TerminalEvidence::HookInterrupt),
            EvidenceConfidence::Confirmed,
        ),
        _ => (
            ObservedPhase::Unknown,
            None,
            EvidenceConfidence::Unknown,
        ),
    };
    if phase == ObservedPhase::Background {
        wait_kind = Some(WaitKind::Background);
    } else if phase == ObservedPhase::Limited {
        wait_kind = Some(WaitKind::Limit);
    } else if phase == ObservedPhase::Cancelled {
        wait_kind = Some(WaitKind::Interruption);
    } else if matches!(
        state_token(str_at(value, &["status", "state"])).as_str(),
        "waitingapproval" | "approval"
    ) {
        attention.approval = true;
        wait_kind = Some(WaitKind::Approval);
    } else if matches!(
        state_token(str_at(value, &["status", "state"])).as_str(),
        "waitinginput" | "waitinguserinput"
    ) {
        attention.input = true;
        wait_kind = Some(WaitKind::UserInput);
    }
    if !matches!(
        phase,
        ObservedPhase::Completed
            | ObservedPhase::Failed
            | ObservedPhase::Cancelled
            | ObservedPhase::Limited
            | ObservedPhase::Background
            | ObservedPhase::Running
    ) {
        coverage.add_limitation(CoverageLimitation::MissingTerminalEvidence);
    }
    if phase == ObservedPhase::Background {
        coverage.add_limitation(CoverageLimitation::MissingTerminalEvidence);
    }
    let capabilities = SourceCapabilities::read_only(true, true);
    let correlation = if let Some(root) = raw_root {
        self_correlation(
            SOURCE,
            root,
            CorrelationEvidence::RootConversationId,
        )
    } else {
        self_correlation(
            SOURCE,
            raw_session,
            CorrelationEvidence::ExplicitNativeId,
        )
    };
    let opaque_self = conversation_ref(raw_session);
    let observation = TurnObservation {
        schema_version: PROVIDER_SCHEMA_VERSION,
        source: SOURCE,
        session_ref,
        turn_ref: turn_ref.clone(),
        turn_id_observed,
        root_session_ref: raw_root.map(root_ref),
        safe_alias: safe_alias_for(
            SOURCE,
            str_at(value, &["safeAlias", "safe_alias"]),
            &opaque_self,
        ),
        project_alias: normalize_safe_label(str_at(
            value,
            &["projectAlias", "project_alias"],
        )),
        runtime: runtime_at(value, RuntimeKind::MacOsNative),
        phase,
        source_health: SourceHealth::Ok,
        confidence,
        attention,
        wait_kind,
        pending_request_ref: None,
        background,
        terminal_evidence,
        correlation: Some(correlation),
        source_version: normalize_version(str_at(value, &["version"])),
        observed_at_ms,
        source_updated_at_ms: u64_at(value, &["updatedAtMs", "updated_at_ms"]),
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
    root_id_supported: bool,
}

fn build_replay(raw: &str) -> Result<ScriptedAdapter, AdapterError> {
    let root = parse_json(raw)?;
    let version = normalize_version(str_at(&root, &["version", "sourceVersion"]));
    let supported = bool_at(&root, &["supported", "versionSupported"]).unwrap_or(true);
    let root_id_supported = bool_at(&root, &["rootIdSupported"])
        .unwrap_or_else(|| version_supports_root_conversation(version.as_deref()));
    let root_id_supported = supported && root_id_supported;
    let runtime = runtime_at(&root, RuntimeKind::MacOsNative);
    let conversations_value = field(
        &root,
        &["conversationsResponse", "listResponse", "conversations"],
    )
    .ok_or_else(|| AdapterError::InvalidPayload {
        field: "conversationsResponse".to_string(),
    })?;
    let response =
        parse_conversations_response(conversations_value, runtime, root_id_supported)?;
    let truncated =
        bool_at(&root, &["truncated", "listTruncated"]).unwrap_or(false) || response.truncated;
    let config = ReplayConfig {
        version,
        supported,
        interface: normalize_interface(str_at(&root, &["interface"]), INTERFACE),
        runtime,
        observed_at_ms: u64_at(&root, &["observedAtMs", "observed_at_ms"]).unwrap_or(0),
        visible: bool_at(&root, &["visible", "conversationsVisible"]).unwrap_or(true),
        truncated,
        root_id_supported,
    };
    let hooks_present = root.get("hooks").is_some();
    let capabilities = SourceCapabilities::read_only(hooks_present, hooks_present);
    let (status, health) = if !config.visible {
        (ProbeStatus::NoTrustedSource, SourceHealth::NoTrustedSource)
    } else if !config.supported {
        (
            ProbeStatus::UnsupportedVersion {
                detected: config.version.clone(),
                supported: Some("antigravity-conversations schema v1".to_string()),
            },
            SourceHealth::UnsupportedVersion,
        )
    } else if config.truncated || !config.root_id_supported {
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
        detail_code: if !config.visible {
            Some("no_visible_antigravity_host".to_string())
        } else if !config.root_id_supported {
            Some("legacy_without_root_conversation".to_string())
        } else {
            None
        },
    };

    let truncated = config.truncated || response.truncated;
    let mut base_coverage = SourceCoverage::complete(SOURCE, &config.interface);
    if truncated {
        base_coverage.complete = false;
        base_coverage.truncated = true;
        base_coverage.add_limitation(CoverageLimitation::TruncatedList);
    }
    if !config.root_id_supported {
        base_coverage.complete = false;
        base_coverage.add_limitation(CoverageLimitation::LegacyVersionUnknown);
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
        let mut groups: BTreeMap<(String, bool), Vec<&AgyConversationSummary>> = BTreeMap::new();
        for conversation in &response.conversations {
            let key = if conversation.root_uncertain {
                (
                    format!("uncertain:{}", conversation.session_ref),
                    true,
                )
            } else {
                (conversation.session_ref.clone(), false)
            };
            groups.entry(key).or_default().push(conversation);
        }
        if response
            .conversations
            .iter()
            .any(|item| item.root_uncertain)
        {
            // Only report the root-mapping gap when the payload actually hints
            // at subtasks without a trusted root ID.
            base_coverage.add_limitation(CoverageLimitation::UnknownRootConversation);
        }
        for ((_group_session, uncertain), group) in groups {
            observations.push(merge_group(
                &group,
                &config,
                health,
                &base_coverage,
                &capabilities,
                truncated,
                uncertain,
            ));
        }
    }
    observations.sort_by(|left, right| {
        left.session_ref
            .cmp(&right.session_ref)
            .then_with(|| left.turn_ref.cmp(&right.turn_ref))
    });
    base_coverage.observed_count = observations.len();

    let stream_id = format!(
        "antigravity:{}",
        opaque_ref("stream", "antigravity-stream", &config.interface)
    );
    let snapshot = SourceSnapshot {
        schema_version: PROVIDER_SCHEMA_VERSION,
        source: SOURCE,
        stream_id: stream_id.clone(),
        cursor: Some(format!("antigravity:snapshot:{}", config.observed_at_ms)),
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
            u64_at(hook, &["observedAtMs", "observed_at_ms"])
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

    const ACTIVE: &str = include_str!("../../fixtures/antigravity/active_loaded.json");
    const ROOT_BACKGROUND: &str = include_str!("../../fixtures/antigravity/root_background.json");
    const STOP_COMPLETED: &str = include_str!("../../fixtures/antigravity/stop_completed.json");
    const TERMINAL: &str = include_str!("../../fixtures/antigravity/terminal_states.json");
    const UNKNOWN_VERSION: &str = include_str!("../../fixtures/antigravity/unknown_version.json");

    #[test]
    fn active_flag_alone_is_loaded_not_running() {
        let adapter = AntigravityAdapter::from_replay_json(ACTIVE).unwrap();
        let observation = &adapter.snapshot().unwrap().observations[0];
        assert_eq!(observation.phase, ObservedPhase::Loaded);
        assert!(!observation.phase.is_terminal());
    }

    #[test]
    fn root_conversation_merges_children_and_background_wins() {
        let adapter = AntigravityAdapter::from_replay_json(ROOT_BACKGROUND).unwrap();
        let snapshot = adapter.snapshot().unwrap();
        assert_eq!(snapshot.observations.len(), 1);
        let observation = &snapshot.observations[0];
        assert_eq!(observation.phase, ObservedPhase::Background);
        assert!(observation.background.is_pending());
        assert!(observation.root_session_ref.is_some());
        assert_eq!(
            observation.correlation.as_ref().unwrap().evidence,
            CorrelationEvidence::RootConversationId
        );
    }

    #[test]
    fn stop_only_completes_when_fully_idle_is_confirmed() {
        let adapter = AntigravityAdapter::from_replay_json(STOP_COMPLETED).unwrap();
        let snapshot = adapter.snapshot().unwrap();
        let delta = adapter.subscribe(snapshot.cursor.as_deref()).unwrap();
        assert!(delta.events.iter().any(|event| {
            event.observation.phase == ObservedPhase::Completed
                && event.observation.terminal_evidence == Some(TerminalEvidence::StopHook)
        }));
    }

    #[test]
    fn failure_cancel_and_limit_are_distinct_and_unknown_reason_is_unconfirmed() {
        let adapter = AntigravityAdapter::from_replay_json(TERMINAL).unwrap();
        let snapshot = adapter.snapshot().unwrap();
        let delta = adapter.subscribe(snapshot.cursor.as_deref()).unwrap();
        let phases: Vec<_> = delta
            .events
            .iter()
            .map(|event| event.observation.phase)
            .collect();
        assert!(phases.contains(&ObservedPhase::Failed));
        assert!(phases.contains(&ObservedPhase::Cancelled));
        assert!(phases.contains(&ObservedPhase::Limited));
        assert!(phases.contains(&ObservedPhase::StoppedUnconfirmed));
    }

    #[test]
    fn unknown_version_degrades_to_unknown() {
        let adapter = AntigravityAdapter::from_replay_json(UNKNOWN_VERSION).unwrap();
        let snapshot = adapter.snapshot().unwrap();
        assert_eq!(snapshot.health, SourceHealth::UnsupportedVersion);
        assert!(snapshot
            .observations
            .iter()
            .all(|obs| obs.phase == ObservedPhase::Unknown));
    }

    #[test]
    fn old_version_without_root_id_does_not_merge_children() {
        let raw = r#"{
          "version": "2.37.9",
          "observedAtMs": 1700000000000,
          "conversationsResponse": {
            "conversations": [
              {"conversationId": "root", "active": true, "safeAlias": "root task"},
              {"conversationId": "child", "parentConversationId": "root", "active": true, "safeAlias": "child task"}
            ]
          }
        }"#;
        let adapter = AntigravityAdapter::from_replay_json(raw).unwrap();
        let snapshot = adapter.snapshot().unwrap();
        assert_eq!(snapshot.observations.len(), 2);
        assert_eq!(snapshot.health, SourceHealth::Degraded);
        assert!(snapshot
            .coverage
            .limitations
            .contains(&CoverageLimitation::LegacyVersionUnknown));
        assert!(snapshot
            .coverage
            .limitations
            .contains(&CoverageLimitation::UnknownRootConversation));
        assert!(snapshot
            .observations
            .iter()
            .all(|obs| !obs.phase.is_terminal()));
    }

    #[test]
    fn repeated_preinvocation_hooks_collapse_to_one_event() {
        let raw = r#"{
          "version": "2.38.0",
          "observedAtMs": 1700000000000,
          "conversationsResponse": {"conversations": []},
          "hooks": [
            {"hook": "PreInvocation", "rootConversationId": "root-1", "turnId": "turn-1", "invocationId": "i-1"},
            {"hook": "PreInvocation", "rootConversationId": "root-1", "turnId": "turn-1", "invocationId": "i-2"}
          ]
        }"#;
        let adapter = AntigravityAdapter::from_replay_json(raw).unwrap();
        let snapshot = adapter.snapshot().unwrap();
        let delta = adapter.subscribe(snapshot.cursor.as_deref()).unwrap();
        assert_eq!(delta.events.len(), 1);
        assert_eq!(delta.events[0].observation.phase, ObservedPhase::Running);
    }

    #[test]
    fn repeated_stop_hooks_confirm_terminal_once() {
        let raw = r#"{
          "version": "2.38.0",
          "observedAtMs": 1700000310000,
          "conversationsResponse": {"conversations": []},
          "hooks": [
            {
              "hook": "Stop",
              "rootConversationId": "root-stop-1",
              "turnId": "turn-stop-1",
              "invocationId": "i-stop-1",
              "terminationReason": "completed",
              "fullyIdle": true
            },
            {
              "hook": "Stop",
              "rootConversationId": "root-stop-1",
              "turnId": "turn-stop-1",
              "invocationId": "i-stop-2",
              "terminationReason": "completed",
              "fullyIdle": true
            }
          ]
        }"#;
        let adapter = AntigravityAdapter::from_replay_json(raw).unwrap();
        let snapshot = adapter.snapshot().unwrap();
        let delta = adapter.subscribe(snapshot.cursor.as_deref()).unwrap();
        assert_eq!(delta.events.len(), 1);
        assert_eq!(delta.events[0].observation.phase, ObservedPhase::Completed);
        assert_eq!(
            delta.events[0].observation.terminal_evidence,
            Some(TerminalEvidence::StopHook)
        );
    }

    #[test]
    fn invisible_entries_and_hosts_are_recorded_without_guessing() {
        let inactive = AntigravityAdapter::from_replay_json(
            r#"{
              "version": "2.38.0",
              "observedAtMs": 1700000311000,
              "conversationsResponse": {"conversations": [{
                "conversationId": "agy-inactive-1",
                "active": false,
                "visible": false,
                "safeAlias": "inactive task"
              }]}
            }"#,
        )
        .unwrap();
        let snapshot = inactive.snapshot().unwrap();
        assert_eq!(snapshot.observations.len(), 1);
        assert_eq!(snapshot.observations[0].phase, ObservedPhase::Unknown);
        assert!(snapshot.observations[0]
            .coverage
            .limitations
            .contains(&CoverageLimitation::MissingTerminalEvidence));

        let hidden = AntigravityAdapter::from_replay_json(
            r#"{
              "version": "2.38.0",
              "visible": false,
              "observedAtMs": 1700000312000,
              "conversationsResponse": {"conversations": []}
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
    }

    #[test]
    fn stale_termination_reason_does_not_override_live_status() {
        let adapter = AntigravityAdapter::from_replay_json(
            r#"{
              "version": "2.38.0",
              "observedAtMs": 1700000313000,
              "conversationsResponse": {"conversations": [{
                "conversationId": "agy-live-1",
                "turnId": "turn-live-1",
                "status": "running",
                "active": true,
                "terminationReason": "completed",
                "fullyIdle": true
              }]}
            }"#,
        )
        .unwrap();
        let observation = &adapter.snapshot().unwrap().observations[0];
        assert_eq!(observation.phase, ObservedPhase::Running);
        assert!(!observation.phase.is_terminal());
        assert_eq!(observation.terminal_evidence, None);
    }

    #[test]
    fn root_and_child_entries_merge_across_turns() {
        let adapter = AntigravityAdapter::from_replay_json(
            r#"{
              "version": "2.38.0",
              "observedAtMs": 1700000314000,
              "conversationsResponse": {"conversations": [
                {
                  "conversationId": "agy-root-merge",
                  "turnId": "turn-root-a",
                  "status": "completed",
                  "updatedAtMs": 1700000314001,
                  "background": {"known": true, "active": false}
                },
                {
                  "conversationId": "agy-child-merge",
                  "rootConversationId": "agy-root-merge",
                  "parentConversationId": "agy-root-merge",
                  "turnId": "turn-child-b",
                  "status": "completed",
                  "updatedAtMs": 1700000314002,
                  "background": {"known": true, "active": false}
                }
              ]}
            }"#,
        )
        .unwrap();
        let snapshot = adapter.snapshot().unwrap();
        assert_eq!(snapshot.observations.len(), 1);
        let observation = &snapshot.observations[0];
        assert_eq!(observation.phase, ObservedPhase::Completed);
        assert!(observation.root_session_ref.is_some());
    }

    #[test]
    fn missing_version_disables_root_merge_and_records_gap() {
        assert!(!version_supports_root_conversation(None));
        let adapter = AntigravityAdapter::from_replay_json(
            r#"{
              "observedAtMs": 1700000315000,
              "conversationsResponse": {"conversations": [
                {
                  "conversationId": "agy-unversioned-a",
                  "rootConversationId": "agy-unversioned-root",
                  "parentConversationId": "agy-unversioned-root",
                  "turnId": "turn-unversioned",
                  "status": "completed",
                  "background": {"known": true, "active": false}
                },
                {
                  "conversationId": "agy-unversioned-b",
                  "rootConversationId": "agy-unversioned-root",
                  "parentConversationId": "agy-unversioned-root",
                  "turnId": "turn-unversioned",
                  "status": "completed",
                  "background": {"known": true, "active": false}
                }
              ]}
            }"#,
        )
        .unwrap();
        let snapshot = adapter.snapshot().unwrap();
        assert_eq!(snapshot.observations.len(), 2);
        assert_eq!(snapshot.health, SourceHealth::Degraded);
        assert!(snapshot
            .coverage
            .limitations
            .contains(&CoverageLimitation::LegacyVersionUnknown));
        assert!(snapshot
            .coverage
            .limitations
            .contains(&CoverageLimitation::UnknownRootConversation));
        assert!(snapshot
            .observations
            .iter()
            .all(|obs| !obs.phase.is_terminal()));
    }

    #[test]
    fn stop_failure_preserves_limit_and_cancel_phases() {
        let adapter = AntigravityAdapter::from_replay_json(
            r#"{
              "version": "2.38.0",
              "observedAtMs": 1700000316000,
              "conversationsResponse": {"conversations": []},
              "hooks": [
                {
                  "hook": "StopFailure",
                  "conversationId": "agy-stop-failure-limit",
                  "turnId": "turn-stop-failure-limit",
                  "terminationReason": "rate_limit"
                },
                {
                  "hook": "StopFailure",
                  "conversationId": "agy-stop-failure-cancel",
                  "turnId": "turn-stop-failure-cancel",
                  "terminationReason": "cancelled"
                },
                {
                  "hook": "StopFailure",
                  "conversationId": "agy-stop-failure-error",
                  "turnId": "turn-stop-failure-error",
                  "terminationReason": "error"
                }
              ]
            }"#,
        )
        .unwrap();
        let snapshot = adapter.snapshot().unwrap();
        let delta = adapter.subscribe(snapshot.cursor.as_deref()).unwrap();
        assert_eq!(delta.events.len(), 3);
        assert!(delta
            .events
            .iter()
            .any(|event| event.observation.phase == ObservedPhase::Limited));
        assert!(delta
            .events
            .iter()
            .any(|event| event.observation.phase == ObservedPhase::Cancelled));
        assert!(delta
            .events
            .iter()
            .any(|event| event.observation.phase == ObservedPhase::Failed));
        assert!(delta.events.iter().all(|event| {
            event.observation.terminal_evidence == Some(TerminalEvidence::HookFailure)
        }));
    }

    #[test]
    fn inner_truncated_conversations_degrade_health() {
        let adapter = AntigravityAdapter::from_replay_json(
            r#"{
              "version": "2.38.0",
              "observedAtMs": 1700000317000,
              "conversationsResponse": {
                "truncated": true,
                "conversations": [{
                  "conversationId": "agy-inner-truncated-1",
                  "active": true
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
    }
}
