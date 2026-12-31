using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace OpenUU.AgentMonitor;

using OpenUU.Shared;

public enum AgentMonitorSource
{
    Codex = 0,
    Orca = 1,
    ClaudeCode = 2,
    Antigravity = 3,
    ZCode = 4,
    MiniMaxCode = 5,
    KimiCode = 6,
    Cursor = 7,
    DeepSeekHarness = 8,
    WorkBuddy = 9,
    CodeBuddy = 10,
    Trae = 11,
    T3Code = 12,
    Gemini = 13
}

public static class AgentMonitorSourceExtensions
{
    public const uint AllSourcesMask = 0x3FFF;

    public static readonly AgentMonitorSource[] AllSources =
    {
        AgentMonitorSource.Codex,
        AgentMonitorSource.Orca,
        AgentMonitorSource.ClaudeCode,
        AgentMonitorSource.Antigravity,
        AgentMonitorSource.ZCode,
        AgentMonitorSource.MiniMaxCode,
        AgentMonitorSource.KimiCode,
        AgentMonitorSource.Cursor,
        AgentMonitorSource.DeepSeekHarness,
        AgentMonitorSource.WorkBuddy,
        AgentMonitorSource.CodeBuddy,
        AgentMonitorSource.Trae,
        AgentMonitorSource.T3Code,
        AgentMonitorSource.Gemini
    };

    public static string WireValue(this AgentMonitorSource source) => source switch
    {
        AgentMonitorSource.Codex => "codex",
        AgentMonitorSource.Orca => "orca",
        AgentMonitorSource.ClaudeCode => "claude",
        AgentMonitorSource.Antigravity => "antigravity",
        AgentMonitorSource.ZCode => "zcode",
        AgentMonitorSource.MiniMaxCode => "minimax_code",
        AgentMonitorSource.KimiCode => "kimi_code",
        AgentMonitorSource.Cursor => "cursor",
        AgentMonitorSource.DeepSeekHarness => "deepseek_harness",
        AgentMonitorSource.WorkBuddy => "workbuddy",
        AgentMonitorSource.CodeBuddy => "codebuddy",
        AgentMonitorSource.Trae => "trae",
        AgentMonitorSource.T3Code => "t3_code",
        AgentMonitorSource.Gemini => "gemini",
        _ => "codex"
    };

    public static AgentMonitorSource? ParseWire(string? raw) => raw?.Trim().ToLowerInvariant() switch
    {
        "codex" => AgentMonitorSource.Codex,
        "orca" => AgentMonitorSource.Orca,
        "claude" => AgentMonitorSource.ClaudeCode,
        "antigravity" => AgentMonitorSource.Antigravity,
        "zcode" => AgentMonitorSource.ZCode,
        "minimax_code" => AgentMonitorSource.MiniMaxCode,
        "kimi_code" => AgentMonitorSource.KimiCode,
        "cursor" => AgentMonitorSource.Cursor,
        "deepseek_harness" => AgentMonitorSource.DeepSeekHarness,
        "workbuddy" => AgentMonitorSource.WorkBuddy,
        "codebuddy" => AgentMonitorSource.CodeBuddy,
        "trae" => AgentMonitorSource.Trae,
        "t3_code" => AgentMonitorSource.T3Code,
        "gemini" => AgentMonitorSource.Gemini,
        _ => null
    };

    public static string DisplayName(this AgentMonitorSource source) => source switch
    {
        AgentMonitorSource.Codex => "Codex",
        AgentMonitorSource.Orca => "Orca",
        AgentMonitorSource.ClaudeCode => "Claude Code",
        AgentMonitorSource.Antigravity => "Antigravity",
        AgentMonitorSource.ZCode => "ZCode",
        AgentMonitorSource.MiniMaxCode => "MiniMax Code",
        AgentMonitorSource.KimiCode => "Kimi Code",
        AgentMonitorSource.Cursor => "Cursor",
        AgentMonitorSource.DeepSeekHarness => "DeepSeek Harness",
        AgentMonitorSource.WorkBuddy => "WorkBuddy",
        AgentMonitorSource.CodeBuddy => "CodeBuddy",
        AgentMonitorSource.Trae => "TRAE",
        AgentMonitorSource.T3Code => "T3 Code",
        AgentMonitorSource.Gemini => "Gemini",
        _ => source.ToString()
    };

    public static bool IsCliOnly(this AgentMonitorSource source) => source switch
    {
        AgentMonitorSource.KimiCode
            or AgentMonitorSource.DeepSeekHarness
            or AgentMonitorSource.CodeBuddy
            or AgentMonitorSource.T3Code => true,
        _ => false
    };

    public static string Monogram(this AgentMonitorSource source) => source switch
    {
        AgentMonitorSource.Codex => "CX",
        AgentMonitorSource.Orca => "OR",
        AgentMonitorSource.ClaudeCode => "CC",
        AgentMonitorSource.Antigravity => "AG",
        AgentMonitorSource.ZCode => "ZC",
        AgentMonitorSource.MiniMaxCode => "MM",
        AgentMonitorSource.KimiCode => "KM",
        AgentMonitorSource.Cursor => "CR",
        AgentMonitorSource.DeepSeekHarness => "DS",
        AgentMonitorSource.WorkBuddy => "WB",
        AgentMonitorSource.CodeBuddy => "CB",
        AgentMonitorSource.Trae => "TR",
        AgentMonitorSource.T3Code => "T3",
        AgentMonitorSource.Gemini => "GM",
        _ => "AI"
    };
}

public enum AgentMonitorSourceHealthStatus
{
    Ok,
    Degraded,
    Offline,
    Unsupported,
    Unknown
}

public enum AgentMonitorConfidence
{
    Confirmed,
    Reported,
    Inferred,
    Unknown
}

public enum AgentMonitorWaitReason
{
    Approval,
    UserInput,
    Network,
    HostLimitation,
    Unknown
}

public enum AgentMonitorTaskGroup
{
    All,
    Pending,
    Abnormal,
    Running,
    Ended
}

public enum AgentMonitorPhase
{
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
    Unknown
}

public enum AgentMonitorTaskResolution
{
    Active,
    Resolved,
    Revoked
}

