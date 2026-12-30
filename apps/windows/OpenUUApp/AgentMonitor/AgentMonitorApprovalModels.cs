using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace OpenUU.AgentMonitor;

using OpenUU.Shared;

public enum AgentMonitorApprovalKind
{
    Command,
    FileChange,
    Permissions,
    Other
}

public enum AgentMonitorApprovalChoice
{
    Approve,
    Deny
}

public enum AgentMonitorApprovalDecisionStatus
{
    Applied,
    RejectedUnauthorized,
    RejectedExpired,
    RejectedStale,
    RejectedDuplicate,
    RejectedConflict,
    RejectedUnavailable,
    Withdrawn,
    DeliveryFailed
}

public enum AgentMonitorApprovalItemState
{
    Pending,
    Submitting,
    Resolved,
    Withdrawn,
    Failed
}

public static class AgentMonitorApprovalLabels
{
    public static string DisplayName(this AgentMonitorApprovalKind kind) => kind switch
    {
        AgentMonitorApprovalKind.Command => "执行命令",
        AgentMonitorApprovalKind.FileChange => "修改文件",
        AgentMonitorApprovalKind.Permissions => "请求权限",
        _ => "工具确认"
    };

    public static string WireValue(this AgentMonitorApprovalChoice choice) => choice switch
    {
        AgentMonitorApprovalChoice.Approve => "approve",
        _ => "deny"
    };

    public static string DisplayName(this AgentMonitorApprovalChoice choice) => choice switch
    {
        AgentMonitorApprovalChoice.Approve => "批准",
        _ => "拒绝"
    };

    public static string DisplayName(this AgentMonitorApprovalDecisionStatus status) => status switch
    {
        AgentMonitorApprovalDecisionStatus.Applied => "已生效",
        AgentMonitorApprovalDecisionStatus.RejectedUnauthorized => "未授权",
        AgentMonitorApprovalDecisionStatus.RejectedExpired => "已过期",
        AgentMonitorApprovalDecisionStatus.RejectedStale => "已失效",
        AgentMonitorApprovalDecisionStatus.RejectedDuplicate => "重复提交",
        AgentMonitorApprovalDecisionStatus.RejectedConflict => "决定冲突",
        AgentMonitorApprovalDecisionStatus.RejectedUnavailable => "宿主不可用",
        AgentMonitorApprovalDecisionStatus.Withdrawn => "已撤回",
        AgentMonitorApprovalDecisionStatus.DeliveryFailed => "投递失败",
        _ => "未知状态"
    };
}

public sealed class AgentMonitorApprovalOption
{
    public string Id { get; init; } = "";
    public string Label { get; init; } = "";
    public AgentMonitorApprovalChoice? Choice { get; init; }
}

public static class AgentMonitorApprovalOptionCodec
{
    public const string TrailerPrefix = " [[options:";
    public const string MetaTrailerPrefix = " [[meta:";
    public const string TrailerSuffix = "]]";

    public static (string Content, List<AgentMonitorApprovalOption> Options) ParseDetail(string? rawDetail)
    {
        string remaining = rawDetail ?? "";
        var options = new List<AgentMonitorApprovalOption>();

        while (remaining.EndsWith(TrailerSuffix, StringComparison.Ordinal))
        {
            int optIdx = remaining.LastIndexOf(TrailerPrefix, StringComparison.Ordinal);
            int metaIdx = remaining.LastIndexOf(MetaTrailerPrefix, StringComparison.Ordinal);
            if (optIdx < 0 && metaIdx < 0) break;

            bool isMeta = metaIdx > optIdx;
            int prefixIdx = isMeta ? metaIdx : optIdx;
            int prefixLen = isMeta ? MetaTrailerPrefix.Length : TrailerPrefix.Length;
            int bodyStart = prefixIdx + prefixLen;
            int bodyEnd = remaining.Length - TrailerSuffix.Length;
            if (bodyStart > bodyEnd) break;

            string body = remaining[bodyStart..bodyEnd];
            remaining = remaining[..prefixIdx].Trim();

            if (isMeta || options.Count > 0) continue;

            var parts = body.Split('|', StringSplitOptions.RemoveEmptyEntries);
            for (int i = 0; i < parts.Length; i++)
            {
                string entry = parts[i];
                int eq = entry.IndexOf('=');
                if (eq <= 0) continue;
                string token = entry[..eq].Trim().ToLowerInvariant();
                string label = entry[(eq + 1)..].Trim();
                if (string.IsNullOrEmpty(label)) continue;

                AgentMonitorApprovalChoice? choice = token switch
                {
                    "approve" => AgentMonitorApprovalChoice.Approve,
                    "deny" => AgentMonitorApprovalChoice.Deny,
                    _ => null
                };
                options.Add(new AgentMonitorApprovalOption
                {
                    Id = $"opt-{i}-{token}",
                    Label = label,
                    Choice = choice
                });
            }
        }
        return (remaining.Trim(), options);
    }
}

