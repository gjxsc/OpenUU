use serde::{Deserialize, Serialize};
use thiserror::Error;

pub const MAX_ID_LEN: usize = 128;
pub const MAX_LABEL_LEN: usize = 128;
pub const MAX_VERSION_LEN: usize = 64;
pub const MAX_DEDUPE_KEY_LEN: usize = 256;
pub const MAX_SCOPES: usize = 32;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SourceKind {
    Codex,
    Orca,
    Claude,
    Antigravity,
    Zcode,
    MinimaxCode,
    KimiCode,
    Cursor,
    DeepseekHarness,
    Workbuddy,
    Codebuddy,
    Trae,
    T3Code,
    Gemini,
}

impl SourceKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Codex => "codex",
            Self::Orca => "orca",
            Self::Claude => "claude",
            Self::Antigravity => "antigravity",
            Self::Zcode => "zcode",
            Self::MinimaxCode => "minimax_code",
            Self::KimiCode => "kimi_code",
            Self::Cursor => "cursor",
            Self::DeepseekHarness => "deepseek_harness",
            Self::Workbuddy => "workbuddy",
            Self::Codebuddy => "codebuddy",
            Self::Trae => "trae",
            Self::T3Code => "t3_code",
            Self::Gemini => "gemini",
        }
    }

    pub fn parse(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "codex" => Some(Self::Codex),
            "orca" => Some(Self::Orca),
            "claude" | "claude_code" | "claude-code" => Some(Self::Claude),
            "antigravity" | "agy" => Some(Self::Antigravity),
            "zcode" | "z-code" => Some(Self::Zcode),
            "minimax_code" | "minimax-code" | "minimax" => Some(Self::MinimaxCode),
            "kimi_code" | "kimi-code" | "kimi" => Some(Self::KimiCode),
            "cursor" => Some(Self::Cursor),
            "deepseek_harness" | "deepseek-harness" | "dsh" => Some(Self::DeepseekHarness),
            "workbuddy" | "work-buddy" => Some(Self::Workbuddy),
            "codebuddy" | "code-buddy" => Some(Self::Codebuddy),
            "trae" => Some(Self::Trae),
            "t3_code" | "t3-code" | "t3code" | "t3" => Some(Self::T3Code),
            "gemini" | "gemini-app" | "gemini_app" | "gemini-desktop" | "gemini_desktop" | "gemini-cli" | "gemini_cli" => {
                Some(Self::Gemini)
            }
            _ => None,
        }
    }

    pub fn scope(self) -> &'static str {
        self.as_str()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Phase {
    Loaded,
    Running,
    WaitingApproval,
    WaitingInput,
    Background,
    Completed,
    Failed,
    Cancelled,
    Limited,
    StoppedUnconfirmed,
    Unknown,
}

impl Phase {
    pub fn parse(raw: &str) -> Option<Self> {
        match raw {
            "loaded" => Some(Self::Loaded),
            "running" => Some(Self::Running),
            "waiting_approval" => Some(Self::WaitingApproval),
            "waiting_input" => Some(Self::WaitingInput),
            "background" => Some(Self::Background),
            "completed" => Some(Self::Completed),
            "failed" => Some(Self::Failed),
            "cancelled" => Some(Self::Cancelled),
            "limited" => Some(Self::Limited),
            "stopped_unconfirmed" => Some(Self::StoppedUnconfirmed),
            "unknown" => Some(Self::Unknown),
            _ => None,
        }
    }

    pub fn is_terminal(self) -> bool {
        matches!(self, Self::Completed | Self::Failed | Self::Cancelled | Self::Limited)
    }

