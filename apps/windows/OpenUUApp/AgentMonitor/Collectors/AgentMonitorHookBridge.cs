using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Threading;

namespace OpenUU.AgentMonitor.Collectors;

public sealed class AgentMonitorHookEvent
{
    [JsonPropertyName("source")]
    public string Source { get; init; } = "";

    [JsonPropertyName("event")]
    public string Event { get; init; } = "";

    [JsonPropertyName("canonicalSessionID")]
    public string CanonicalSessionId { get; init; } = "";

    [JsonPropertyName("turnKey")]
    public string TurnKey { get; init; } = "";

    [JsonPropertyName("projectLabel")]
    public string? ProjectLabel { get; init; }

    [JsonPropertyName("status")]
    public string? Status { get; init; }

    [JsonPropertyName("reason")]
    public string? Reason { get; init; }

    [JsonPropertyName("notificationType")]
    public string? NotificationType { get; init; }

    [JsonPropertyName("taskKind")]
    public string? TaskKind { get; init; }

    [JsonPropertyName("observedAtMs")]
    public ulong ObservedAtMs { get; init; }
}

public sealed class AgentMonitorSessionMetadataHint
{
    public string CanonicalSessionId { get; init; } = "";
    public string ProjectIdentity { get; init; } = "";
    public string? ProjectLabel { get; init; }
    public string? TaskLabel { get; init; }
    public string? ProjectAlias { get; init; }
    public string? SessionAlias { get; init; }
    public string? TurnId { get; init; }
    public string? TaskId { get; init; }
}

/// <summary>
/// Headless CLI handler for <c>OpenUU.exe --agent-monitor-hook &lt;source&gt;</c> and
/// cross-process JSONL event spool (<c>%APPDATA%\openuu\agent-monitor\hook-events.jsonl</c>).
/// Strictly extracts only whitelisted lifecycle fields from stdin JSON; never stores prompts,
/// assistant responses, tool arguments, or credentials.
/// </summary>
public static class AgentMonitorHookSpool
{
    private const string SpoolMutexName = @"Local\OpenUU.AgentMonitor.HookSpool.v1";
    private const int MaxStdinBytes = 128 * 1024;
    private const int MaxSpoolLines = 2048;
    private const ulong RetentionMs = 3_600_000;

    public static string GetSpoolPath(string? customConfigDir = null)
        => Path.Combine(AgentMonitorNoteStore.GetBaseDir(customConfigDir), "hook-events.jsonl");