public sealed class AgentMonitorApprovalRequest
{
    public string ApprovalId { get; init; } = "";
    public string TaskId { get; init; } = "";
    public string TurnId { get; init; } = "";
    public string ItemId { get; init; } = "";
    public AgentMonitorApprovalKind Kind { get; init; } = AgentMonitorApprovalKind.Other;
    public string Title { get; init; } = "";
    public string Detail { get; init; } = "";
    public int Revision { get; init; } = 1;
    public DateTimeOffset CreatedAt { get; init; } = DateTimeOffset.UtcNow;
    public DateTimeOffset ExpiresAt { get; init; } = DateTimeOffset.UtcNow.AddMinutes(5);
    public string? ProjectLabel { get; init; }
    public string? TaskLabel { get; init; }

    public bool IsExpired(DateTimeOffset now) => now >= ExpiresAt;

    public (string Content, List<AgentMonitorApprovalOption> Options) ParsedDetail
        => AgentMonitorApprovalOptionCodec.ParseDetail(Detail);
}

public sealed class AgentMonitorApprovalResult
{
    public string ApprovalId { get; init; } = "";
    public int Revision { get; init; } = 1;
    public AgentMonitorApprovalChoice Choice { get; init; } = AgentMonitorApprovalChoice.Deny;
    public AgentMonitorApprovalDecisionStatus Status { get; init; } = AgentMonitorApprovalDecisionStatus.RejectedUnavailable;
    public DateTimeOffset ResolvedAt { get; init; } = DateTimeOffset.UtcNow;
}

public sealed class AgentMonitorApprovalItem
{
    public AgentMonitorApprovalRequest Request { get; init; } = new();
    public string HostKey { get; init; } = "";
    public string? HostDeviceId { get; init; }
    public AgentMonitorApprovalItemState State { get; set; } = AgentMonitorApprovalItemState.Pending;
    public AgentMonitorApprovalChoice? SubmittedChoice { get; set; }
    public AgentMonitorApprovalResult? Result { get; set; }
    public string? WithdrawReason { get; set; }
    public string? FailureMessage { get; set; }
    public DateTimeOffset ReceivedAt { get; init; } = DateTimeOffset.UtcNow;

    public string Id => Request.ApprovalId;

    public bool CanSubmitDecision(DateTimeOffset now)
        => State == AgentMonitorApprovalItemState.Pending && !Request.IsExpired(now);
}

public sealed class AgentMonitorPendingApprovalGrant
{
    [JsonPropertyName("pending")]
    public bool Pending { get; set; }

    [JsonPropertyName("subject_device_id")]
    public string SubjectDeviceId { get; set; } = "";

    [JsonPropertyName("scopes")]
    public List<string> Scopes { get; set; } = new();

    [JsonPropertyName("expected_revision")]
    public int ExpectedRevision { get; set; }

    [JsonPropertyName("expires_at_ms")]
    public long? ExpiresAtMs { get; set; }

    [JsonPropertyName("direction")]
    public string Direction { get; set; } = "";

    [JsonPropertyName("purpose")]
    public string Purpose { get; set; } = "";

