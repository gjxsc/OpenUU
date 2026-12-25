using System.Text.Json;
using System.Text.Json.Serialization;

namespace OpenUU.AgentMonitor.Collectors;

/// <summary>
/// Aggregates all 13 Windows read-only source adapters together with the sanitized Hook event spool,
/// emitting strict <c>AgentSnapshotInputJson</c> payloads accepted by Rust
/// <c>openuu_agent_send_projection_snapshot_json</c> (100% wire-compatible with macOS &amp; Windows observers).
/// </summary>
public sealed class AgentMonitorMultiSourceCollector
{
    private readonly string _streamId;
    private readonly string _hostAlias;
    private readonly string? _customConfigDir;
    private readonly List<IAgentMonitorSourceAdapter> _adapters;
    private readonly object _sync = new();

    private string? _lastSemanticDigest;
    private ulong _lastWatermark;
    private bool _forcedSnapshotRequested;

    public int VisibleTaskCount { get; private set; }

    public AgentMonitorMultiSourceCollector(
        string streamId,
        string? hostAlias = null,
        string? customConfigDir = null,
        List<IAgentMonitorSourceAdapter>? adapters = null
    )
    {
        _streamId = string.IsNullOrWhiteSpace(streamId) ? "win-host-projection" : streamId.Trim();
        _hostAlias = AgentMonitorAdapterSanitizer.SanitizeHostAlias(
            string.IsNullOrWhiteSpace(hostAlias) ? Environment.MachineName : hostAlias
        );
        _customConfigDir = customConfigDir;
        _adapters = adapters ?? CreateDefaultAdapters();
    }

    public static List<IAgentMonitorSourceAdapter> CreateDefaultAdapters() => new()
    {
        new WindowsCodexSourceAdapter(),
        new WindowsOrcaSourceAdapter(),
        new WindowsClaudeCodeSourceAdapter(),
        new WindowsAntigravitySourceAdapter(),
        new WindowsZCodeSourceAdapter(),
        new WindowsMiniMaxCodeSourceAdapter(),
        new WindowsKimiCodeSourceAdapter(),
        new WindowsCursorSourceAdapter(),
        new WindowsDshSourceAdapter(),
        new WindowsWorkBuddySourceAdapter(),
        new WindowsCodeBuddySourceAdapter(),
        new WindowsTraeSourceAdapter(),
        new WindowsT3CodeSourceAdapter()
    };

    public void RequestForcedSnapshot()
    {
        lock (_sync)
        {
            _forcedSnapshotRequested = true;
        }
    }