public enum AgentMonitorPanelSection
{
    Tasks,
    Notes,
    Sources,
    Authorizations,
    Connection
}

public enum AgentMonitorNoteScope
{
    General,
    Project,
    Session
}

public enum AgentMonitorNoteFilter
{
    All,
    Active,
    Completed
}

public enum AgentMonitorTaskHighlight
{
    Pending,
    Running,
    Ended
}

public static class AgentMonitorEnumLabels
{
    public static string DisplayName(this AgentMonitorSourceHealthStatus status) => status switch
    {
        AgentMonitorSourceHealthStatus.Ok => "正常",
        AgentMonitorSourceHealthStatus.Degraded => "受限",
        AgentMonitorSourceHealthStatus.Offline => "离线",
        AgentMonitorSourceHealthStatus.Unsupported => "不支持",
        _ => "未知"
    };

    public static bool IsAvailable(this AgentMonitorSourceHealthStatus status)
        => status is AgentMonitorSourceHealthStatus.Ok or AgentMonitorSourceHealthStatus.Degraded;

    public static string DisplayName(this AgentMonitorConfidence c) => c switch
    {
        AgentMonitorConfidence.Confirmed => "已确认",
        AgentMonitorConfidence.Reported => "来源报告",
        AgentMonitorConfidence.Inferred => "推断",
        _ => "未知"
    };

    public static string DisplayName(this AgentMonitorWaitReason r) => r switch
    {
        AgentMonitorWaitReason.Approval => "等待批准",
        AgentMonitorWaitReason.UserInput => "等待回复",
        AgentMonitorWaitReason.Network => "等待网络",
        AgentMonitorWaitReason.HostLimitation => "宿主受限",
        _ => "等待原因未知"
    };

    public static string DisplayName(this AgentMonitorTaskGroup g) => g switch
    {
        AgentMonitorTaskGroup.All => "全部",
        AgentMonitorTaskGroup.Pending => "待处理",
        AgentMonitorTaskGroup.Abnormal => "异常",
        AgentMonitorTaskGroup.Running => "运行中",
        AgentMonitorTaskGroup.Ended => "已结束",
        _ => "全部"
    };

    public static bool Includes(this AgentMonitorTaskGroup filter, AgentMonitorTaskGroup itemGroup)
        => filter == AgentMonitorTaskGroup.All || filter == itemGroup;

    public static string DisplayName(this AgentMonitorPhase p) => p switch
    {
        AgentMonitorPhase.Loaded => "已载入",
        AgentMonitorPhase.Running => "运行中",
        AgentMonitorPhase.WaitingApproval => "等待批准",
        AgentMonitorPhase.WaitingInput => "等待回复",
        AgentMonitorPhase.Background => "后台任务",
        AgentMonitorPhase.Completed => "已完成",
        AgentMonitorPhase.Failed => "失败",
        AgentMonitorPhase.Cancelled => "已取消",
        AgentMonitorPhase.Limited => "受限",
        AgentMonitorPhase.StoppedUnconfirmed => "停止未确认",
        _ => "状态未知"
    };

    public static bool IsWaitingForAction(this AgentMonitorPhase p)
        => p is AgentMonitorPhase.WaitingApproval or AgentMonitorPhase.WaitingInput;

    public static bool IsInProgressForCompletion(this AgentMonitorPhase p) => p switch
    {
        AgentMonitorPhase.Loaded
            or AgentMonitorPhase.Running
            or AgentMonitorPhase.WaitingApproval
            or AgentMonitorPhase.WaitingInput
            or AgentMonitorPhase.Background => true,
        _ => false
    };

    public static AgentMonitorTaskGroup ToGroup(this AgentMonitorPhase p) => p switch
    {
        AgentMonitorPhase.WaitingApproval or AgentMonitorPhase.WaitingInput => AgentMonitorTaskGroup.Pending,
        AgentMonitorPhase.Failed
            or AgentMonitorPhase.Cancelled
            or AgentMonitorPhase.Limited
            or AgentMonitorPhase.StoppedUnconfirmed
            or AgentMonitorPhase.Unknown => AgentMonitorTaskGroup.Abnormal,
        AgentMonitorPhase.Loaded or AgentMonitorPhase.Running or AgentMonitorPhase.Background => AgentMonitorTaskGroup.Running,
        AgentMonitorPhase.Completed => AgentMonitorTaskGroup.Ended,
        _ => AgentMonitorTaskGroup.Abnormal
    };

    public static string DisplayName(this AgentMonitorNoteScope s) => s switch
    {
        AgentMonitorNoteScope.General => "未关联",
        AgentMonitorNoteScope.Project => "项目",
        AgentMonitorNoteScope.Session => "会话",
        _ => "未关联"
    };

    public static string DisplayName(this AgentMonitorPanelSection s) => s switch
    {
        AgentMonitorPanelSection.Tasks => "任务",
        AgentMonitorPanelSection.Notes => "记事本",
        AgentMonitorPanelSection.Sources => "来源",
        AgentMonitorPanelSection.Authorizations => "授权",
        AgentMonitorPanelSection.Connection => "连接",
        _ => "任务"
    };
}

public static class AgentMonitorRuntimeAlias
{
    public static string Device(string? deviceId)
    {
        string trimmed = (deviceId ?? "").Trim();
        if (string.IsNullOrEmpty(trimmed)) return "设备（ID 未报告）";
        return $"设备 {trimmed[..Math.Min(8, trimmed.Length)]}";
    }

    public static string Host(string? deviceId)
    {
        string trimmed = (deviceId ?? "").Trim();
        if (string.IsNullOrEmpty(trimmed)) return "主机（ID 未报告）";
        return $"主机 {trimmed[..Math.Min(8, trimmed.Length)]}";
    }
}

public static class AgentMonitorRelativeTime
{
    public static string Format(DateTimeOffset from, DateTimeOffset now)
    {
        double delta = (now - from).TotalSeconds;
        if (delta < 10) return "刚刚";
        if (delta < 60) return $"{(int)delta} 秒前";
        int mins = (int)(delta / 60);
        if (mins < 60) return $"{mins} 分钟前";
        int hours = mins / 60;
        if (hours < 24) return $"{hours} 小时前";
        int days = hours / 24;
        return $"{days} 天前";
    }

