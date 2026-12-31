use std::fmt;

use serde::{Deserialize, Serialize};

pub const PROVIDER_SCHEMA_VERSION: u32 = 1;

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

    pub fn display_name(self) -> &'static str {
        match self {
            Self::Codex => "Codex",
            Self::Orca => "Orca",
            Self::Claude => "Claude Code",
            Self::Antigravity => "Antigravity",
            Self::Zcode => "ZCode",
            Self::MinimaxCode => "MiniMax Code",
            Self::KimiCode => "Kimi Code",
            Self::Cursor => "Cursor",
            Self::DeepseekHarness => "DeepSeek Harness",
            Self::Workbuddy => "WorkBuddy",
            Self::Codebuddy => "CodeBuddy",
            Self::Trae => "TRAE",
            Self::T3Code => "T3 Code",
            Self::Gemini => "Gemini",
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
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RuntimeKind {
    MacOsNative,
    WindowsNative,
    Wsl,
    OrcaChat,
    OrcaTerminal,
    #[default]
    Unknown,
}

impl RuntimeKind {
    pub fn parse(raw: Option<&str>) -> Self {
        let Some(raw) = raw else {
            return Self::Unknown;
        };
        match raw.trim().to_ascii_lowercase().as_str() {
            "macos" | "macos_native" | "macos-native" | "darwin" => Self::MacOsNative,
            "windows" | "windows_native" | "windows-native" | "win32" => Self::WindowsNative,
            "wsl" | "wsl2" | "wsl_2" => Self::Wsl,
            "orca_chat" | "orca-chat" | "chat" => Self::OrcaChat,
            "orca_terminal" | "orca-terminal" | "terminal" => Self::OrcaTerminal,
            _ => Self::Unknown,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SourceHealth {
    #[default]
    Unknown,
    Ok,
    Degraded,
    Unavailable,
    PermissionDenied,
    UnsupportedVersion,
    NoTrustedSource,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum ProbeStatus {
    Available,
    NotInstalled,
    PermissionDenied,
    UnsupportedVersion {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        detected: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        supported: Option<String>,
    },
    NoTrustedSource,
    Unavailable,
}

impl ProbeStatus {
    pub fn is_available(&self) -> bool {
        matches!(self, Self::Available)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProbeResult {
    pub source: SourceKind,
    pub status: ProbeStatus,
    pub health: SourceHealth,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub version: Option<String>,
    pub interface: String,
    pub runtime: RuntimeKind,
    pub probed_at_ms: u64,
    /// Stable, non-sensitive diagnostic code. Raw command or host text is never stored.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail_code: Option<String>,
}

impl ProbeResult {
    pub fn available(
        source: SourceKind,
        version: Option<String>,
        interface: impl Into<String>,
        runtime: RuntimeKind,
        probed_at_ms: u64,
    ) -> Self {
        Self {
            source,
            status: ProbeStatus::Available,
            health: SourceHealth::Ok,
            version,
            interface: interface.into(),
            runtime,
            probed_at_ms,
            detail_code: None,
        }
    }

    pub fn unavailable(
        source: SourceKind,
        status: ProbeStatus,
        health: SourceHealth,
        version: Option<String>,
        interface: impl Into<String>,
        runtime: RuntimeKind,
        probed_at_ms: u64,
        detail_code: Option<&str>,
    ) -> Self {
        Self {
            source,
            status,
            health,
            version,
            interface: interface.into(),
            runtime,
            probed_at_ms,
            detail_code: detail_code.map(str::to_string),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CoverageLimitation {
    PartialList,
    TruncatedList,
    LoadedWithoutState,
    LegacyVersionUnknown,
    UnknownRootConversation,
    MissingBackgroundStatus,
    MissingTerminalEvidence,
    NoLiveSubscription,
    NoTrustedSource,
    PollingOnly,
    UnsupportedVersion,
    HookOnly,
    CrossSourceUnmapped,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SourceCoverage {
    pub source: SourceKind,
    pub interface: String,
    pub complete: bool,
    pub truncated: bool,
    pub observed_count: usize,
    pub limitations: Vec<CoverageLimitation>,
}

impl SourceCoverage {
    pub fn complete(source: SourceKind, interface: impl Into<String>) -> Self {
        Self {
            source,
            interface: interface.into(),
            complete: true,
            truncated: false,
            observed_count: 0,
            limitations: Vec::new(),
        }
    }

    pub fn add_limitation(&mut self, limitation: CoverageLimitation) {
        if !self.limitations.contains(&limitation) {
            self.limitations.push(limitation);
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
    pub fn is_terminal(self) -> bool {
        matches!(
            self,
            Self::Completed | Self::Failed | Self::Cancelled | Self::Limited
        )
    }

    pub fn is_waiting(self) -> bool {
        matches!(
            self,
            Self::WaitingApproval | Self::WaitingInput | Self::Blocked
        )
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

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct AttentionFlags {
    pub approval: bool,
    pub input: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum EvidenceConfidence {
    Confirmed,
    DirectObservation,
    Inferred,
    Unknown,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TerminalEvidence {
    HostReportedStatus,
    TurnCompletedEvent,
    HookStop,
    HookFailure,
    HookInterrupt,
    MainAgentOutcome,
    ShowResponseConfirmed,
    StopHook,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum BackgroundKnowledge {
    #[default]
    Unknown,
    NoneKnown,
    Pending {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        count: Option<u32>,
    },
    ConfirmedIdle,
}

impl BackgroundKnowledge {
    pub fn is_unknown(self) -> bool {
        matches!(self, Self::Unknown)
    }

    pub fn is_pending(self) -> bool {
        matches!(self, Self::Pending { .. })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CorrelationEvidence {
    ExplicitNativeId,
    TrustedHostMapping,
    RootConversationId,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct NativeCorrelation {
    pub provider: SourceKind,
    pub native_session_ref: String,
    pub evidence: CorrelationEvidence,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum NativeActionKind {
    Decision,
    Answer,
    Prompt,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum NativeActionStatus {
    Unsupported,
    RequiresLiveHostBinding,
    DisabledByPolicy,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct NativeActionCapability {
    pub kind: NativeActionKind,
    pub status: NativeActionStatus,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SourceCapabilities {
    pub read_only: bool,
    pub snapshot: bool,
    pub incremental: bool,
    pub hooks: bool,
    pub target_resolution: bool,
    /// M1 adapters never enable native write actions, even when a future host
    /// binding could expose one.
    pub write_enabled: bool,
    pub native_actions: Vec<NativeActionCapability>,
}

impl SourceCapabilities {
    pub fn read_only(incremental: bool, hooks: bool) -> Self {
        Self {
            read_only: true,
            snapshot: true,
            incremental,
            hooks,
            target_resolution: false,
            write_enabled: false,
            native_actions: Vec::new(),
        }
    }

    pub fn with_possible_action(mut self, kind: NativeActionKind) -> Self {
        self.native_actions.push(NativeActionCapability {
            kind,
            status: NativeActionStatus::RequiresLiveHostBinding,
        });
        self.write_enabled = false;
        self
    }
}

impl Default for SourceCapabilities {
    fn default() -> Self {
        Self::read_only(false, false)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TurnObservation {
    pub schema_version: u32,
    pub source: SourceKind,
    pub session_ref: String,
    pub turn_ref: String,
    pub turn_id_observed: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub root_session_ref: Option<String>,
    pub safe_alias: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub project_alias: Option<String>,
    pub runtime: RuntimeKind,
    pub phase: ObservedPhase,
    pub source_health: SourceHealth,
    pub confidence: EvidenceConfidence,
    pub attention: AttentionFlags,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub wait_kind: Option<WaitKind>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pending_request_ref: Option<String>,
    pub background: BackgroundKnowledge,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub terminal_evidence: Option<TerminalEvidence>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub correlation: Option<NativeCorrelation>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source_version: Option<String>,
    pub observed_at_ms: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source_updated_at_ms: Option<u64>,
    pub coverage: SourceCoverage,
    pub capabilities: SourceCapabilities,
}

impl TurnObservation {
    /// Native correlation wins only when a provider supplied an explicit ID or
    /// trusted host mapping. Directory names and timestamps are never consulted.
    pub fn correlation_key(&self) -> String {
        match &self.correlation {
            Some(correlation) => format!(
                "native:{}:{}",
                correlation.provider.as_str(),
                correlation.native_session_ref
            ),
            None => format!("source:{}:{}", self.source.as_str(), self.session_ref),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SourceEventKind {
    SnapshotDiscovered,
    HookObserved,
    StateChanged,
    TerminalObserved,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SourceEvent {
    pub schema_version: u32,
    pub source: SourceKind,
    pub event_id: String,
    pub kind: SourceEventKind,
    pub observation: TurnObservation,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SourceSnapshot {
    pub schema_version: u32,
    pub source: SourceKind,
    pub stream_id: String,
    pub cursor: Option<String>,
    pub observed_at_ms: u64,
    pub complete: bool,
    pub health: SourceHealth,
    pub coverage: SourceCoverage,
    pub observations: Vec<TurnObservation>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SourceDelta {
    pub schema_version: u32,
    pub source: SourceKind,
    pub stream_id: String,
    pub from_cursor: Option<String>,
    pub next_cursor: String,
    pub observed_at_ms: u64,
    pub coverage: SourceCoverage,
    pub events: Vec<SourceEvent>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TargetMatchBasis {
    ExplicitSessionLink,
    TrustedHostMapping,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum TargetResolution {
    Resolved {
        safe_host_alias: String,
        safe_window_ref: String,
        basis: TargetMatchBasis,
    },
    Ambiguous {
        candidate_count: usize,
    },
    NotFound,
    Unsupported,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum AdapterError {
    NotInstalled,
    PermissionDenied,
    UnsupportedVersion {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        detected: Option<String>,
    },
    Unavailable,
    InvalidPayload { field: String },
    Unsupported,
    ResyncRequired,
}

impl fmt::Display for AdapterError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NotInstalled => write!(f, "source is not installed"),
            Self::PermissionDenied => write!(f, "source permission was denied"),
            Self::UnsupportedVersion { .. } => write!(f, "source version is unsupported"),
            Self::Unavailable => write!(f, "source is temporarily unavailable"),
            Self::InvalidPayload { field } => write!(f, "invalid sanitized payload field: {field}"),
            Self::Unsupported => write!(f, "operation is unsupported by this adapter"),
            Self::ResyncRequired => write!(f, "snapshot resync is required"),
        }
    }
}

impl std::error::Error for AdapterError {}

pub trait SourceAdapter: Send + Sync {
    fn kind(&self) -> SourceKind;
    fn probe(&self) -> ProbeResult;
    fn snapshot(&self) -> Result<SourceSnapshot, AdapterError>;
    fn subscribe(&self, after_cursor: Option<&str>) -> Result<SourceDelta, AdapterError>;
    fn capabilities(&self, session_ref: &str) -> SourceCapabilities;
    fn resolve_target(&self, _session_ref: &str) -> Result<TargetResolution, AdapterError> {
        Ok(TargetResolution::Unsupported)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn source_kind_wire_labels_parse_serialize_and_display_for_thirteen_sources() {
        const SOURCES: [(SourceKind, &str, &str); 14] = [
            (SourceKind::Codex, "codex", "Codex"),
            (SourceKind::Orca, "orca", "Orca"),
            (SourceKind::Claude, "claude", "Claude Code"),
            (SourceKind::Antigravity, "antigravity", "Antigravity"),
            (SourceKind::Zcode, "zcode", "ZCode"),
            (SourceKind::MinimaxCode, "minimax_code", "MiniMax Code"),
            (SourceKind::KimiCode, "kimi_code", "Kimi Code"),
            (SourceKind::Cursor, "cursor", "Cursor"),
            (
                SourceKind::DeepseekHarness,
                "deepseek_harness",
                "DeepSeek Harness",
            ),
            (SourceKind::Workbuddy, "workbuddy", "WorkBuddy"),
            (SourceKind::Codebuddy, "codebuddy", "CodeBuddy"),
            (SourceKind::Trae, "trae", "TRAE"),
            (SourceKind::T3Code, "t3_code", "T3 Code"),
            (SourceKind::Gemini, "gemini", "Gemini"),
        ];

        for (kind, wire, display) in SOURCES {
            assert_eq!(kind.as_str(), wire);
            assert_eq!(kind.display_name(), display);
            assert_eq!(SourceKind::parse(wire), Some(kind));
            let json = serde_json::to_string(&kind).unwrap();
            assert_eq!(json, format!("\"{wire}\""));
            assert_eq!(serde_json::from_str::<SourceKind>(&json).unwrap(), kind);
        }

        for (alias, expected) in [
            ("minimax", SourceKind::MinimaxCode),
            ("minimax-code", SourceKind::MinimaxCode),
            ("kimi", SourceKind::KimiCode),
            ("kimi-code", SourceKind::KimiCode),
            ("dsh", SourceKind::DeepseekHarness),
            ("deepseek-harness", SourceKind::DeepseekHarness),
            ("t3", SourceKind::T3Code),
            ("t3code", SourceKind::T3Code),
            ("t3-code", SourceKind::T3Code),
        ] {
            assert_eq!(SourceKind::parse(alias), Some(expected), "alias {alias}");
        }
        assert_eq!(SourceKind::parse("unknown"), None);
    }
}