    [JsonPropertyName("host_generation")]
    public int HostGeneration { get; set; }

    public string SubjectAlias => AgentMonitorRuntimeAlias.Device(SubjectDeviceId);
    public string ScopeSummary => Scopes.Count == 0 ? "approval.read、approval.decide" : string.Join("、", Scopes);
    public bool IsExpired(DateTimeOffset now)
        => ExpiresAtMs.HasValue && now.ToUnixTimeMilliseconds() >= ExpiresAtMs.Value;
}

public sealed class AgentMonitorApprovalDecisionPayload
{
    [JsonPropertyName("approval_id")]
    public string ApprovalId { get; init; } = "";

    [JsonPropertyName("expected_revision")]
    public int ExpectedRevision { get; init; } = 1;

    [JsonPropertyName("choice")]
    public string Choice { get; init; } = "deny";

    [JsonPropertyName("idempotency_key")]
    public string IdempotencyKey { get; init; } = "";

    public string EncodeJson() => JsonSerializer.Serialize(this);

    public static AgentMonitorApprovalDecisionPayload Create(
        string approvalId,
        int expectedRevision,
        AgentMonitorApprovalChoice choice
    ) => new()
    {
        ApprovalId = approvalId,
        ExpectedRevision = expectedRevision <= 0 ? 1 : expectedRevision,
        Choice = choice.WireValue(),
        IdempotencyKey = $"win-dec-{Guid.NewGuid():N}"
    };
}