    /// <summary>
    /// Invoked early from <see cref="OpenUU.App.Program.Main"/> when launched with
    /// <c>--agent-monitor-hook &lt;source&gt;</c>. Exits quickly with code 0 without loading WPF.
    /// </summary>
    public static int RunHookCli(string[] args)
    {
        try
        {
            string? sourceRaw = null;
            for (int i = 0; i < args.Length; i++)
            {
                if (string.Equals(args[i], "--agent-monitor-hook", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    sourceRaw = args[i + 1];
                    break;
                }
            }

            var source = AgentMonitorSourceExtensions.ParseWire(sourceRaw);
            if (source == null) return 0;

            byte[] inputBytes = ReadBoundedStdin(MaxStdinBytes);
            if (inputBytes.Length == 0) return 0;

            var ev = ParseWhitelistedEvent(source.Value, inputBytes, (ulong)Math.Max(1, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()));
            if (ev != null)
                Append(ev);
        }
        catch
        {
            // Hook commands must never break or block the coding agent.
        }
        return 0;
    }

    public static void Append(AgentMonitorHookEvent ev, string? customConfigDir = null)
    {
        string path = GetSpoolPath(customConfigDir);
        WithSpoolLock(() =>
        {
            try
            {
                string? dir = Path.GetDirectoryName(path);
                if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
                string line = JsonSerializer.Serialize(ev) + "\n";
                File.AppendAllText(path, line, Encoding.UTF8);

                var info = new FileInfo(path);
                if (info.Length > 512 * 1024)
                    CompactSpoolUnlocked(path, (ulong)Math.Max(1, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()));
            }
            catch
            {
            }
        });
    }

    public static List<AgentMonitorHookEvent> ReadRecentEvents(ulong nowMs, string? customConfigDir = null)
    {
        string path = GetSpoolPath(customConfigDir);
        var result = new List<AgentMonitorHookEvent>();
        if (!File.Exists(path)) return result;

        WithSpoolLock(() =>
        {
            try
            {
                if (!File.Exists(path)) return;
                var lines = File.ReadAllLines(path, Encoding.UTF8);
                int start = Math.Max(0, lines.Length - MaxSpoolLines);
                for (int i = start; i < lines.Length; i++)
                {
                    string line = lines[i];
                    if (string.IsNullOrWhiteSpace(line)) continue;
                    try
                    {
                        var ev = JsonSerializer.Deserialize<AgentMonitorHookEvent>(line);
                        if (ev != null && AgentMonitorAdapterSanitizer.AgeMs(ev.ObservedAtMs, nowMs) <= RetentionMs)
                            result.Add(ev);
                    }
                    catch
                    {
                    }
                }
            }
            catch
            {
            }
        });
        return result;
    }

    private static void CompactSpoolUnlocked(string path, ulong nowMs)
    {
        try
        {
            var lines = File.ReadAllLines(path, Encoding.UTF8);
            var kept = new List<string>(Math.Min(lines.Length, MaxSpoolLines));
            int start = Math.Max(0, lines.Length - MaxSpoolLines);
            for (int i = start; i < lines.Length; i++)
            {
                try
                {
                    var ev = JsonSerializer.Deserialize<AgentMonitorHookEvent>(lines[i]);
                    if (ev != null && AgentMonitorAdapterSanitizer.AgeMs(ev.ObservedAtMs, nowMs) <= RetentionMs)
                        kept.Add(lines[i]);
                }
                catch
                {
                }
            }
            string tmp = path + ".tmp";
            File.WriteAllLines(tmp, kept, Encoding.UTF8);
            File.Move(tmp, path, overwrite: true);
        }
        catch
        {
        }
    }

    private static void WithSpoolLock(Action action)
    {
        Mutex? mutex = null;
        bool acquired = false;
        try
        {
            mutex = new Mutex(false, SpoolMutexName);
            try { acquired = mutex.WaitOne(250); }
            catch (AbandonedMutexException) { acquired = true; }
            if (acquired) action();
        }
        catch
        {
            action();
        }
        finally
        {
            if (acquired && mutex != null)
            {
                try { mutex.ReleaseMutex(); } catch { }
            }
            mutex?.Dispose();
        }
    }

    private static byte[] ReadBoundedStdin(int maxBytes)
    {
        try
        {
            using var stdin = Console.OpenStandardInput();
            using var ms = new MemoryStream();
            var buf = new byte[4096];
            int total = 0;
            while (total < maxBytes)
            {
                int read = stdin.Read(buf, 0, Math.Min(buf.Length, maxBytes - total));
                if (read <= 0) break;
                ms.Write(buf, 0, read);
                total += read;
            }
            return ms.ToArray();
        }
        catch
        {
            return Array.Empty<byte>();
        }
    }

    public static AgentMonitorHookEvent? ParseWhitelistedEvent(AgentMonitorSource source, byte[] jsonBytes, ulong nowMs)
    {
        try
        {
            using var doc = JsonDocument.Parse(jsonBytes, new JsonDocumentOptions { MaxDepth = 32 });
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;

            string evName = FirstString(root, "hook_event_name", "hookEventName", "event", "hook_event");
            if (string.IsNullOrWhiteSpace(evName)) return null;

            string rawSession = FirstString(root, "session_id", "sessionId", "conversation_id", "conversationId");
            if (string.IsNullOrWhiteSpace(rawSession)) rawSession = "default";

            string rawTurn = FirstString(root, "turn_id", "turnId", "generation_id");
            string cwd = FirstString(root, "cwd");
            if (string.IsNullOrEmpty(cwd))
                cwd = FirstArrayString(root, "workspace_roots", "workspacePaths");

            string srcWire = source.WireValue();
            string canonicalSessionId = $"session:{AgentMonitorAdapterSanitizer.HexDigest($"{srcWire}|{rawSession}", 24)}";
            string turnKey = string.IsNullOrWhiteSpace(rawTurn)
                ? $"turn:{AgentMonitorAdapterSanitizer.HexDigest($"{srcWire}|{rawSession}|hook", 24)}"
                : $"turn:{AgentMonitorAdapterSanitizer.HexDigest($"{srcWire}|{rawSession}|{rawTurn}", 24)}";

            return new AgentMonitorHookEvent
            {
                Source = srcWire,
                Event = evName.Trim(),
                CanonicalSessionId = canonicalSessionId,
                TurnKey = turnKey,
                ProjectLabel = AgentMonitorAdapterSanitizer.ExtractPathBasename(cwd),
                Status = NullIfEmpty(FirstString(root, "status")),
                Reason = NullIfEmpty(FirstString(root, "reason")),
                NotificationType = NullIfEmpty(FirstString(root, "notification_type", "notificationType")),
                TaskKind = NullIfEmpty(FirstString(root, "task_kind", "taskKind", "kind")),
                ObservedAtMs = nowMs
            };
        }
        catch
        {
            return null;
        }
    }

    private static string FirstString(JsonElement obj, params string[] keys)
    {
        foreach (string key in keys)
        {
            if (obj.TryGetProperty(key, out var val) && val.ValueKind == JsonValueKind.String)
            {
                string? s = val.GetString();
                if (!string.IsNullOrWhiteSpace(s)) return s.Trim();
            }
        }
        return "";
    }

    private static string FirstArrayString(JsonElement obj, params string[] keys)
    {
        foreach (string key in keys)
        {
            if (obj.TryGetProperty(key, out var val) && val.ValueKind == JsonValueKind.Array && val.GetArrayLength() > 0)
            {
                var first = val[0];
                if (first.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(first.GetString()))
                    return first.GetString()!.Trim();
            }
        }
        return "";
    }

    private static string? NullIfEmpty(string s) => string.IsNullOrWhiteSpace(s) ? null : s;
}

/// <summary>
/// Reduces raw sanitized Hook events per source into <see cref="AgentMonitorAdapterRecord"/>s
/// (100% parity with macOS <c>AgentMonitorHookEventReducer</c>).
/// </summary>
public static class AgentMonitorHookEventReducer
{
    private const ulong ActiveStaleAfterMs = 600_000;
    private const ulong TerminalRetentionMs = 3_600_000;