    public static string Duration(TimeSpan span)
    {
        double totalSec = Math.Max(0, span.TotalSeconds);
        if (totalSec < 60) return $"{(int)totalSec} 秒";
        int mins = (int)(totalSec / 60);
        int secs = (int)(totalSec % 60);
        if (mins < 60) return secs > 0 ? $"{mins} 分 {secs} 秒" : $"{mins} 分钟";
        int hours = mins / 60;
        int remMins = mins % 60;
        return remMins > 0 ? $"{hours} 小时 {remMins} 分" : $"{hours} 小时";
    }
}

// MARK: - Running Apps Classification (macOS + Windows bundle/process IDs)

public sealed class AgentMonitorRunningApp
{
    public string BundleId { get; init; } = "";
    public string Name { get; init; } = "";
    public bool IsInstalledOnly { get; init; }
    public string? IconPngB64 { get; init; }
}

public static class AgentMonitorRunningAppClassifier
{
    public static AgentMonitorSource? Classify(AgentMonitorRunningApp app)
    {
        if (app.IsInstalledOnly) return null;
        string bid = (app.BundleId ?? "").Trim().ToLowerInvariant();
        string name = (app.Name ?? "").Trim().ToLowerInvariant();

        if (bid.Contains("com.openai.codex") || name == "codex" || name.Contains("codex desktop"))
            return AgentMonitorSource.Codex;
        if (bid.Contains("orca") || name == "orca")
            return AgentMonitorSource.Orca;
        if (bid.Contains("anthropic.claudefordesktop") || bid.Contains("claude") || name == "claude" || name.Contains("claude code"))
            return AgentMonitorSource.ClaudeCode;
        if (bid.Contains("antigravity") || name.Contains("antigravity"))
            return AgentMonitorSource.Antigravity;
        if (bid.Contains("zcode") || name == "zcode")
            return AgentMonitorSource.ZCode;
        if (bid.Contains("minimax") || name.Contains("minimax"))
            return AgentMonitorSource.MiniMaxCode;
        if (bid.Contains("todesktop.230313mzl4w4u92") || bid.Contains("cursor") || name == "cursor")
            return AgentMonitorSource.Cursor;
        if (bid.Contains("workbuddy") || name.Contains("workbuddy"))
            return AgentMonitorSource.WorkBuddy;
        if (bid.Contains("trae") || name == "trae")
            return AgentMonitorSource.Trae;
        if (bid == "com.google.geminimacos" || name == "gemini")
            return AgentMonitorSource.Gemini;
        return null;
    }

    public static Dictionary<AgentMonitorSource, AgentMonitorRunningApp> MapStartedApps(
        IEnumerable<AgentMonitorRunningApp> apps
    )
    {
        var map = new Dictionary<AgentMonitorSource, AgentMonitorRunningApp>();
        foreach (var app in apps)
        {
            var src = Classify(app);
            if (src is null) continue;
            if (!map.TryGetValue(src.Value, out var existing) ||
                (string.IsNullOrEmpty(existing.IconPngB64) && !string.IsNullOrEmpty(app.IconPngB64)))
            {
                map[src.Value] = app;
            }
        }
        return map;
    }
}

// MARK: - Projection & Runtime Models

public sealed class AgentMonitorSourceHealth
{
    public AgentMonitorSource Source { get; init; }
    public AgentMonitorSourceHealthStatus Status { get; init; } = AgentMonitorSourceHealthStatus.Unknown;
    public string HostVersion { get; init; } = "—";
    public string Coverage { get; init; } = "尚未收到该来源的任务状态投影";
    public AgentMonitorConfidence Confidence { get; init; } = AgentMonitorConfidence.Unknown;
    public DateTimeOffset ObservedAt { get; init; } = DateTimeOffset.UtcNow;
    public string Detail { get; init; } = "无来源报告；不会推断任务完成或失败";
}

public sealed class AgentMonitorTurn
{
    public string Id { get; init; } = "";
    public int Number { get; init; } = 1;
    public AgentMonitorPhase Phase { get; init; } = AgentMonitorPhase.Unknown;
    public AgentMonitorWaitReason? WaitReason { get; init; }
    public DateTimeOffset StartedAt { get; init; }
    public DateTimeOffset? EndedAt { get; init; }
    public AgentMonitorConfidence Confidence { get; init; } = AgentMonitorConfidence.Unknown;

    public TimeSpan Duration(DateTimeOffset now)
    {
        var end = EndedAt ?? now;
        var span = end - StartedAt;
        return span < TimeSpan.Zero ? TimeSpan.Zero : span;
    }
}

public sealed class AgentMonitorTask
{
    public string Id { get; init; } = "";
    public AgentMonitorSource Source { get; init; }
    public string HostAlias { get; init; } = "";
    public string ProjectAlias { get; init; } = "";
    public string SessionAlias { get; init; } = "";
    public AgentMonitorPhase Phase { get; set; } = AgentMonitorPhase.Unknown;
    public AgentMonitorWaitReason? WaitReason { get; set; }
    public AgentMonitorConfidence Confidence { get; init; } = AgentMonitorConfidence.Unknown;
    public string Coverage { get; init; } = "";
    public DateTimeOffset ObservedAt { get; set; }
    public DateTimeOffset UpdatedAt { get; set; }
    public DateTimeOffset LastProgressAt { get; set; }
    public bool Actionable { get; set; }
    public bool Stale { get; set; }
    public AgentMonitorTaskResolution Resolution { get; set; } = AgentMonitorTaskResolution.Active;
    public string AuthorizationId { get; init; } = "";
    public int AuthorizationRevision { get; init; }
    public List<AgentMonitorTurn> Turns { get; set; } = new();
    public string? ProjectLabel { get; set; }
    public string? TaskLabel { get; set; }

    public AgentMonitorTaskGroup Group => Resolution == AgentMonitorTaskResolution.Active
        ? Phase.ToGroup()
        : AgentMonitorTaskGroup.Ended;

    public string DisplayProjectName => !string.IsNullOrWhiteSpace(ProjectLabel) ? ProjectLabel!.Trim() : ProjectAlias;
    public string DisplayTaskName => !string.IsNullOrWhiteSpace(TaskLabel) ? TaskLabel!.Trim() : SessionAlias;
    public string Title => $"{DisplayProjectName} · {DisplayTaskName}";
}