    public string? PollSnapshotJson(
        bool includeMetadata,
        bool allowToolDisplayTitles,
        bool hideSessionTitles
    )
    {
        var now = DateTimeOffset.UtcNow;
        ulong nowMs = (ulong)Math.Max(1, now.ToUnixTimeMilliseconds());
        var context = new AgentMonitorAdapterContext
        {
            Now = now,
            AllowToolDisplayTitles = includeMetadata && allowToolDisplayTitles,
            HideSessionTitles = hideSessionTitles,
            HostAlias = _hostAlias
        };

        var hookEvents = AgentMonitorHookSpool.ReadRecentEvents(nowMs, _customConfigDir);
        var sourcesByKind = new Dictionary<AgentMonitorSource, WireSourceHealth>();
        var recordsByKey = new Dictionary<string, WireTaskProjection>(StringComparer.Ordinal);

        foreach (var adapter in _adapters)
        {
            AgentMonitorAdapterOutput output;
            try
            {
                output = adapter.Collect(context);
            }
            catch
            {
                output = new AgentMonitorAdapterOutput
                {
                    Health = new AgentMonitorAdapterHealth
                    {
                        Source = adapter.Source,
                        Status = "degraded",
                        HostVersion = adapter.Source.DisplayName(),
                        Coverage = "metadata (read-only)",
                        Confidence = "unknown",
                        ObservedAtMs = nowMs,
                        Detail = "采集异常，已隔离不影响其它来源"
                    }
                };
            }

            var source = adapter.Source;
            var health = output.Health;
            var hints = new Dictionary<string, AgentMonitorSessionMetadataHint>(StringComparer.Ordinal);
            var bySession = new Dictionary<string, WireTaskProjection>(StringComparer.Ordinal);

            foreach (var rec in output.Records)
            {
                hints[rec.CanonicalSessionId] = new AgentMonitorSessionMetadataHint
                {
                    CanonicalSessionId = rec.CanonicalSessionId,
                    ProjectIdentity = rec.ProjectAlias,
                    ProjectLabel = rec.ProjectLabel,
                    TaskLabel = rec.TaskLabel,
                    ProjectAlias = rec.ProjectAlias,
                    SessionAlias = rec.SessionAlias,
                    TurnId = rec.TurnId,
                    TaskId = rec.TaskId
                };
                bySession[rec.CanonicalSessionId] = ToWireRecord(rec, includeMetadata, hideSessionTitles);
            }

            var srcHookEvents = hookEvents.Where(e => e.Source == source.WireValue()).ToList();
            if (srcHookEvents.Count > 0)
            {
                var hookRecords = AgentMonitorHookEventReducer.Reduce(source, srcHookEvents, hints, context);
                foreach (var rec in hookRecords)
                    bySession[rec.CanonicalSessionId] = ToWireRecord(rec, includeMetadata, hideSessionTitles);

                if (hookRecords.Count > 0)
                {
                    health = new AgentMonitorAdapterHealth
                    {
                        Source = source,
                        Status = "ok",
                        HostVersion = health.HostVersion,
                        Coverage = "Hook events and local metadata (read-only)",
                        Confidence = "reported",
                        ObservedAtMs = nowMs,
                        Detail = health.Detail
                    };
                }
            }

            foreach (var (sid, wire) in bySession)
                recordsByKey[$"{source.WireValue()}|{sid}"] = wire;

            sourcesByKind[source] = new WireSourceHealth
            {
                Source = source.WireValue(),
                Status = NormalizeHealthStatus(health.Status),
                HostVersion = AgentMonitorAdapterSanitizer.SanitizedLabel(health.HostVersion) ?? source.DisplayName(),
                Coverage = AgentMonitorAdapterSanitizer.SanitizedLabel(health.Coverage) ?? "metadata (read-only)",
                Confidence = NormalizeConfidence(health.Confidence),
                ObservedAtMs = health.ObservedAtMs > 0 ? health.ObservedAtMs : nowMs
            };
        }

        var orderedSources = AgentMonitorSourceExtensions.AllSources
            .Select(s => sourcesByKind.TryGetValue(s, out var h)
                ? h
                : new WireSourceHealth
                {
                    Source = s.WireValue(),
                    Status = "unknown",
                    HostVersion = s.DisplayName(),
                    Coverage = "metadata (read-only)",
                    Confidence = "unknown",
                    ObservedAtMs = nowMs
                })
            .ToList();

        var orderedRecords = recordsByKey.Values
            .OrderBy(r => PriorityRank(r.Phase))
            .ThenByDescending(r => r.UpdatedAtMs)
            .ThenBy(r => r.TaskId, StringComparer.Ordinal)
            .Take(256)
            .ToList();

        VisibleTaskCount = orderedRecords.Count;

        string semanticDigest = BuildSemanticDigest(orderedSources, orderedRecords);
        ulong watermark;
        lock (_sync)
        {
            if (!_forcedSnapshotRequested && _lastSemanticDigest == semanticDigest)
                return null;

            watermark = _lastWatermark == ulong.MaxValue
                ? ulong.MaxValue
                : Math.Max(_lastWatermark + 1, nowMs);
            _lastWatermark = watermark;
            _lastSemanticDigest = semanticDigest;
            _forcedSnapshotRequested = false;
        }

        var snapshot = new WireSnapshotPayload
        {
            StreamId = _streamId,
            Watermark = watermark,
            EarliestReplayable = 0,
            GeneratedAtMs = nowMs,
            Sources = orderedSources,
            Records = orderedRecords
        };

        return JsonSerializer.Serialize(snapshot);
    }

    private static WireTaskProjection ToWireRecord(
        AgentMonitorAdapterRecord rec,
        bool includeMetadata,
        bool hideSessionTitles
    ) => new()
    {
        TaskId = rec.TaskId,
        CanonicalSessionId = rec.CanonicalSessionId,
        TurnId = rec.TurnId,
        Source = rec.Source.WireValue(),
        HostAlias = AgentMonitorAdapterSanitizer.SanitizeHostAlias(rec.HostAlias),
        ProjectAlias = AgentMonitorAdapterSanitizer.SanitizedLabel(rec.ProjectAlias) ?? $"{rec.Source.DisplayName()} 项目",
        SessionAlias = AgentMonitorAdapterSanitizer.SanitizedLabel(rec.SessionAlias) ?? "会话",
        Phase = NormalizePhase(rec.Phase),
        WaitReason = NormalizeWaitReason(rec.WaitReason),
        Confidence = NormalizeConfidence(rec.Confidence),
        Coverage = AgentMonitorAdapterSanitizer.SanitizedLabel(rec.Coverage) ?? "metadata (read-only)",
        ObservedAtMs = rec.ObservedAtMs,
        UpdatedAtMs = rec.UpdatedAtMs,
        LastProgressAtMs = rec.LastProgressAtMs,
        Actionable = rec.Actionable,
        Stale = rec.Stale,
        ProjectLabel = includeMetadata ? (AgentMonitorAdapterSanitizer.SanitizedLabel(rec.ProjectLabel) ?? "") : "",
        TaskLabel = (includeMetadata && !hideSessionTitles) ? (AgentMonitorAdapterSanitizer.SanitizedLabel(rec.TaskLabel) ?? "") : ""
    };

    private static int PriorityRank(string phase) => phase switch
    {
        "waiting_approval" or "waiting_input" => 0,
        "running" => 1,
        "stopped_unconfirmed" => 2,
        _ => 3
    };