/// <summary>
/// Strict decoder for ApprovalRequest (tag 21), ApprovalResult (tag 23), and ApprovalWithdraw (tag 24)
/// frames decoded by Rust <c>openuu_agent_decode_approval_frame_json</c>.
/// </summary>
public static class AgentMonitorApprovalWireDecoder
{
    public static AgentMonitorApprovalRequest? DecodeRequestFrame(AgentMonitorFrameEnvelope env)
    {
        if (env.FrameTag != 21 || string.IsNullOrWhiteSpace(env.FrameProtobufB64)) return null;
        string? json = DecodeRawFrameJson(21, env.FrameProtobufB64);
        if (string.IsNullOrWhiteSpace(json)) return null;

        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (!root.TryGetProperty("approval_request", out var req)) return null;

            string approvalId = GetStr(req, "approval_id");
            if (string.IsNullOrWhiteSpace(approvalId)) return null;

            return new AgentMonitorApprovalRequest
            {
                ApprovalId = approvalId,
                TaskId = GetStr(req, "task_id"),
                TurnId = GetStr(req, "turn_id"),
                ItemId = GetStr(req, "item_id"),
                Kind = ParseKind(GetStr(req, "kind")),
                Title = GetStr(req, "title"),
                Detail = GetStr(req, "detail"),
                Revision = GetInt(req, "revision", 1),
                CreatedAt = FromEpochMs(GetUInt64(req, "created_at_ms")),
                ExpiresAt = FromEpochMs(GetUInt64(req, "expires_at_ms")),
                ProjectLabel = GetOptStr(req, "project_label"),
                TaskLabel = GetOptStr(req, "task_label")
            };
        }
        catch
        {
            return null;
        }
    }

    public static AgentMonitorApprovalResult? DecodeResultFrame(AgentMonitorFrameEnvelope env)
    {
        if (env.FrameTag != 23 || string.IsNullOrWhiteSpace(env.FrameProtobufB64)) return null;
        string? json = DecodeRawFrameJson(23, env.FrameProtobufB64);
        if (string.IsNullOrWhiteSpace(json)) return null;

        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (!root.TryGetProperty("approval_result", out var res)) return null;

            string approvalId = GetStr(res, "approval_id");
            if (string.IsNullOrWhiteSpace(approvalId)) return null;

            return new AgentMonitorApprovalResult
            {
                ApprovalId = approvalId,
                Revision = GetInt(res, "revision", 1),
                Choice = ParseChoice(GetStr(res, "choice")),
                Status = ParseStatus(GetStr(res, "status")),
                ResolvedAt = FromEpochMs(GetUInt64(res, "resolved_at_ms"))
            };
        }
        catch
        {
            return null;
        }
    }

    public static (string ApprovalId, int Revision, string ReasonCode)? DecodeWithdrawFrame(AgentMonitorFrameEnvelope env)
    {
        if (env.FrameTag != 24 || string.IsNullOrWhiteSpace(env.FrameProtobufB64)) return null;
        string? json = DecodeRawFrameJson(24, env.FrameProtobufB64);
        if (string.IsNullOrWhiteSpace(json)) return null;

        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (!root.TryGetProperty("approval_withdraw", out var wd)) return null;

            string approvalId = GetStr(wd, "approval_id");
            if (string.IsNullOrWhiteSpace(approvalId)) return null;

            return (approvalId, GetInt(wd, "revision", 1), GetStr(wd, "reason_code"));
        }
        catch
        {
            return null;
        }
    }

    private static string? DecodeRawFrameJson(uint tag, string b64)
    {
        try
        {
            byte[] bytes = Convert.FromBase64String(b64);
            return OpenUUBridge.AgentDecodeApprovalFrameJson(tag, bytes);
        }
        catch
        {
            return null;
        }
    }

    private static AgentMonitorApprovalKind ParseKind(string raw) => raw.ToLowerInvariant() switch
    {
        "command" => AgentMonitorApprovalKind.Command,
        "file_change" => AgentMonitorApprovalKind.FileChange,
        "permissions" => AgentMonitorApprovalKind.Permissions,
        _ => AgentMonitorApprovalKind.Other
    };

    private static AgentMonitorApprovalChoice ParseChoice(string raw) => raw.ToLowerInvariant() switch
    {
        "approve" => AgentMonitorApprovalChoice.Approve,
        _ => AgentMonitorApprovalChoice.Deny
    };

    private static AgentMonitorApprovalDecisionStatus ParseStatus(string raw) => raw.ToLowerInvariant() switch
    {
        "applied" => AgentMonitorApprovalDecisionStatus.Applied,
        "rejected_unauthorized" => AgentMonitorApprovalDecisionStatus.RejectedUnauthorized,
        "rejected_expired" => AgentMonitorApprovalDecisionStatus.RejectedExpired,
        "rejected_stale" => AgentMonitorApprovalDecisionStatus.RejectedStale,
        "rejected_duplicate" => AgentMonitorApprovalDecisionStatus.RejectedDuplicate,
        "rejected_conflict" => AgentMonitorApprovalDecisionStatus.RejectedConflict,
        "withdrawn" => AgentMonitorApprovalDecisionStatus.Withdrawn,
        "delivery_failed" => AgentMonitorApprovalDecisionStatus.DeliveryFailed,
        _ => AgentMonitorApprovalDecisionStatus.RejectedUnavailable
    };

    private static string GetStr(JsonElement el, string prop)
        => el.TryGetProperty(prop, out var v) && v.ValueKind == JsonValueKind.String ? (v.GetString() ?? "") : "";

    private static string? GetOptStr(JsonElement el, string prop)
    {
        if (!el.TryGetProperty(prop, out var v) || v.ValueKind != JsonValueKind.String) return null;
        string? s = v.GetString()?.Trim();
        return string.IsNullOrEmpty(s) ? null : s;
    }

    private static int GetInt(JsonElement el, string prop, int fallback)
        => el.TryGetProperty(prop, out var v) && v.ValueKind == JsonValueKind.Number && v.TryGetInt32(out int i) ? i : fallback;

    private static ulong GetUInt64(JsonElement el, string prop)
        => el.TryGetProperty(prop, out var v) && v.ValueKind == JsonValueKind.Number && v.TryGetUInt64(out ulong u) ? u : 0;

    private static DateTimeOffset FromEpochMs(ulong ms)
        => ms == 0 ? DateTimeOffset.UtcNow : DateTimeOffset.FromUnixTimeMilliseconds((long)Math.Min(ms, (ulong)long.MaxValue));
}