public sealed class AgentMonitorAuthorization
{
    public string Id { get; init; } = "";
    public string HostAlias { get; init; } = "";
    public string? HostDeviceId { get; init; }
    public string SubjectDeviceId { get; init; } = "";
    public string Direction { get; init; } = "host_to_observer";
    public string Purpose { get; init; } = "status_projection";
    public int Revision { get; init; }
    public DateTimeOffset IssuedAt { get; init; }
    public DateTimeOffset ExpiresAt { get; init; }
    public List<string> Scopes { get; init; } = new();
    public string Status { get; init; } = "active";
    public DateTimeOffset? RevokedAt { get; init; }
    public string? RevokeReason { get; init; }
    public bool IsObserverRole { get; init; }

    public bool IsRevoked => string.Equals(Status, "revoked", StringComparison.OrdinalIgnoreCase) || RevokedAt != null;
    public bool IsExpired(DateTimeOffset now) => !IsRevoked && now >= ExpiresAt;
    public bool IsActive(DateTimeOffset now) => !IsRevoked && !IsExpired(now);
}

public sealed class AgentMonitorRuntimeStatus
{
    [JsonPropertyName("connected")]
    public bool Connected { get; set; }

    [JsonPropertyName("local_device_id")]
    public string? LocalDeviceId { get; set; }

    [JsonPropertyName("peer_device_id")]
    public string? PeerDeviceId { get; set; }

    [JsonPropertyName("subscription_id")]
    public string SubscriptionId { get; set; } = "";

    [JsonPropertyName("logical_open")]
    public bool LogicalOpen { get; set; }

    [JsonPropertyName("authorized")]
    public bool Authorized { get; set; }

    [JsonPropertyName("grant_state")]
    public string GrantState { get; set; } = "none";

    [JsonPropertyName("grant_id")]
    public string? GrantId { get; set; }

    [JsonPropertyName("grant_revision")]
    public int? GrantRevision { get; set; }

    [JsonPropertyName("grant_expires_at_ms")]
    public long? GrantExpiresAtMs { get; set; }

    [JsonPropertyName("hello_received")]
    public bool HelloReceived { get; set; }

    [JsonPropertyName("hello_ack_accepted")]
    public bool HelloAckAccepted { get; set; }

    [JsonPropertyName("pending_subscription")]
    public bool PendingSubscription { get; set; }

    [JsonPropertyName("host_generation")]
    public int HostGeneration { get; set; }

    [JsonPropertyName("outbox_pending")]
    public int OutboxPending { get; set; }

    [JsonPropertyName("link_mode")]
    public string? LinkMode { get; set; }

    [JsonPropertyName("link_transport")]
    public string? LinkTransport { get; set; }

    [JsonPropertyName("rtt_ms")]
    public int? RttMs { get; set; }

    [JsonPropertyName("host_agent_enabled")]
    public bool HostAgentEnabled { get; set; }

    [JsonPropertyName("pending_approval_grant")]
    public bool PendingApprovalGrant { get; set; }

    [JsonPropertyName("approval_authorized")]
    public bool ApprovalAuthorized { get; set; }

    [JsonPropertyName("approval_grant_state")]
    public string ApprovalGrantState { get; set; } = "none";

    [JsonPropertyName("approval_grant_id")]
    public string? ApprovalGrantId { get; set; }

    [JsonPropertyName("approval_grant_revision")]
    public int? ApprovalGrantRevision { get; set; }

    [JsonPropertyName("approval_grant_expires_at_ms")]
    public long? ApprovalGrantExpiresAtMs { get; set; }

    [JsonPropertyName("negotiated_features")]
    public int? NegotiatedFeatures { get; set; }
}

public sealed class AgentMonitorPendingSubscription
{
    [JsonPropertyName("pending")]
    public bool Pending { get; set; }

    [JsonPropertyName("subject_device_id")]
    public string SubjectDeviceId { get; set; } = "";

    [JsonPropertyName("supported_sources_mask")]
    public uint SupportedSourcesMask { get; set; }

    [JsonPropertyName("scopes")]
    public List<string> Scopes { get; set; } = new();

    [JsonPropertyName("expected_revision")]
    public int ExpectedRevision { get; set; }

    [JsonPropertyName("expires_at_ms")]
    public long? ExpiresAtMs { get; set; }

    [JsonPropertyName("coding_mode")]
    public bool CodingMode { get; set; }

    public string SubjectAlias => AgentMonitorRuntimeAlias.Device(SubjectDeviceId);
    public string ScopeSummary => Scopes.Count == 0 ? "未声明范围" : string.Join("、", Scopes);
}

public sealed class AgentMonitorFrameEnvelope
{
    [JsonPropertyName("protocol_version")]
    public int? ProtocolVersion { get; set; }

    [JsonPropertyName("frame_id")]
    public string? FrameId { get; set; }

    [JsonPropertyName("sequence")]
    public ulong? Sequence { get; set; }

    [JsonPropertyName("subscription_id")]
    public string? SubscriptionId { get; set; }

    [JsonPropertyName("frame_tag")]
    public uint FrameTag { get; set; }

    [JsonPropertyName("frame_protobuf_b64")]
    public string? FrameProtobufB64 { get; set; }
}

public sealed class AgentMonitorRuntimeActionResult
{
    public bool Succeeded { get; init; }
    public string Message { get; init; } = "";

    public static AgentMonitorRuntimeActionResult Ok(string message) => new() { Succeeded = true, Message = message };
    public static AgentMonitorRuntimeActionResult Fail(string message) => new() { Succeeded = false, Message = message };
}

public sealed class AgentMonitorSystemNotificationEvent
{
    public string DedupeKey { get; init; } = "";
    public string TaskId { get; init; } = "";
    public AgentMonitorSource Source { get; init; }
    public string HostKey { get; init; } = "";
    public string Title { get; init; } = "";
    public string Subtitle { get; init; } = "";
    public string Body { get; init; } = "";
}

// MARK: - Notepad Models & macOS-Compatible Cross-Platform Sync Wire Format