    private static string NormalizeHealthStatus(string raw) => raw.Trim().ToLowerInvariant() switch
    {
        "ok" or "degraded" or "offline" or "unsupported" or "unknown" => raw.Trim().ToLowerInvariant(),
        _ => "unknown"
    };

    private static string NormalizeConfidence(string raw) => raw.Trim().ToLowerInvariant() switch
    {
        "confirmed" or "reported" or "inferred" or "unknown" => raw.Trim().ToLowerInvariant(),
        _ => "unknown"
    };

    private static string NormalizePhase(string raw) => raw.Trim().ToLowerInvariant() switch
    {
        "loaded" or "running" or "waiting_approval" or "waiting_input" or "background"
            or "completed" or "failed" or "cancelled" or "limited" or "stopped_unconfirmed" or "unknown" => raw.Trim().ToLowerInvariant(),
        _ => "unknown"
    };

    private static string NormalizeWaitReason(string raw) => raw.Trim().ToLowerInvariant() switch
    {
        "approval" or "user_input" or "network" or "host_limitation" or "unknown" or "unspecified" => raw.Trim().ToLowerInvariant(),
        _ => "unspecified"
    };

    private static string BuildSemanticDigest(List<WireSourceHealth> sources, List<WireTaskProjection> records)
    {
        var sb = new System.Text.StringBuilder(1024);
        foreach (var s in sources)
            sb.Append(s.Source).Append('|').Append(s.Status).Append('|').Append(s.Coverage).Append(';');
        sb.Append("##");
        foreach (var r in records)
        {
            sb.Append(r.TaskId).Append('|').Append(r.TurnId).Append('|').Append(r.Phase)
              .Append('|').Append(r.UpdatedAtMs).Append('|').Append(r.ProjectLabel)
              .Append('|').Append(r.TaskLabel).Append('|').Append(r.Stale ? '1' : '0').Append(';');
        }
        return AgentMonitorAdapterSanitizer.HexDigest(sb.ToString(), 32);
    }

    // Strict DTOs matching crates/openuu-core/src/ffi.rs #[serde(deny_unknown_fields)]

    private sealed class WireSnapshotPayload
    {
        [JsonPropertyName("stream_id")]
        public string StreamId { get; init; } = "";

        [JsonPropertyName("watermark")]
        public ulong Watermark { get; init; }

        [JsonPropertyName("earliest_replayable")]
        public ulong EarliestReplayable { get; init; }

        [JsonPropertyName("generated_at_ms")]
        public ulong GeneratedAtMs { get; init; }

        [JsonPropertyName("sources")]
        public List<WireSourceHealth> Sources { get; init; } = new();

        [JsonPropertyName("records")]
        public List<WireTaskProjection> Records { get; init; } = new();
    }

    private sealed class WireSourceHealth
    {
        [JsonPropertyName("source")]
        public string Source { get; init; } = "";

        [JsonPropertyName("status")]
        public string Status { get; init; } = "unknown";

        [JsonPropertyName("host_version")]
        public string HostVersion { get; init; } = "";

        [JsonPropertyName("coverage")]
        public string Coverage { get; init; } = "";

        [JsonPropertyName("confidence")]
        public string Confidence { get; init; } = "unknown";

        [JsonPropertyName("observed_at_ms")]
        public ulong ObservedAtMs { get; init; }
    }

    private sealed class WireTaskProjection
    {
        [JsonPropertyName("task_id")]
        public string TaskId { get; init; } = "";

        [JsonPropertyName("canonical_session_id")]
        public string CanonicalSessionId { get; init; } = "";

        [JsonPropertyName("turn_id")]
        public string TurnId { get; init; } = "";

        [JsonPropertyName("source")]
        public string Source { get; init; } = "";

        [JsonPropertyName("host_alias")]
        public string HostAlias { get; init; } = "";

        [JsonPropertyName("project_alias")]
        public string ProjectAlias { get; init; } = "";

        [JsonPropertyName("session_alias")]
        public string SessionAlias { get; init; } = "";

        [JsonPropertyName("phase")]
        public string Phase { get; init; } = "unknown";

        [JsonPropertyName("wait_reason")]
        public string WaitReason { get; init; } = "unspecified";

        [JsonPropertyName("confidence")]
        public string Confidence { get; init; } = "unknown";

        [JsonPropertyName("coverage")]
        public string Coverage { get; init; } = "";

        [JsonPropertyName("observed_at_ms")]
        public ulong ObservedAtMs { get; init; }

        [JsonPropertyName("updated_at_ms")]
        public ulong UpdatedAtMs { get; init; }

        [JsonPropertyName("last_progress_at_ms")]
        public ulong LastProgressAtMs { get; init; }

        [JsonPropertyName("actionable")]
        public bool Actionable { get; init; }

        [JsonPropertyName("stale")]
        public bool Stale { get; init; }

        [JsonPropertyName("project_label")]
        public string ProjectLabel { get; init; } = "";

        [JsonPropertyName("task_label")]
        public string TaskLabel { get; init; } = "";
    }
}