    public static List<AgentMonitorAdapterRecord> Reduce(
        AgentMonitorSource source,
        IEnumerable<AgentMonitorHookEvent> events,
        Dictionary<string, AgentMonitorSessionMetadataHint> metadataBySession,
        AgentMonitorAdapterContext context
    )
    {
        string srcWire = source.WireValue();
        var grouped = new Dictionary<string, List<(AgentMonitorHookEvent Event, int Index)>>(StringComparer.Ordinal);
        int idx = 0;
        foreach (var ev in events)
        {
            idx++;
            if (!string.Equals(ev.Source, srcWire, StringComparison.Ordinal)) continue;
            if (!IsSafeToken(ev.CanonicalSessionId)) continue;
            if (!grouped.TryGetValue(ev.CanonicalSessionId, out var bucket))
            {
                bucket = new List<(AgentMonitorHookEvent, int)>();
                grouped[ev.CanonicalSessionId] = bucket;
            }
            bucket.Add((ev, idx));
        }

        var records = new List<AgentMonitorAdapterRecord>();
        foreach (var (sessionId, sessionEvents) in grouped)
        {
            sessionEvents.Sort((a, b) =>
            {
                int cmp = a.Event.ObservedAtMs.CompareTo(b.Event.ObservedAtMs);
                return cmp != 0 ? cmp : a.Index.CompareTo(b.Index);
            });

            string? latestPhase = null;
            ulong latestObservedMs = 0;
            ulong? latestHeartbeatMs = null;

            foreach (var (ev, _) in sessionEvents)
            {
                string canonical = CanonicalEventName(ev.Event);
                string? mapped = MapPhase(source, ev);
                if (mapped != null)
                {
                    latestPhase = mapped;
                    latestObservedMs = ev.ObservedAtMs;
                }
                else if (canonical == "sessionheartbeat")
                {
                    latestHeartbeatMs = ev.ObservedAtMs;
                }
            }
            if (latestPhase == null) continue;

            string phase = latestPhase;
            ulong progressAtMs = latestObservedMs;
            if (latestHeartbeatMs.HasValue && IsActiveState(phase) && latestHeartbeatMs.Value >= latestObservedMs)
                progressAtMs = latestHeartbeatMs.Value;

            ulong age = AgentMonitorAdapterSanitizer.AgeMs(progressAtMs, context.NowMs);
            if (age > TerminalRetentionMs) continue;

            bool stale = false;
            if (age > ActiveStaleAfterMs && IsActiveState(phase))
            {
                phase = "stopped_unconfirmed";
                stale = true;
            }

            metadataBySession.TryGetValue(sessionId, out var meta);
            string? projectLabel = meta != null
                ? AgentMonitorAdapterSanitizer.SanitizedLabel(meta.ProjectLabel)
                : AgentMonitorAdapterSanitizer.SanitizedLabel(
                    sessionEvents.Select(x => x.Event.ProjectLabel).LastOrDefault(l => !string.IsNullOrWhiteSpace(l)));
            string projectIdentity = meta?.ProjectIdentity ?? projectLabel ?? sessionId;
            string? taskLabel = (meta != null && !context.HideSessionTitles)
                ? AgentMonitorAdapterSanitizer.SanitizedLabel(meta.TaskLabel)
                : null;
            string turnKey = sessionEvents.Select(x => x.Event.TurnKey).LastOrDefault(IsSafeToken) ?? "hook";

            records.Add(new AgentMonitorAdapterRecord(
                source: source,
                hostAlias: context.HostAlias,
                sessionRawId: sessionId,
                turnRawId: turnKey,
                projectIdentity: projectIdentity,
                projectLabel: projectLabel,
                taskLabel: taskLabel,
                phase: phase,
                confidence: stale ? "inferred" : "reported",
                coverage: "Hook events (read-only)",
                updatedAtMs: progressAtMs,
                lastProgressAtMs: progressAtMs,
                nowMs: context.NowMs,
                stale: stale,
                overrideCanonicalSessionId: sessionId,
                overrideTurnId: (meta?.TurnId != null && IsSafeToken(meta.TurnId)) ? meta.TurnId : (IsSafeToken(turnKey) ? turnKey : null),
                overrideTaskId: (meta?.TaskId != null && IsSafeToken(meta.TaskId)) ? meta.TaskId : null,
                overrideProjectAlias: meta?.ProjectAlias,
                overrideSessionAlias: meta?.SessionAlias
            ));
        }

        records.Sort((a, b) =>
        {
            int cmp = b.UpdatedAtMs.CompareTo(a.UpdatedAtMs);
            return cmp != 0 ? cmp : string.Compare(a.CanonicalSessionId, b.CanonicalSessionId, StringComparison.Ordinal);
        });
        return records;
    }