internal sealed class EpochMsDateTimeOffsetConverter : JsonConverter<DateTimeOffset>
{
    public override DateTimeOffset Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType == JsonTokenType.Number)
        {
            double ms = reader.GetDouble();
            return DateTimeOffset.FromUnixTimeMilliseconds((long)Math.Round(ms));
        }
        if (reader.TokenType == JsonTokenType.String && DateTimeOffset.TryParse(reader.GetString(), out var dt))
            return dt;
        return DateTimeOffset.UtcNow;
    }

    public override void Write(Utf8JsonWriter writer, DateTimeOffset value, JsonSerializerOptions options)
    {
        writer.WriteNumberValue(value.ToUnixTimeMilliseconds());
    }
}

internal sealed class NullableEpochMsDateTimeOffsetConverter : JsonConverter<DateTimeOffset?>
{
    public override DateTimeOffset? Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType == JsonTokenType.Null) return null;
        if (reader.TokenType == JsonTokenType.Number)
        {
            double ms = reader.GetDouble();
            return DateTimeOffset.FromUnixTimeMilliseconds((long)Math.Round(ms));
        }
        if (reader.TokenType == JsonTokenType.String && DateTimeOffset.TryParse(reader.GetString(), out var dt))
            return dt;
        return null;
    }

    public override void Write(Utf8JsonWriter writer, DateTimeOffset? value, JsonSerializerOptions options)
    {
        if (value is null) writer.WriteNullValue();
        else writer.WriteNumberValue(value.Value.ToUnixTimeMilliseconds());
    }
}

internal sealed class AgentMonitorSourceWireConverter : JsonConverter<AgentMonitorSource?>
{
    public override AgentMonitorSource? Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType == JsonTokenType.Null) return null;
        return AgentMonitorSourceExtensions.ParseWire(reader.GetString());
    }

    public override void Write(Utf8JsonWriter writer, AgentMonitorSource? value, JsonSerializerOptions options)
    {
        if (value is null) writer.WriteNullValue();
        else writer.WriteStringValue(value.Value.WireValue());
    }
}

internal sealed class AgentMonitorNoteScopeWireConverter : JsonConverter<AgentMonitorNoteScope>
{
    public override AgentMonitorNoteScope Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        return reader.GetString()?.Trim().ToLowerInvariant() switch
        {
            "project" => AgentMonitorNoteScope.Project,
            "session" => AgentMonitorNoteScope.Session,
            _ => AgentMonitorNoteScope.General
        };
    }

    public override void Write(Utf8JsonWriter writer, AgentMonitorNoteScope value, JsonSerializerOptions options)
    {
        writer.WriteStringValue(value switch
        {
            AgentMonitorNoteScope.Project => "project",
            AgentMonitorNoteScope.Session => "session",
            _ => "general"
        });
    }
}

public sealed class AgentMonitorNote
{
    [JsonPropertyName("id")]
    public string Id { get; set; } = $"note-{Guid.NewGuid().ToString().ToLowerInvariant()}";

    [JsonPropertyName("hostKey")]
    public string HostKey { get; set; } = "";

    [JsonPropertyName("hostDeviceID")]
    public string? HostDeviceId { get; set; }

    [JsonPropertyName("hostDisplayName")]
    public string HostDisplayName { get; set; } = "";

    [JsonPropertyName("scope")]
    [JsonConverter(typeof(AgentMonitorNoteScopeWireConverter))]
    public AgentMonitorNoteScope Scope { get; set; } = AgentMonitorNoteScope.General;

    [JsonPropertyName("source")]
    [JsonConverter(typeof(AgentMonitorSourceWireConverter))]
    public AgentMonitorSource? Source { get; set; }

    [JsonPropertyName("projectName")]
    public string ProjectName { get; set; } = "";

    [JsonPropertyName("sessionName")]
    public string? SessionName { get; set; }

    [JsonPropertyName("taskID")]
    public string? TaskId { get; set; }

    [JsonPropertyName("title")]
    public string Title { get; set; } = "";

    [JsonPropertyName("content")]
    public string Content { get; set; } = "";

    [JsonPropertyName("isCompleted")]
    public bool IsCompleted { get; set; }

    [JsonPropertyName("completedAt")]
    [JsonConverter(typeof(NullableEpochMsDateTimeOffsetConverter))]
    public DateTimeOffset? CompletedAt { get; set; }

    [JsonPropertyName("createdAt")]
    [JsonConverter(typeof(EpochMsDateTimeOffsetConverter))]
    public DateTimeOffset CreatedAt { get; set; } = DateTimeOffset.UtcNow;

    [JsonPropertyName("updatedAt")]
    [JsonConverter(typeof(EpochMsDateTimeOffsetConverter))]
    public DateTimeOffset UpdatedAt { get; set; } = DateTimeOffset.UtcNow;

    [JsonPropertyName("syncedToHostAt")]
    [JsonConverter(typeof(NullableEpochMsDateTimeOffsetConverter))]
    public DateTimeOffset? SyncedToHostAt { get; set; }

    [JsonIgnore]
    public bool HasSyncTargetHost =>
        !string.IsNullOrWhiteSpace(HostKey) || !string.IsNullOrWhiteSpace(HostDeviceId);

    [JsonIgnore]
    public List<string> AssociationSummaryParts
    {
        get
        {
            var parts = new List<string>(3);
            if (Source is { } src) parts.Add(src.DisplayName());
            string proj = (ProjectName ?? "").Trim();
            if (!string.IsNullOrEmpty(proj)) parts.Add(proj);
            string sess = (SessionName ?? "").Trim();
            if (!string.IsNullOrEmpty(sess)) parts.Add(sess);
            return parts;
        }
    }

    [JsonIgnore]
    public string TargetDisplayLabel
    {
        get
        {
            var parts = AssociationSummaryParts;
            return parts.Count == 0 ? "未关联" : string.Join(" · ", parts);
        }
    }

    /// <summary>One-click copy copies note body content only, never the title.</summary>
    [JsonIgnore]
    public string CopyableText => (Content ?? "").Trim();
}

public sealed class AgentMonitorNoteSyncEnvelope
{
    public const string HashPrefix = "openuu-agent-note-v1:";
    public const string AckHashPrefix = "openuu-agent-note-ack-v1:";

    private static readonly JsonSerializerOptions WireOptions = new()
    {
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull
    };