    pub fn is_waiting(self) -> bool {
        matches!(self, Self::WaitingApproval | Self::WaitingInput)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WaitReason {
    Unspecified,
    Approval,
    UserInput,
    Network,
    HostLimitation,
    Unknown,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Confidence {
    Confirmed,
    Reported,
    Inferred,
    Unknown,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SourceHealthStatus {
    Ok,
    Degraded,
    Offline,
    Unsupported,
    Unknown,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SourceHealth {
    pub source: SourceKind,
    pub status: SourceHealthStatus,
    pub host_version: String,
    pub coverage: String,
    pub confidence: Confidence,
    pub observed_at_ms: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TaskProjection {
    pub task_id: String,
    pub canonical_session_id: String,
    pub turn_id: String,
    pub source: SourceKind,
    pub host_alias: String,
    pub project_alias: String,
    pub session_alias: String,
    pub phase: Phase,
    pub wait_reason: WaitReason,
    pub confidence: Confidence,
    pub coverage: String,
    pub observed_at_ms: u64,
    pub updated_at_ms: u64,
    pub last_progress_at_ms: u64,
    pub actionable: bool,
    pub stale: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum NotificationKind {
    Waiting,
    Completed,
    Failed,
    Limited,
    NeedsReview,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Notification {
    pub dedupe_key: String,
    pub kind: NotificationKind,
    pub task_id: String,
    pub created_at_ms: u64,
    pub actionable: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Snapshot {
    pub stream_id: String,
    pub watermark: u64,
    pub earliest_replayable: u64,
    pub generated_at_ms: u64,
    pub sources: Vec<SourceHealth>,
    pub records: Vec<TaskProjection>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Delta {
    pub stream_id: String,
    pub range_id: u64,
    pub watermark: u64,
    pub observed_at_ms: u64,
    pub sources: Vec<SourceHealth>,
    pub upserted: Vec<TaskProjection>,
    pub resolved_task_ids: Vec<String>,
    pub notifications: Vec<Notification>,
}

#[derive(Debug, Error, PartialEq, Eq)]
pub enum ValidationError {
    #[error("{field} is empty")]
    Empty { field: &'static str },
    #[error("{field} is too long")]
    TooLong { field: &'static str },
    #[error("{field} contains unsafe characters")]
    Unsafe { field: &'static str },
    #[error("timestamp ordering is invalid")]
    TimestampOrder,
    #[error("phase and wait reason are inconsistent")]
    WaitSemantics,
    #[error("only waiting projections may be actionable")]
    ActionableSemantics,
    #[error("snapshot watermark is zero")]
    ZeroWatermark,
    #[error("snapshot replay range is invalid")]
    ReplayRange,
    #[error("duplicate task id in frame")]
    DuplicateTask,
    #[error("duplicate source in frame")]
    DuplicateSource,
    #[error("too many items")]
    TooMany,
}

fn validate_token(
    field: &'static str,
    value: &str,
    max_len: usize,
) -> Result<(), ValidationError> {
    if value.is_empty() {
        return Err(ValidationError::Empty { field });
    }
    if value.len() > max_len {
        return Err(ValidationError::TooLong { field });
    }
    if !value.bytes().all(|byte| {
        byte.is_ascii_alphanumeric()
            || matches!(byte, b'-' | b'_' | b'.' | b':' | b'@' | b'#' | b'|')
    }) {
        return Err(ValidationError::Unsafe { field });
    }
    Ok(())
}

fn validate_label(
    field: &'static str,
    value: &str,
    max_len: usize,
    allow_empty: bool,
) -> Result<(), ValidationError> {
    if value.is_empty() {
        return if allow_empty {
            Ok(())
        } else {
            Err(ValidationError::Empty { field })
        };
    }
    if value.len() > max_len {
        return Err(ValidationError::TooLong { field });
    }
    if value.chars().any(|ch| {
        ch.is_control()
            || matches!(ch, '/' | '\\' | '<' | '>' | '"' | '\'' | '`')
    }) {
        return Err(ValidationError::Unsafe { field });
    }
    if !value.chars().all(|ch| {
        ch.is_alphanumeric()
            || matches!(
                ch,
                ' ' | '_' | '-' | '.' | ':' | '·' | '(' | ')' | '[' | ']' | '#' | '@'
            )
    }) {
        return Err(ValidationError::Unsafe { field });
    }
    Ok(())
}

impl SourceHealth {
    pub fn validate(&self) -> Result<(), ValidationError> {
        validate_label(
            "host_version",
            &self.host_version,
            MAX_VERSION_LEN,
            true,
        )?;
        validate_label("coverage", &self.coverage, MAX_LABEL_LEN, false)?;
        if self.observed_at_ms == 0 {
            return Err(ValidationError::TimestampOrder);
        }
        Ok(())
    }
}

impl TaskProjection {
    pub fn validate(&self) -> Result<(), ValidationError> {
        validate_token("task_id", &self.task_id, MAX_ID_LEN)?;
        validate_token(
            "canonical_session_id",
            &self.canonical_session_id,
            MAX_ID_LEN,
        )?;
        validate_token("turn_id", &self.turn_id, MAX_ID_LEN)?;
        validate_label("host_alias", &self.host_alias, MAX_LABEL_LEN, false)?;
        validate_label("project_alias", &self.project_alias, MAX_LABEL_LEN, false)?;
        validate_label("session_alias", &self.session_alias, MAX_LABEL_LEN, false)?;
        validate_label("coverage", &self.coverage, MAX_LABEL_LEN, false)?;
        if self.observed_at_ms == 0 || self.updated_at_ms == 0 {
            return Err(ValidationError::TimestampOrder);
        }
        if self.observed_at_ms > self.updated_at_ms
            || self.last_progress_at_ms > self.updated_at_ms
        {
            return Err(ValidationError::TimestampOrder);
        }
        match self.phase {
            Phase::WaitingApproval if self.wait_reason != WaitReason::Approval => {
                return Err(ValidationError::WaitSemantics);
            }
            Phase::WaitingInput if self.wait_reason != WaitReason::UserInput => {
                return Err(ValidationError::WaitSemantics);
            }
            _ => {}
        }
        if self.actionable && !self.phase.is_waiting() {
            return Err(ValidationError::ActionableSemantics);
        }
        Ok(())
    }

    pub fn dedupe_key(&self, origin_device: &str, kind: NotificationKind) -> String {
        format!(
            "{origin_device}|{}|{}|{}|{}",
            self.canonical_session_id,
            self.turn_id,
            notification_kind_name(kind),
            wait_key(self.phase, self.wait_reason)
        )
    }

    pub fn notification_decision(&self, origin_device: &str) -> Option<Notification> {
        let kind = match self.phase {
            Phase::WaitingApproval | Phase::WaitingInput => NotificationKind::Waiting,
            Phase::Completed => NotificationKind::Completed,
            Phase::Failed => NotificationKind::Failed,
            Phase::Limited => NotificationKind::Limited,
            _ => return None,
        };
        Some(Notification {
            dedupe_key: self.dedupe_key(origin_device, kind),
            kind,
            task_id: self.task_id.clone(),
            created_at_ms: self.updated_at_ms,
            actionable: kind == NotificationKind::Waiting,
        })
    }
}

impl Notification {
    pub fn validate(&self) -> Result<(), ValidationError> {
        validate_token("dedupe_key", &self.dedupe_key, MAX_DEDUPE_KEY_LEN)?;
        validate_token("task_id", &self.task_id, MAX_ID_LEN)?;
        if self.created_at_ms == 0 {
            return Err(ValidationError::TimestampOrder);
        }
        Ok(())
    }
}

impl Snapshot {
    pub fn validate(&self) -> Result<(), ValidationError> {
        validate_token("stream_id", &self.stream_id, MAX_ID_LEN)?;
        if self.watermark == 0 {
            return Err(ValidationError::ZeroWatermark);
        }
        if self.earliest_replayable > self.watermark || self.generated_at_ms == 0 {
            return Err(ValidationError::ReplayRange);
        }
        validate_sources(&self.sources)?;
        if self.records.len() > 2048 {
            return Err(ValidationError::TooMany);
        }
        for record in &self.records {
            record.validate()?;
        }
        ensure_unique_records(&self.records)
    }
}

impl Delta {
    pub fn validate(&self) -> Result<(), ValidationError> {
        validate_token("stream_id", &self.stream_id, MAX_ID_LEN)?;
        if self.range_id == 0 || self.watermark == 0 || self.watermark < self.range_id {
            return Err(ValidationError::ReplayRange);
        }
        if self.observed_at_ms == 0 {
            return Err(ValidationError::TimestampOrder);
        }
        validate_sources(&self.sources)?;
        if self.upserted.len() > 2048 {
            return Err(ValidationError::TooMany);
        }
        for record in &self.upserted {
            record.validate()?;
        }
        ensure_unique_records(&self.upserted)?;
        if self.resolved_task_ids.len() > 2048 || self.notifications.len() > 256 {
            return Err(ValidationError::TooMany);
        }
        for task_id in &self.resolved_task_ids {
            validate_token("resolved_task_id", task_id, MAX_ID_LEN)?;
        }
        for notification in &self.notifications {
            notification.validate()?;
        }
        Ok(())
    }
}

fn validate_sources(sources: &[SourceHealth]) -> Result<(), ValidationError> {
    if sources.len() > 16 {
        return Err(ValidationError::TooMany);
    }
    let mut seen = Vec::new();
    for source in sources {
        source.validate()?;
        if seen.contains(&source.source) {
            return Err(ValidationError::DuplicateSource);
        }
        seen.push(source.source);
    }
    Ok(())
}

fn ensure_unique_records(records: &[TaskProjection]) -> Result<(), ValidationError> {
    let mut seen: Vec<&str> = Vec::new();
    for record in records {
        if seen.contains(&record.task_id.as_str()) {
            return Err(ValidationError::DuplicateTask);
        }
        seen.push(record.task_id.as_str());
    }
    Ok(())
}

fn notification_kind_name(kind: NotificationKind) -> &'static str {
    match kind {
        NotificationKind::Waiting => "waiting",
        NotificationKind::Completed => "completed",
        NotificationKind::Failed => "failed",
        NotificationKind::Limited => "limited",
        NotificationKind::NeedsReview => "needs_review",
    }
}

fn wait_key(phase: Phase, reason: WaitReason) -> &'static str {
    match (phase, reason) {
        (Phase::WaitingApproval, _) => "approval",
        (Phase::WaitingInput, _) => "input",
        _ => "none",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn projection(task_id: &str, phase: Phase, wait_reason: WaitReason) -> TaskProjection {
        TaskProjection {
            task_id: task_id.into(),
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
            observed_at_ms: 1_000,
            updated_at_ms: 1_001,
            last_progress_at_ms: 999,
            actionable: phase.is_waiting(),
            stale: false,
        }
    }

    #[test]
    fn projection_rejects_paths_and_bad_wait_semantics() {
        let mut record = projection("task-1", Phase::Running, WaitReason::Unspecified);
        assert!(record.validate().is_ok());
        record.project_alias = "/Users/private/project".into();
        assert_eq!(
            record.validate(),
            Err(ValidationError::Unsafe {
                field: "project_alias"
            })
        );

        let record = projection(
            "task-1",
            Phase::WaitingApproval,
            WaitReason::UserInput,
        );
        assert_eq!(record.validate(), Err(ValidationError::WaitSemantics));

        let mut record = projection("task-1", Phase::Completed, WaitReason::Unspecified);
        record.actionable = true;
        assert_eq!(record.validate(), Err(ValidationError::ActionableSemantics));
    }

    #[test]
    fn snapshot_and_delta_reject_duplicates_stale_timestamps_and_oversize() {
        let record = projection("task-1", Phase::Running, WaitReason::Unspecified);
        let snapshot = Snapshot {
            stream_id: "stream-1".into(),
            watermark: 1,
            earliest_replayable: 1,
            generated_at_ms: 2_000,
            sources: Vec::new(),
            records: vec![record.clone(), record.clone()],
        };
        assert_eq!(snapshot.validate(), Err(ValidationError::DuplicateTask));

        let mut delta = Delta {
            stream_id: "stream-1".into(),
            range_id: 2,
            watermark: 2,
            observed_at_ms: 2_000,
            sources: Vec::new(),
            upserted: vec![record],
            resolved_task_ids: Vec::new(),
            notifications: Vec::new(),
        };
        assert!(delta.validate().is_ok());
        delta.watermark = 1;
        assert_eq!(delta.validate(), Err(ValidationError::ReplayRange));
    }

    #[test]
    fn source_kind_catalog_and_scope_budget_match_thirteen_sources() {
        const SOURCES: [(SourceKind, &str); 14] = [
            (SourceKind::Codex, "codex"),
            (SourceKind::Orca, "orca"),
            (SourceKind::Claude, "claude"),
            (SourceKind::Antigravity, "antigravity"),
            (SourceKind::Zcode, "zcode"),
            (SourceKind::MinimaxCode, "minimax_code"),
            (SourceKind::KimiCode, "kimi_code"),
            (SourceKind::Cursor, "cursor"),
            (SourceKind::DeepseekHarness, "deepseek_harness"),
            (SourceKind::Workbuddy, "workbuddy"),
            (SourceKind::Codebuddy, "codebuddy"),
            (SourceKind::Trae, "trae"),
            (SourceKind::T3Code, "t3_code"),
            (SourceKind::Gemini, "gemini"),
        ];

        assert_eq!(MAX_SCOPES, 32);
        assert!(MAX_SCOPES >= SOURCES.len() + 2);

        for (kind, wire) in SOURCES {
            assert_eq!(kind.as_str(), wire);
            assert_eq!(kind.scope(), wire);
            assert_eq!(SourceKind::parse(wire), Some(kind));
            let json = serde_json::to_value(kind).unwrap();
            assert_eq!(json, serde_json::Value::String(wire.to_string()));
            assert_eq!(serde_json::from_value::<SourceKind>(json).unwrap(), kind);
        }

        for (alias, expected) in [
            ("claude_code", SourceKind::Claude),
            ("claude-code", SourceKind::Claude),
            ("agy", SourceKind::Antigravity),
            ("z-code", SourceKind::Zcode),
            ("minimax", SourceKind::MinimaxCode),
            ("minimax-code", SourceKind::MinimaxCode),
            ("kimi", SourceKind::KimiCode),
            ("kimi-code", SourceKind::KimiCode),
            ("deepseek-harness", SourceKind::DeepseekHarness),
            ("dsh", SourceKind::DeepseekHarness),
            ("work-buddy", SourceKind::Workbuddy),
            ("code-buddy", SourceKind::Codebuddy),
            ("t3", SourceKind::T3Code),
            ("t3code", SourceKind::T3Code),
            ("t3-code", SourceKind::T3Code),
            ("gemini-app", SourceKind::Gemini),
            ("gemini-desktop", SourceKind::Gemini),
        ] {
            assert_eq!(SourceKind::parse(alias), Some(expected), "alias {alias}");
        }
        assert_eq!(
            SourceKind::parse("  MINIMAX  "),
            Some(SourceKind::MinimaxCode)
        );
        assert_eq!(SourceKind::parse("unknown"), None);
    }
}