    public static bool IsSafeToken(string? value)
    {
        if (string.IsNullOrEmpty(value) || Encoding.UTF8.GetByteCount(value) > 128) return false;
        foreach (char c in value)
        {
            bool ok = (c >= '0' && c <= '9')
                || (c >= 'A' && c <= 'Z')
                || (c >= 'a' && c <= 'z')
                || c is '-' or '_' or '.' or ':' or '@' or '#' or '|';
            if (!ok) return false;
        }
        return true;
    }

    private static string? MapPhase(AgentMonitorSource source, AgentMonitorHookEvent ev)
    {
        string name = CanonicalEventName(ev.Event);
        string status = (ev.Status ?? "").Trim().ToLowerInvariant();
        string reason = (ev.Reason ?? "").Trim().ToLowerInvariant();
        string notif = (ev.NotificationType ?? "").Trim().ToLowerInvariant();
        string taskKind = (ev.TaskKind ?? "").Trim().ToLowerInvariant();

        switch (name)
        {
            case "sessionstart":
                return "loaded";
            case "userpromptsubmit":
            case "beforesubmitprompt":
            case "turnstarted":
            case "preinvocation":
                return "running";
            case "permissionrequest":
                return "waiting_approval";
            case "permissionresult":
                return status is "approved" or "allowed" ? "running" : null;
            case "taskstarted":
                return taskKind == "question" ? "waiting_input" : null;
            case "stop":
                if (source == AgentMonitorSource.Cursor)
                {
                    return status switch
                    {
                        "completed" => "completed",
                        "aborted" => "cancelled",
                        "error" => "failed",
                        _ => "stopped_unconfirmed"
                    };
                }
                if (source == AgentMonitorSource.CodeBuddy)
                {
                    return status switch
                    {
                        "aborted" or "cancelled" or "canceled" => "cancelled",
                        "error" or "failed" => "failed",
                        "limited" => "limited",
                        _ => "stopped_unconfirmed"
                    };
                }
                return status switch
                {
                    "aborted" => "cancelled",
                    "error" => "failed",
                    _ => "completed"
                };
            case "stopfailure":
                string cat = string.IsNullOrEmpty(status) ? reason : status;
                return cat switch
                {
                    "limited" or "max_tokens" or "max-tokens" or "rate_limit" or "quota" => "limited",
                    "aborted" or "cancelled" or "canceled" or "interrupted" => "cancelled",
                    _ => "failed"
                };
            case "interrupt":
                return "cancelled";
            case "notification":
                if (source != AgentMonitorSource.Trae) return null;
                return notif switch
                {
                    "permission_prompt" => "waiting_approval",
                    "ask_user_question" or "document_review" or "browser_interaction" => "waiting_input",
                    "idle_prompt" => "completed",
                    _ => null
                };
            case "sessionend":
                if (source == AgentMonitorSource.CodeBuddy) return "stopped_unconfirmed";
                return reason switch
                {
                    "completed" or "exit" => "completed",
                    "aborted" => "cancelled",
                    "error" => "failed",
                    _ => "stopped_unconfirmed"
                };
            default:
                return null;
        }
    }

    private static string CanonicalEventName(string raw)
    {
        var sb = new StringBuilder(raw.Length);
        foreach (char c in raw)
            if (char.IsLetterOrDigit(c)) sb.Append(char.ToLowerInvariant(c));
        return sb.ToString();
    }

    private static bool IsActiveState(string phase)
        => phase is "running" or "waiting_approval" or "waiting_input" or "loaded";
}