    [JsonPropertyName("version")]
    public int Version { get; set; } = 1;

    [JsonPropertyName("action")]
    public string Action { get; set; } = "upsert";

    [JsonPropertyName("note")]
    public AgentMonitorNote? Note { get; set; }

    [JsonPropertyName("noteID")]
    public string NoteId { get; set; } = "";

    [JsonPropertyName("sentAtMS")]
    public ulong SentAtMs { get; set; }

    public string? EncodeJson()
    {
        try { return JsonSerializer.Serialize(this, WireOptions); }
        catch { return null; }
    }

    public static AgentMonitorNoteSyncEnvelope? Decode(string? json)
    {
        if (string.IsNullOrWhiteSpace(json) || Encoding.UTF8.GetByteCount(json) > 256 * 1024)
            return null;
        try { return JsonSerializer.Deserialize<AgentMonitorNoteSyncEnvelope>(json, WireOptions); }
        catch { return null; }
    }
}

public sealed class AgentMonitorNoteSyncAck
{
    [JsonPropertyName("noteID")]
    public string NoteId { get; set; } = "";

    [JsonPropertyName("receivedAtMS")]
    public ulong ReceivedAtMs { get; set; }

    public string? EncodeJson()
    {
        try { return JsonSerializer.Serialize(this); }
        catch { return null; }
    }

    public static AgentMonitorNoteSyncAck? Decode(string? json)
    {
        if (string.IsNullOrWhiteSpace(json) || json.Length > 4096) return null;
        try { return JsonSerializer.Deserialize<AgentMonitorNoteSyncAck>(json); }
        catch { return null; }
    }
}

public static class AgentMonitorNoteStore
{
    private static readonly JsonSerializerOptions FileOptions = new()
    {
        WriteIndented = true,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull
    };

    public static string GetBaseDir(string? customConfigDir = null)
    {
        string root = !string.IsNullOrWhiteSpace(customConfigDir)
            ? customConfigDir.Trim()
            : Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
                "openuu"
            );
        return Path.Combine(root, "agent-monitor");
    }

    public static string GetNotesFilePath(string? customConfigDir = null)
        => Path.Combine(GetBaseDir(customConfigDir), "notes.json");

    public static List<AgentMonitorNote> Load(string filePath)
    {
        try
        {
            if (!File.Exists(filePath)) return new();
            var info = new FileInfo(filePath);
            if (info.Length > 4 * 1024 * 1024) return new();
            string json = File.ReadAllText(filePath, Encoding.UTF8);
            return JsonSerializer.Deserialize<List<AgentMonitorNote>>(json, FileOptions) ?? new();
        }
        catch
        {
            return new();
        }
    }

    public static void Save(IEnumerable<AgentMonitorNote> notes, string filePath)
    {
        try
        {
            string? dir = Path.GetDirectoryName(filePath);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            string json = JsonSerializer.Serialize(notes.ToList(), FileOptions);
            string tmp = filePath + ".tmp";
            File.WriteAllText(tmp, json, Encoding.UTF8);
            File.Move(tmp, filePath, overwrite: true);
        }
        catch
        {
        }
    }

    public static void WriteHostMarkdownMirror(AgentMonitorNote note, string? customConfigDir = null)
    {
        try
        {
            string root = Path.Combine(GetBaseDir(customConfigDir), "notes-synced");
            string safeProj = SanitizeComponent(note.ProjectName, "general");
            string safeId = SanitizeComponent(note.Id, "note");
            string dir = Path.Combine(root, safeProj);
            Directory.CreateDirectory(dir);
            string path = Path.Combine(dir, $"{safeId}.md");

            var lines = new List<string>
            {
                $"# {(string.IsNullOrWhiteSpace(note.Title) ? note.TargetDisplayLabel : note.Title)}",
                ""
            };
            if (note.Source is { } src) lines.Add($"- Coding Agent：{src.DisplayName()}");
            string proj = (note.ProjectName ?? "").Trim();
            if (!string.IsNullOrEmpty(proj)) lines.Add($"- 项目：{proj}");
            string sess = (note.SessionName ?? "").Trim();
            if (!string.IsNullOrEmpty(sess)) lines.Add($"- 会话：{sess}");
            if (note.AssociationSummaryParts.Count == 0) lines.Add("- 关联：未关联");
            lines.Add($"- 状态：{(note.IsCompleted ? "已完成" : "进行中")}");
            lines.Add("");
            lines.Add(note.Content ?? "");
            lines.Add("");
            File.WriteAllText(path, string.Join("\n", lines), Encoding.UTF8);
        }
        catch
        {
        }
    }

    public static void RemoveHostMarkdownMirror(string noteId, string? projectName, string? customConfigDir = null)
    {
        try
        {
            string root = Path.Combine(GetBaseDir(customConfigDir), "notes-synced");
            string safeProj = SanitizeComponent(projectName ?? "", "general");
            string safeId = SanitizeComponent(noteId, "note");
            string path = Path.Combine(root, safeProj, $"{safeId}.md");
            if (File.Exists(path)) File.Delete(path);
        }
        catch
        {
        }
    }

    private static string SanitizeComponent(string raw, string fallback)
    {
        var sb = new StringBuilder();
        foreach (char c in raw.Trim())
        {
            if (char.IsLetterOrDigit(c) || c == '-' || c == '_' || c == '.' || c == ' ')
                sb.Append(c);
            else
                sb.Append('_');
        }
        string s = sb.ToString().Trim();
        if (string.IsNullOrEmpty(s)) return fallback;
        return s.Length > 64 ? s[..64] : s;
    }
}

// MARK: - Preferences

public sealed class AgentMonitorEntryPreferences
{
    public bool MonitoringEnabled { get; set; } = true;
    public bool LeftClickOpensMenu { get; set; } = false;
    public bool AllowToolDisplayTitles { get; set; } = true;
    public bool HideSessionTitles { get; set; } = false;
    public bool EnableGlobalHotkey { get; set; } = true;
    public List<string> RemoteApprovalAuthorizedDeviceIds { get; set; } = new();

    private static readonly JsonSerializerOptions PrefOptions = new() { WriteIndented = true };

