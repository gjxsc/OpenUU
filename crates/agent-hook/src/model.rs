use std::fmt;
use std::str::FromStr;

use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};

use crate::error::{HookError, ObservationErrorCode};

pub const OBSERVATION_SCHEMA_VERSION: u32 = 1;
const OPAQUE_DIGEST_HEX_LEN: usize = 32;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum HookSource {
    Codex,
    Claude,
    Orca,
    Antigravity,
}

impl HookSource {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Codex => "codex",
            Self::Claude => "claude",
            Self::Orca => "orca",
            Self::Antigravity => "antigravity",
        }
    }
}

impl fmt::Display for HookSource {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.as_str())
    }
}

impl FromStr for HookSource {
    type Err = HookError;

    fn from_str(raw: &str) -> Result<Self, Self::Err> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "codex" => Ok(Self::Codex),
            "claude" | "claude_code" | "claude-code" => Ok(Self::Claude),
            "orca" => Ok(Self::Orca),
            "antigravity" | "agy" => Ok(Self::Antigravity),
            _ => Err(HookError::InvalidRequest { field: "source" }),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum HookEventName {
    #[serde(alias = "PermissionRequest")]
    PermissionRequest,
    #[serde(alias = "UserInputRequest")]
    UserInputRequest,
    #[serde(alias = "UserPromptSubmit")]
    UserPromptSubmit,
    #[serde(alias = "Stop")]
    Stop,
    #[serde(alias = "StopFailure")]
    StopFailure,
    #[serde(alias = "Interrupt")]
    Interrupt,
    #[serde(alias = "PreInvocation")]
    PreInvocation,
    #[serde(alias = "TurnStarted")]
    TurnStarted,
    #[serde(alias = "TurnCompleted")]
    TurnCompleted,
    #[serde(alias = "TurnFailed")]
    TurnFailed,
}

impl HookEventName {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::PermissionRequest => "permission_request",
            Self::UserInputRequest => "user_input_request",
            Self::UserPromptSubmit => "user_prompt_submit",
            Self::Stop => "stop",
            Self::StopFailure => "stop_failure",
            Self::Interrupt => "interrupt",
            Self::PreInvocation => "pre_invocation",
            Self::TurnStarted => "turn_started",
            Self::TurnCompleted => "turn_completed",
            Self::TurnFailed => "turn_failed",
        }
    }

    pub fn host_name(self) -> &'static str {
        match self {
            Self::PermissionRequest => "PermissionRequest",
            Self::UserInputRequest => "UserInputRequest",
            Self::UserPromptSubmit => "UserPromptSubmit",
            Self::Stop => "Stop",
            Self::StopFailure => "StopFailure",
            Self::Interrupt => "Interrupt",
            Self::PreInvocation => "PreInvocation",
            Self::TurnStarted => "TurnStarted",
            Self::TurnCompleted => "TurnCompleted",
            Self::TurnFailed => "TurnFailed",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ObservedPhase {
    Loaded,
    Running,
    WaitingApproval,
    WaitingInput,
    Blocked,
    Background,
    Completed,
    Failed,
    Cancelled,
    Limited,
    StoppedUnconfirmed,
    Unknown,
}

impl ObservedPhase {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Loaded => "loaded",
            Self::Running => "running",
            Self::WaitingApproval => "waiting_approval",
            Self::WaitingInput => "waiting_input",
            Self::Blocked => "blocked",
            Self::Background => "background",
            Self::Completed => "completed",
            Self::Failed => "failed",
            Self::Cancelled => "cancelled",
            Self::Limited => "limited",
            Self::StoppedUnconfirmed => "stopped_unconfirmed",
            Self::Unknown => "unknown",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WaitKind {
    Approval,
    UserInput,
    Blocked,
    Background,
    Limit,
    Interruption,
}

impl WaitKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Approval => "approval",
            Self::UserInput => "user_input",
            Self::Blocked => "blocked",
            Self::Background => "background",
            Self::Limit => "limit",
            Self::Interruption => "interruption",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum OpaqueRefKind {
    Session,
    Turn,
    Request,
    Event,
}

impl OpaqueRefKind {
    fn prefix(self) -> &'static str {
        match self {
            Self::Session => "session",
            Self::Turn => "turn",
            Self::Request => "request",
            Self::Event => "event",
        }
    }
}

/// Derives a stable, domain-separated opaque reference without retaining input.
pub fn derive_opaque_ref(kind: OpaqueRefKind, namespace: &str, raw: &str) -> String {
    let digest = domain_digest(
        "openuu-agent-hook:opaque:v1",
        &[kind.prefix(), namespace, raw],
    );
    format!("{}:{}", kind.prefix(), &digest[..OPAQUE_DIGEST_HEX_LEN])
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ObservationEvent {
    pub schema_version: u32,
    pub source: HookSource,
    pub event: HookEventName,
    pub session_ref: String,
    pub turn_ref: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub request_ref: Option<String>,
    pub phase: ObservedPhase,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub wait_kind: Option<WaitKind>,
    pub observed_at_ms: u64,
}

impl ObservationEvent {
    /// Parses an untrusted observation and rejects any body, command, path, or
    /// host-decision fields before deserializing the strict allowlist schema.
    pub fn from_json_str(raw: &str) -> Result<Self, HookError> {
        if raw.len() > 64 * 1024 {
            return Err(HookError::InvalidObservation {
                code: ObservationErrorCode::PayloadTooLarge,
            });
        }
        let value: Value =
            serde_json::from_str(raw).map_err(|_| HookError::InvalidObservation {
                code: ObservationErrorCode::InvalidJson,
            })?;
        reject_forbidden_fields(&value)?;
        let event: Self =
            serde_json::from_value(value).map_err(|error| map_deserialize_error(&error))?;
        event.validate()?;
        Ok(event)
    }

    pub fn from_json_bytes(raw: &[u8], max_bytes: usize) -> Result<Self, HookError> {
        if raw.len() > max_bytes {
            return Err(HookError::InvalidObservation {
                code: ObservationErrorCode::PayloadTooLarge,
            });
        }
        let raw = std::str::from_utf8(raw).map_err(|_| HookError::InvalidObservation {
            code: ObservationErrorCode::InvalidJson,
        })?;
        Self::from_json_str(raw)
    }

    pub fn validate(&self) -> Result<(), HookError> {
        if self.schema_version != OBSERVATION_SCHEMA_VERSION {
            return Err(HookError::InvalidObservation {
                code: ObservationErrorCode::InvalidSchema,
            });
        }
        validate_opaque(&self.session_ref, OpaqueRefKind::Session)?;
        validate_opaque(&self.turn_ref, OpaqueRefKind::Turn)?;
        if let Some(request_ref) = &self.request_ref {
            validate_opaque(request_ref, OpaqueRefKind::Request)?;
        }
        if self.observed_at_ms == 0 {
            return Err(HookError::InvalidObservation {
                code: ObservationErrorCode::InvalidTimestamp,
            });
        }
        Ok(())
    }

    pub fn dedup_key(&self) -> String {
        event_dedup_key(self)
    }
}

pub fn event_dedup_key(event: &ObservationEvent) -> String {
    derive_event_id(
        event.source,
        event.event,
        &event.session_ref,
        &event.turn_ref,
        event.phase,
        event.wait_kind,
        event.request_ref.as_deref(),
        event.observed_at_ms,
    )
}

#[allow(clippy::too_many_arguments)]
pub fn derive_event_id(
    source: HookSource,
    event: HookEventName,
    session_ref: &str,
    turn_ref: &str,
    phase: ObservedPhase,
    wait_kind: Option<WaitKind>,
    request_ref: Option<&str>,
    observed_at_ms: u64,
) -> String {
    let timestamp = observed_at_ms.to_string();
    let digest = domain_digest(
        "openuu-agent-hook:event:v1",
        &[
            source.as_str(),
            event.as_str(),
            session_ref,
            turn_ref,
            request_ref.unwrap_or(""),
            phase.as_str(),
            wait_kind.map(WaitKind::as_str).unwrap_or(""),
            &timestamp,
        ],
    );
    format!("event:{}", &digest[..OPAQUE_DIGEST_HEX_LEN])
}

pub(crate) fn reject_forbidden_fields(value: &Value) -> Result<(), HookError> {
    match value {
        Value::Array(items) => {
            for item in items {
                reject_forbidden_fields(item)?;
            }
        }
        Value::Object(fields) => {
            for (key, child) in fields {
                if is_forbidden_key(key) {
                    return Err(HookError::InvalidObservation {
                        code: ObservationErrorCode::ForbiddenField,
                    });
                }
                reject_forbidden_fields(child)?;
            }
        }
        Value::Null | Value::Bool(_) | Value::Number(_) | Value::String(_) => {}
    }
    Ok(())
}

fn validate_opaque(raw: &str, kind: OpaqueRefKind) -> Result<(), HookError> {
    let prefix = kind.prefix();
    let Some(digest) = raw
        .strip_prefix(prefix)
        .and_then(|rest| rest.strip_prefix(':'))
    else {
        return Err(HookError::InvalidObservation {
            code: ObservationErrorCode::InvalidOpaqueRef,
        });
    };
    if digest.len() != OPAQUE_DIGEST_HEX_LEN
        || !digest
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
    {
        return Err(HookError::InvalidObservation {
            code: ObservationErrorCode::InvalidOpaqueRef,
        });
    }
    Ok(())
}

fn domain_digest(domain: &str, parts: &[&str]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(domain.as_bytes());
    hasher.update([0]);
    for part in parts {
        hasher.update((part.len() as u64).to_be_bytes());
        hasher.update(part.as_bytes());
    }
    hex::encode(hasher.finalize())
}

fn compact_key(raw: &str) -> String {
    raw.chars()
        .filter(|character| character.is_ascii_alphanumeric())
        .flat_map(char::to_lowercase)
        .collect()
}

fn is_forbidden_key(raw: &str) -> bool {
    matches!(
        compact_key(raw).as_str(),
        "prompt"
            | "rawprompt"
            | "systemprompt"
            | "userprompt"
            | "prompttext"
            | "reply"
            | "rawreply"
            | "assistantreply"
            | "replytext"
            | "response"
            | "responsebody"
            | "command"
            | "commandline"
            | "commands"
            | "cmd"
            | "arguments"
            | "args"
            | "toolinput"
            | "tooloutput"
            | "toolargs"
            | "toolarguments"
            | "input"
            | "output"
            | "path"
            | "paths"
            | "filepath"
            | "filepaths"
            | "cwd"
            | "workingdirectory"
            | "transcript"
            | "content"
            | "text"
            | "message"
            | "messages"
            | "body"
            | "payload"
            | "decision"
            | "answer"
            | "approved"
            | "approval"
            | "permission"
            | "result"
            | "stdout"
            | "stderr"
            | "credential"
            | "credentials"
            | "token"
            | "secret"
            | "cookie"
            | "clipboard"
    )
}

fn map_deserialize_error(error: &serde_json::Error) -> HookError {
    let message = error.to_string();
    let code = if message.contains("unknown field") {
        ObservationErrorCode::UnknownField
    } else {
        ObservationErrorCode::InvalidFieldValue
    };
    HookError::InvalidObservation { code }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_event() -> ObservationEvent {
        ObservationEvent {
            schema_version: OBSERVATION_SCHEMA_VERSION,
            source: HookSource::Codex,
            event: HookEventName::PermissionRequest,
            session_ref: derive_opaque_ref(OpaqueRefKind::Session, "test", "raw-session"),
            turn_ref: derive_opaque_ref(OpaqueRefKind::Turn, "test", "raw-turn"),
            request_ref: Some(derive_opaque_ref(
                OpaqueRefKind::Request,
                "test",
                "raw-request",
            )),
            phase: ObservedPhase::WaitingApproval,
            wait_kind: Some(WaitKind::Approval),
            observed_at_ms: 1_700_000_000_001,
        }
    }

    #[test]
    fn safe_event_round_trips_and_deduplicates_stably() {
        let event = sample_event();
        event.validate().expect("valid event");
        let encoded = serde_json::to_string(&event).expect("serialize");
        let decoded = ObservationEvent::from_json_str(&encoded).expect("decode");
        assert_eq!(decoded, event);
        assert_eq!(decoded.dedup_key(), event.dedup_key());
        assert!(decoded.dedup_key().starts_with("event:"));
        assert!(!encoded.contains("raw-session"));
        assert!(!encoded.contains("raw-request"));
    }

    #[test]
    fn body_command_path_and_decision_fields_are_rejected_without_echoing_values() {
        for key in [
            "prompt",
            "rawReply",
            "tool_input",
            "command",
            "file_path",
            "decision",
            "answer",
        ] {
            let raw = format!(
                r#"{{"schema_version":1,"source":"codex","event":"stop","session_ref":"session:0123456789abcdef0123456789abcdef","turn_ref":"turn:0123456789abcdef0123456789abcdef","phase":"completed","observed_at_ms":1,"{key}":"SECRET_DO_NOT_ECHO"}}"#
            );
            let error = ObservationEvent::from_json_str(&raw).expect_err("must reject");
            assert!(matches!(
                error,
                HookError::InvalidObservation {
                    code: ObservationErrorCode::ForbiddenField
                }
            ));
            assert!(!error.to_string().contains("SECRET_DO_NOT_ECHO"));
        }
    }

    #[test]
    fn raw_identifiers_and_non_allowlisted_fields_are_rejected() {
        let raw = r#"{"schema_version":1,"source":"codex","event":"stop","session_ref":"raw session id","turn_ref":"turn:0123456789abcdef0123456789abcdef","phase":"completed","observed_at_ms":1}"#;
        assert!(matches!(
            ObservationEvent::from_json_str(raw),
            Err(HookError::InvalidObservation {
                code: ObservationErrorCode::InvalidOpaqueRef
            })
        ));

        let unknown = r#"{"schema_version":1,"source":"codex","event":"stop","session_ref":"session:0123456789abcdef0123456789abcdef","turn_ref":"turn:0123456789abcdef0123456789abcdef","phase":"completed","observed_at_ms":1,"safe_alias":"SECRET"}"#;
        let error = ObservationEvent::from_json_str(unknown).expect_err("unknown field");
        assert!(matches!(
            error,
            HookError::InvalidObservation {
                code: ObservationErrorCode::UnknownField
            }
        ));
        assert!(!error.to_string().contains("SECRET"));
    }

    #[test]
    fn opaque_refs_are_domain_separated() {
        let one = derive_opaque_ref(OpaqueRefKind::Session, "codex", "same");
        let two = derive_opaque_ref(OpaqueRefKind::Session, "claude", "same");
        let three = derive_opaque_ref(OpaqueRefKind::Turn, "codex", "same");
        assert_ne!(one, two);
        assert_ne!(one, three);
        assert_eq!(
            one,
            derive_opaque_ref(OpaqueRefKind::Session, "codex", "same")
        );
        assert!(!one.contains("same"));
    }
}