    public static AgentMonitorEntryPreferences Load(string? customConfigDir = null)
    {
        string path = Path.Combine(AgentMonitorNoteStore.GetBaseDir(customConfigDir), "preferences.json");
        try
        {
            if (!File.Exists(path)) return new();
            string json = File.ReadAllText(path, Encoding.UTF8);
            return JsonSerializer.Deserialize<AgentMonitorEntryPreferences>(json, PrefOptions) ?? new();
        }
        catch
        {
            return new();
        }
    }

    public void Save(string? customConfigDir = null)
    {
        string path = Path.Combine(AgentMonitorNoteStore.GetBaseDir(customConfigDir), "preferences.json");
        try
        {
            string? dir = Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            File.WriteAllText(path, JsonSerializer.Serialize(this, PrefOptions), Encoding.UTF8);
        }
        catch
        {
        }
    }
}

// MARK: - Projection Frame Decoder (matches Rust openuu_agent_decode_projection_frame_json)

public static class AgentMonitorProjectionWireDecoder
{
    public sealed class DecodedSnapshot
    {
        public string StreamId { get; init; } = "";
        public ulong Watermark { get; init; }
        public DateTimeOffset GeneratedAt { get; init; }
        public List<AgentMonitorSourceHealth> Sources { get; init; } = new();
        public List<AgentMonitorTask> Tasks { get; init; } = new();
    }

    public sealed class DecodedDelta
    {
        public string StreamId { get; init; } = "";
        public ulong RangeId { get; init; }
        public ulong Watermark { get; init; }
        public DateTimeOffset ObservedAt { get; init; }
        public List<AgentMonitorSourceHealth> Sources { get; init; } = new();
        public List<AgentMonitorTask> Upserted { get; init; } = new();
        public List<string> ResolvedTaskIds { get; init; } = new();
    }

    public static (DecodedSnapshot? Snapshot, DecodedDelta? Delta) DecodeFromFrame(
        AgentMonitorFrameEnvelope envelope,
        string fallbackHostAlias,
        string authorizationId,
        int authorizationRevision
    )
    {
        if ((envelope.FrameTag != 15 && envelope.FrameTag != 16) ||
            string.IsNullOrWhiteSpace(envelope.FrameProtobufB64))
            return (null, null);

        byte[] rawBytes;
        try { rawBytes = Convert.FromBase64String(envelope.FrameProtobufB64); }
        catch { return (null, null); }

        string? decodedJson = OpenUUBridge.AgentDecodeProjectionFrameJson(envelope.FrameTag, rawBytes);
        if (string.IsNullOrWhiteSpace(decodedJson))
            return (null, null);

        try
        {
            using var doc = JsonDocument.Parse(decodedJson);
            var root = doc.RootElement;
            if (envelope.FrameTag == 15 && root.TryGetProperty("snapshot", out var snapEl))
            {
                return (ParseSnapshot(snapEl, fallbackHostAlias, authorizationId, authorizationRevision), null);
            }
            if (envelope.FrameTag == 16 && root.TryGetProperty("delta", out var deltaEl))
            {
                return (null, ParseDelta(deltaEl, fallbackHostAlias, authorizationId, authorizationRevision));
            }
        }
        catch
        {
        }
        return (null, null);
    }

    private static DecodedSnapshot ParseSnapshot(
        JsonElement el,
        string fallbackHostAlias,
        string authId,
        int authRev
    )
    {
        var sources = ParseSources(el);
        var tasks = ParseRecords(el, "records", fallbackHostAlias, authId, authRev);
        return new DecodedSnapshot
        {
            StreamId = GetString(el, "stream_id"),
            Watermark = GetUInt64(el, "watermark"),
            GeneratedAt = FromEpochMs(GetUInt64(el, "generated_at_ms")),
            Sources = sources,
            Tasks = tasks
        };
    }

    private static DecodedDelta ParseDelta(
        JsonElement el,
        string fallbackHostAlias,
        string authId,
        int authRev
    )
    {
        var resolved = new List<string>();
        if (el.TryGetProperty("resolved_task_ids", out var resEl) && resEl.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in resEl.EnumerateArray())
            {
                string? id = item.GetString();
                if (!string.IsNullOrWhiteSpace(id)) resolved.Add(id);
            }
        }
        return new DecodedDelta
        {
            StreamId = GetString(el, "stream_id"),
            RangeId = GetUInt64(el, "range_id"),
            Watermark = GetUInt64(el, "watermark"),
            ObservedAt = FromEpochMs(GetUInt64(el, "observed_at_ms")),
            Sources = ParseSources(el),
            Upserted = ParseRecords(el, "upserted", fallbackHostAlias, authId, authRev),
            ResolvedTaskIds = resolved
        };
    }

    private static List<AgentMonitorSourceHealth> ParseSources(JsonElement parent)
    {
        var list = new List<AgentMonitorSourceHealth>();
        if (!parent.TryGetProperty("sources", out var arr) || arr.ValueKind != JsonValueKind.Array)
            return list;

        foreach (var item in arr.EnumerateArray())
        {
            var src = AgentMonitorSourceExtensions.ParseWire(GetString(item, "source"));
            if (src is null) continue;
            var status = ParseSourceHealthStatus(GetString(item, "status"));
            var conf = ParseConfidence(GetString(item, "confidence"));
            string hostVer = GetString(item, "host_version");
            string coverage = GetString(item, "coverage");
            list.Add(new AgentMonitorSourceHealth
            {
                Source = src.Value,
                Status = status,
                HostVersion = string.IsNullOrWhiteSpace(hostVer) ? "—" : hostVer,
                Coverage = string.IsNullOrWhiteSpace(coverage) ? "只读元数据" : coverage,
                Confidence = conf,
                ObservedAt = FromEpochMs(GetUInt64(item, "observed_at_ms")),
                Detail = coverage
            });
        }
        return list;
    }

    private static List<AgentMonitorTask> ParseRecords(
        JsonElement parent,
        string arrayProp,
        string fallbackHostAlias,
        string authId,
        int authRev
    )
    {
        var list = new List<AgentMonitorTask>();
        if (!parent.TryGetProperty(arrayProp, out var arr) || arr.ValueKind != JsonValueKind.Array)
            return list;

        foreach (var item in arr.EnumerateArray())
        {
            var src = AgentMonitorSourceExtensions.ParseWire(GetString(item, "source"));
            if (src is null) continue;

            string taskId = GetString(item, "task_id");
            if (string.IsNullOrWhiteSpace(taskId)) continue;

            string hostAlias = GetString(item, "host_alias");
            if (string.IsNullOrWhiteSpace(hostAlias)) hostAlias = fallbackHostAlias;

            var phase = ParsePhase(GetString(item, "phase"));
            var waitReason = ParseWaitReason(GetString(item, "wait_reason"));
            var confidence = ParseConfidence(GetString(item, "confidence"));
            var observedAt = FromEpochMs(GetUInt64(item, "observed_at_ms"));
            var updatedAt = FromEpochMs(GetUInt64(item, "updated_at_ms"));
            var lastProgressAt = FromEpochMs(GetUInt64(item, "last_progress_at_ms"));
            string turnId = GetString(item, "turn_id");
            if (string.IsNullOrWhiteSpace(turnId)) turnId = $"{taskId}:t1";
            int turnNum = DecodeTurnNumber(turnId) ?? 1;
            DateTimeOffset? endedAt = phase is AgentMonitorPhase.Completed
                or AgentMonitorPhase.Failed
                or AgentMonitorPhase.Cancelled
                ? updatedAt
                : null;

            var turn = new AgentMonitorTurn
            {
                Id = turnId,
                Number = turnNum,
                Phase = phase,
                WaitReason = waitReason,
                StartedAt = lastProgressAt < observedAt ? lastProgressAt : observedAt,
                EndedAt = endedAt,
                Confidence = confidence
            };

            string? projectLabel = GetOptionalString(item, "project_label");
            string? taskLabel = GetOptionalString(item, "task_label");

            list.Add(new AgentMonitorTask
            {
                Id = taskId,
                Source = src.Value,
                HostAlias = hostAlias,
                ProjectAlias = GetString(item, "project_alias"),
                SessionAlias = GetString(item, "session_alias"),
                Phase = phase,
                WaitReason = waitReason,
                Confidence = confidence,
                Coverage = GetString(item, "coverage"),
                ObservedAt = observedAt,
                UpdatedAt = updatedAt,
                LastProgressAt = lastProgressAt,
                Actionable = GetBool(item, "actionable"),
                Stale = GetBool(item, "stale"),
                Resolution = AgentMonitorTaskResolution.Active,
                AuthorizationId = authId,
                AuthorizationRevision = authRev,
                Turns = new List<AgentMonitorTurn> { turn },
                ProjectLabel = projectLabel,
                TaskLabel = taskLabel
            });
        }
        return list;
    }

    public static int? DecodeTurnNumber(string? turnId)
    {
        if (string.IsNullOrWhiteSpace(turnId) || !turnId.StartsWith("turn:n", StringComparison.Ordinal))
            return null;
        int colon = turnId.IndexOf(':', 6);
        if (colon <= 6) return null;
        return int.TryParse(turnId[6..colon], out int n) && n > 0 ? n : null;
    }

    private static AgentMonitorSourceHealthStatus ParseSourceHealthStatus(string raw) => raw.ToLowerInvariant() switch
    {
        "ok" => AgentMonitorSourceHealthStatus.Ok,
        "degraded" => AgentMonitorSourceHealthStatus.Degraded,
        "offline" => AgentMonitorSourceHealthStatus.Offline,
        "unsupported" => AgentMonitorSourceHealthStatus.Unsupported,
        _ => AgentMonitorSourceHealthStatus.Unknown
    };

    private static AgentMonitorConfidence ParseConfidence(string raw) => raw.ToLowerInvariant() switch
    {
        "confirmed" => AgentMonitorConfidence.Confirmed,
        "reported" => AgentMonitorConfidence.Reported,
        "inferred" => AgentMonitorConfidence.Inferred,
        _ => AgentMonitorConfidence.Unknown
    };

    private static AgentMonitorPhase ParsePhase(string raw) => raw.ToLowerInvariant() switch
    {
        "loaded" => AgentMonitorPhase.Loaded,
        "running" => AgentMonitorPhase.Running,
        "waiting_approval" => AgentMonitorPhase.WaitingApproval,
        "waiting_input" => AgentMonitorPhase.WaitingInput,
        "background" => AgentMonitorPhase.Background,
        "completed" => AgentMonitorPhase.Completed,
        "failed" => AgentMonitorPhase.Failed,
        "cancelled" => AgentMonitorPhase.Cancelled,
        "limited" => AgentMonitorPhase.Limited,
        "stopped_unconfirmed" => AgentMonitorPhase.StoppedUnconfirmed,
        _ => AgentMonitorPhase.Unknown
    };

    private static AgentMonitorWaitReason? ParseWaitReason(string raw) => raw.ToLowerInvariant() switch
    {
        "approval" => AgentMonitorWaitReason.Approval,
        "user_input" => AgentMonitorWaitReason.UserInput,
        "network" => AgentMonitorWaitReason.Network,
        "host_limitation" => AgentMonitorWaitReason.HostLimitation,
        "unknown" => AgentMonitorWaitReason.Unknown,
        _ => null
    };

    private static string GetString(JsonElement el, string prop)
        => el.TryGetProperty(prop, out var v) && v.ValueKind == JsonValueKind.String ? (v.GetString() ?? "") : "";

    private static string? GetOptionalString(JsonElement el, string prop)
    {
        if (!el.TryGetProperty(prop, out var v) || v.ValueKind != JsonValueKind.String) return null;
        string? s = v.GetString()?.Trim();
        return string.IsNullOrEmpty(s) ? null : s;
    }

    private static ulong GetUInt64(JsonElement el, string prop)
    {
        if (!el.TryGetProperty(prop, out var v)) return 0;
        if (v.ValueKind == JsonValueKind.Number && v.TryGetUInt64(out ulong u)) return u;
        return 0;
    }

    private static bool GetBool(JsonElement el, string prop)
        => el.TryGetProperty(prop, out var v) && v.ValueKind == JsonValueKind.True;

    private static DateTimeOffset FromEpochMs(ulong ms)
        => ms == 0 ? DateTimeOffset.UtcNow : DateTimeOffset.FromUnixTimeMilliseconds((long)Math.Min(ms, (ulong)long.MaxValue));
}
