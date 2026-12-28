using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;

namespace OpenUU.AgentMonitor.Collectors;

/// <summary>
/// Codex read-only JSONL lifecycle collector for Windows (<c>%USERPROFILE%\.codex</c> or <c>CODEX_HOME</c>).
/// Reads only whitelisted lifecycle fields (<c>session_meta</c>, <c>task_started</c>, <c>task_complete</c>,
/// <c>turn_aborted</c>) and <c>session_index.jsonl</c> metadata; never reads prompt or assistant message text.
/// </summary>
public sealed class WindowsCodexSourceAdapter : IAgentMonitorSourceAdapter
{
    private const ulong ActiveStaleAfterMs = 1_800_000;
    private const ulong RetentionMs = 86_400_000;
    private const int MaxSessions = 64;

    public AgentMonitorSource Source => AgentMonitorSource.Codex;

    public AgentMonitorAdapterOutput Collect(AgentMonitorAdapterContext context)
    {
        string codexHome = context.GetEnv("CODEX_HOME")
            ?? Path.Combine(context.HomeDirectory, ".codex");
        string sessionsRoot = Path.Combine(codexHome, "sessions");
        if (!Directory.Exists(codexHome))
        {
            return Offline(context, "Codex JSONL", "未检测到 Codex 本地目录");
        }
        if (!Directory.Exists(sessionsRoot))
        {
            return new AgentMonitorAdapterOutput
            {
                Health = new AgentMonitorAdapterHealth
                {
                    Source = Source,
                    Status = "ok",
                    HostVersion = "Codex JSONL",
                    Coverage = "Codex JSONL lifecycle (read-only)",
                    Confidence = "reported",
                    ObservedAtMs = context.NowMs,
                    Detail = "已连接 Codex 本地目录，尚无会话日志"
                }
            };
        }

        var indexTitles = LoadSessionIndexTitles(Path.Combine(codexHome, "session_index.jsonl"));
        var files = EnumerateRecentJsonl(sessionsRoot, MaxSessions * 6);
        var records = new List<AgentMonitorAdapterRecord>();

        foreach (string file in files)
        {
            ulong mtimeMs = AgentMonitorAdapterSanitizer.FileLastWriteMs(file) ?? 0;
            if (mtimeMs == 0 || AgentMonitorAdapterSanitizer.AgeMs(mtimeMs, context.NowMs) > RetentionMs)
                continue;

            var parsed = InspectCodexSessionFile(file, mtimeMs, indexTitles, context);
            if (parsed != null) records.Add(parsed);
            if (records.Count >= MaxSessions) break;
        }

        return new AgentMonitorAdapterOutput
        {
            Health = new AgentMonitorAdapterHealth
            {
                Source = Source,
                Status = "ok",
                HostVersion = "Codex JSONL",
                Coverage = "Codex JSONL lifecycle (read-only)",
                Confidence = records.Count > 0 ? "reported" : "unknown",
                ObservedAtMs = context.NowMs,
                Detail = $"已读取 {records.Count} 条 Codex 会话元数据"
            },
            Records = records
        };
    }

    private AgentMonitorAdapterRecord? InspectCodexSessionFile(
        string path,
        ulong mtimeMs,
        Dictionary<string, string> indexTitles,
        AgentMonitorAdapterContext context
    )
    {
        try
        {
            string stem = Path.GetFileNameWithoutExtension(path);
            string sessionId = stem;
            string? cwd = null;
            bool isNonUserSession = false;
            string phase = "loaded";
            int turnCount = 0;
            string? lastTurnId = null;
            ulong updatedAtMs = mtimeMs;
            ulong lastProgressAtMs = mtimeMs;
            ulong latestActivityAtMs = 0;

            using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var reader = new StreamReader(fs, Encoding.UTF8);

            // Bounded scan: first 32KB for session_meta + last 256KB for recent lifecycle turns
            long len = fs.Length;
            int lineBudget = 4000;
            if (len > 300 * 1024)
            {
                ReadLinesBounded(reader, 200, line => ParseCodexLine(line, ref sessionId, ref cwd, ref isNonUserSession, ref phase, ref turnCount, ref lastTurnId, ref updatedAtMs, ref lastProgressAtMs, ref latestActivityAtMs));
                if (isNonUserSession) return null;
                fs.Seek(Math.Max(0, len - 256 * 1024), SeekOrigin.Begin);
                reader.DiscardBufferedData();
                _ = reader.ReadLine(); // align to next complete line
            }
            ReadLinesBounded(reader, lineBudget, line => ParseCodexLine(line, ref sessionId, ref cwd, ref isNonUserSession, ref phase, ref turnCount, ref lastTurnId, ref updatedAtMs, ref lastProgressAtMs, ref latestActivityAtMs));
            if (isNonUserSession) return null;

            if (phase == "running" && latestActivityAtMs > updatedAtMs)
            {
                updatedAtMs = Math.Min(latestActivityAtMs, context.NowMs);
                lastProgressAtMs = Math.Max(lastProgressAtMs, updatedAtMs);
            }

            bool stale = false;
            ulong age = AgentMonitorAdapterSanitizer.AgeMs(updatedAtMs, context.NowMs);
            if (age > ActiveStaleAfterMs && (phase == "running" || phase == "waiting_approval" || phase == "waiting_input" || phase == "loaded"))
            {
                phase = "stopped_unconfirmed";
                stale = true;
            }

            indexTitles.TryGetValue(sessionId, out string? indexTitle);
            string? projectLabel = AgentMonitorAdapterSanitizer.ProjectLabel(null, cwd, context.AllowToolDisplayTitles);
            string? taskLabel = AgentMonitorAdapterSanitizer.ToolSessionLabel(indexTitle, context.AllowToolDisplayTitles, context.HideSessionTitles);

            return new AgentMonitorAdapterRecord(
                source: Source,
                hostAlias: context.HostAlias,
                sessionRawId: sessionId,
                turnRawId: lastTurnId ?? $"t{Math.Max(1, turnCount)}",
                projectIdentity: cwd ?? projectLabel ?? sessionId,
                projectLabel: projectLabel,
                taskLabel: taskLabel,
                phase: phase,
                confidence: stale ? "inferred" : "reported",
                coverage: "Codex JSONL lifecycle (read-only)",
                updatedAtMs: updatedAtMs,
                lastProgressAtMs: lastProgressAtMs,
                nowMs: context.NowMs,
                stale: stale,
                turnNumber: Math.Max(1, turnCount)
            );
        }
        catch
        {
            return null;
        }
    }

    private static void ParseCodexLine(
        string line,
        ref string sessionId,
        ref string? cwd,
        ref bool isNonUserSession,
        ref string phase,
        ref int turnCount,
        ref string? lastTurnId,
        ref ulong updatedAtMs,
        ref ulong lastProgressAtMs,
        ref ulong latestActivityAtMs
    )
    {
        if (string.IsNullOrWhiteSpace(line)) return;
        ulong? prefixTs = TryExtractLineTimestampMs(line);
        if (prefixTs.HasValue && prefixTs.Value > latestActivityAtMs)
            latestActivityAtMs = prefixTs.Value;

        if (line.Length > 256 * 1024) return;
        if (!line.Contains("session_meta", StringComparison.Ordinal)
            && !line.Contains("task_started", StringComparison.Ordinal)
            && !line.Contains("task_complete", StringComparison.Ordinal)
            && !line.Contains("turn_aborted", StringComparison.Ordinal)
            && !line.Contains("exec_approval", StringComparison.Ordinal)
            && !line.Contains("apply_patch_approval", StringComparison.Ordinal))
        {
            return;
        }

        try
        {
            using var doc = JsonDocument.Parse(line);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return;

            ulong? lineTs = root.TryGetProperty("timestamp", out var tsEl) && tsEl.ValueKind == JsonValueKind.String
                ? AgentMonitorAdapterSanitizer.ParseTimestampMs(tsEl.GetString())
                : null;

            string rootType = GetStr(root, "type");
            if (rootType == "session_meta" && root.TryGetProperty("payload", out var meta) && meta.ValueKind == JsonValueKind.Object)
            {
                string id = GetStr(meta, "id");
                if (!string.IsNullOrEmpty(id)) sessionId = id;
                string c = GetStr(meta, "cwd");
                if (!string.IsNullOrEmpty(c)) cwd = c;
                if (IsNonUserSessionMeta(meta)) isNonUserSession = true;
                return;
            }

            if (root.TryGetProperty("payload", out var payload) && payload.ValueKind == JsonValueKind.Object)
            {
                string pType = GetStr(payload, "type");
                string tid = GetStr(payload, "turn_id");
                if (!string.IsNullOrEmpty(tid)) lastTurnId = tid;

                if (pType == "task_started")
                {
                    turnCount++;
                    phase = "running";
                    if (lineTs.HasValue) { updatedAtMs = lineTs.Value; lastProgressAtMs = lineTs.Value; }
                }
                else if (pType == "task_complete")
                {
                    if (turnCount == 0) turnCount = 1;
                    phase = "completed";
                    if (lineTs.HasValue) { updatedAtMs = lineTs.Value; lastProgressAtMs = lineTs.Value; }
                }
                else if (pType == "turn_aborted")
                {
                    if (turnCount == 0) turnCount = 1;
                    phase = "cancelled";
                    if (lineTs.HasValue) { updatedAtMs = lineTs.Value; lastProgressAtMs = lineTs.Value; }
                }
                else if (pType.Contains("approval", StringComparison.OrdinalIgnoreCase))
                {
                    phase = "waiting_approval";
                    if (lineTs.HasValue) updatedAtMs = lineTs.Value;
                }
            }
        }
        catch
        {
        }
    }

    private static Dictionary<string, string> LoadSessionIndexTitles(string path)
    {
        var map = new Dictionary<string, string>(StringComparer.Ordinal);
        byte[]? bytes = AgentMonitorAdapterSanitizer.ReadBoundedBytes(path, 2 * 1024 * 1024);
        if (bytes == null || bytes.Length == 0) return map;

        using var reader = new StreamReader(new MemoryStream(bytes), Encoding.UTF8);
        string? line;
        while ((line = reader.ReadLine()) != null)
        {
            if (string.IsNullOrWhiteSpace(line)) continue;
            try
            {
                using var doc = JsonDocument.Parse(line);
                var r = doc.RootElement;
                string id = GetStr(r, "id");
                string title = GetStr(r, "thread_name");
                if (string.IsNullOrEmpty(title)) title = GetStr(r, "title");
                if (!string.IsNullOrEmpty(id) && !string.IsNullOrEmpty(title))
                    map[id] = title;
            }
            catch
            {
            }
        }
        return map;
    }

    private static List<string> EnumerateRecentJsonl(string root, int maxCount)
    {
        var results = new List<(string Path, DateTime WriteUtc)>();
        try
        {
            foreach (string file in Directory.EnumerateFiles(root, "*.jsonl", SearchOption.AllDirectories))
            {
                try { results.Add((file, File.GetLastWriteTimeUtc(file))); }
                catch { }
                if (results.Count >= 512) break;
            }
        }
        catch
        {
        }
        return results
            .OrderByDescending(x => x.WriteUtc)
            .Take(maxCount)
            .Select(x => x.Path)
            .ToList();
    }

    private static void ReadLinesBounded(StreamReader reader, int maxLines, Action<string> onLine)
    {
        for (int i = 0; i < maxLines; i++)
        {
            string? line = reader.ReadLine();
            if (line == null) break;
            onLine(line);
        }
    }

    private static ulong? TryExtractLineTimestampMs(string line)
    {
        const string key = "\"timestamp\"";
        int searchLen = Math.Min(line.Length, 256);
        int idx = line.IndexOf(key, 0, searchLen, StringComparison.Ordinal);
        if (idx < 0) return null;
        int colon = line.IndexOf(':', idx + key.Length);
        if (colon < 0 || colon >= searchLen) return null;
        int openQuote = line.IndexOf('"', colon + 1);
        if (openQuote < 0 || openQuote >= searchLen) return null;
        int closeQuote = line.IndexOf('"', openQuote + 1);
        if (closeQuote < 0 || closeQuote - openQuote > 48) return null;
        return AgentMonitorAdapterSanitizer.ParseTimestampMs(line.Substring(openQuote + 1, closeQuote - openQuote - 1));
    }

    private static bool IsNonUserSessionMeta(JsonElement meta)
    {
        string parentId = GetStr(meta, "parent_thread_id");
        if (!string.IsNullOrWhiteSpace(parentId)) return true;

        string threadSource = GetStr(meta, "thread_source").Trim().ToLowerInvariant().Replace('-', '_');
        if (!string.IsNullOrEmpty(threadSource)
            && (threadSource == "guardian_review"
                || threadSource == "subagent"
                || threadSource == "subagent_child"
                || threadSource == "review"
                || threadSource == "compact"
                || threadSource == "memory_consolidation"
                || threadSource.Contains("guardian", StringComparison.Ordinal)
                || threadSource.Contains("subagent", StringComparison.Ordinal)))
        {
            return true;
        }

        if (meta.TryGetProperty("source", out var sourceEl))
        {
            if (sourceEl.ValueKind == JsonValueKind.Object && sourceEl.TryGetProperty("subagent", out _))
                return true;
            if (sourceEl.ValueKind == JsonValueKind.String)
            {
                string src = (sourceEl.GetString() ?? "").ToLowerInvariant();
                if (src.Contains("subagent", StringComparison.Ordinal) || src.Contains("guardian", StringComparison.Ordinal))
                    return true;
            }
        }
        return false;
    }

    private static string GetStr(JsonElement el, string prop)
        => el.TryGetProperty(prop, out var v) && v.ValueKind == JsonValueKind.String ? (v.GetString() ?? "") : "";

    private AgentMonitorAdapterOutput Offline(AgentMonitorAdapterContext context, string version, string detail) => new()
    {
        Health = new AgentMonitorAdapterHealth
        {
            Source = Source,
            Status = "offline",
            HostVersion = version,
            Coverage = "Codex JSONL lifecycle (read-only)",
            Confidence = "unknown",
            ObservedAtMs = context.NowMs,
            Detail = detail
        }
    };
}

/// <summary>
/// Claude Code read-only metadata collector (<c>%USERPROFILE%\.claude\projects\**\*.jsonl</c>).
/// Reads only top-level session metadata (<c>sessionId</c>, <c>cwd</c>, <c>timestamp</c>, <c>type</c>);
/// never reads message prompt/response content.
/// </summary>
public sealed class WindowsClaudeCodeSourceAdapter : IAgentMonitorSourceAdapter
{
    private const ulong RetentionMs = 86_400_000;
    private const ulong RunningFreshMs = 45_000;
    private const int MaxSessions = 48;

    public AgentMonitorSource Source => AgentMonitorSource.ClaudeCode;

    public AgentMonitorAdapterOutput Collect(AgentMonitorAdapterContext context)
    {
        string home = context.GetEnv("CLAUDE_CONFIG_DIR")
            ?? Path.Combine(context.HomeDirectory, ".claude");
        string projectsRoot = Path.Combine(home, "projects");
        if (!Directory.Exists(home))
        {
            return new AgentMonitorAdapterOutput
            {
                Health = new AgentMonitorAdapterHealth
                {
                    Source = Source,
                    Status = "offline",
                    HostVersion = "Claude Code",
                    Coverage = "JSONL metadata (read-only)",
                    Confidence = "unknown",
                    ObservedAtMs = context.NowMs,
                    Detail = "未检测到 Claude Code 本地目录"
                }
            };
        }

        var files = new List<(string Path, DateTime WriteUtc)>();
        if (Directory.Exists(projectsRoot))
        {
            try
            {
                foreach (string f in Directory.EnumerateFiles(projectsRoot, "*.jsonl", SearchOption.AllDirectories))
                {
                    try { files.Add((f, File.GetLastWriteTimeUtc(f))); }
                    catch { }
                    if (files.Count >= 256) break;
                }
            }
            catch
            {
            }
        }

        var records = new List<AgentMonitorAdapterRecord>();
        foreach (var (file, writeUtc) in files.OrderByDescending(x => x.WriteUtc).Take(MaxSessions))
        {
            ulong mtimeMs = (ulong)Math.Max(1, new DateTimeOffset(writeUtc, TimeSpan.Zero).ToUnixTimeMilliseconds());
            if (AgentMonitorAdapterSanitizer.AgeMs(mtimeMs, context.NowMs) > RetentionMs) continue;

            string sessionId = Path.GetFileNameWithoutExtension(file);
            string? cwd = null;
            string? slug = null;

            byte[]? head = AgentMonitorAdapterSanitizer.ReadBoundedBytes(file, 32 * 1024);
            if (head != null && head.Length > 0)
            {
                using var reader = new StreamReader(new MemoryStream(head), Encoding.UTF8);
                for (int i = 0; i < 12; i++)
                {
                    string? line = reader.ReadLine();
                    if (line == null) break;
                    try
                    {
                        using var doc = JsonDocument.Parse(line);
                        var r = doc.RootElement;
                        if (r.TryGetProperty("sessionId", out var sid) && sid.ValueKind == JsonValueKind.String && !string.IsNullOrEmpty(sid.GetString()))
                            sessionId = sid.GetString()!;
                        if (r.TryGetProperty("cwd", out var cwdEl) && cwdEl.ValueKind == JsonValueKind.String && !string.IsNullOrEmpty(cwdEl.GetString()))
                            cwd = cwdEl.GetString();
                        if (r.TryGetProperty("slug", out var slugEl) && slugEl.ValueKind == JsonValueKind.String && !string.IsNullOrEmpty(slugEl.GetString()))
                            slug = slugEl.GetString();
                        if (!string.IsNullOrEmpty(cwd)) break;
                    }
                    catch
                    {
                    }
                }
            }

            ulong age = AgentMonitorAdapterSanitizer.AgeMs(mtimeMs, context.NowMs);
            string phase = age <= RunningFreshMs ? "running" : "completed";
            string? projLabel = AgentMonitorAdapterSanitizer.ProjectLabel(null, cwd, context.AllowToolDisplayTitles);
            string? taskLabel = AgentMonitorAdapterSanitizer.ToolSessionLabel(slug, context.AllowToolDisplayTitles, context.HideSessionTitles);

            records.Add(new AgentMonitorAdapterRecord(
                source: Source,
                hostAlias: context.HostAlias,
                sessionRawId: sessionId,
                turnRawId: "latest",
                projectIdentity: cwd ?? Path.GetDirectoryName(file) ?? sessionId,
                projectLabel: projLabel,
                taskLabel: taskLabel,
                phase: phase,
                confidence: "inferred",
                coverage: "JSONL metadata (read-only)",
                updatedAtMs: mtimeMs,
                lastProgressAtMs: mtimeMs,
                nowMs: context.NowMs
            ));
        }

        return new AgentMonitorAdapterOutput
        {
            Health = new AgentMonitorAdapterHealth
            {
                Source = Source,
                Status = "ok",
                HostVersion = "Claude Code",
                Coverage = "JSONL metadata (read-only)",
                Confidence = records.Count > 0 ? "inferred" : "unknown",
                ObservedAtMs = context.NowMs,
                Detail = "Claude Code 本地 JSONL 元数据只读采集"
            },
            Records = records
        };
    }
}

/// <summary>
/// Orca read-only CLI collector (<c>orca list --json</c>) with bounded timeout and hidden console window.
/// </summary>
public sealed class WindowsOrcaSourceAdapter : IAgentMonitorSourceAdapter
{
    public AgentMonitorSource Source => AgentMonitorSource.Orca;

    public AgentMonitorAdapterOutput Collect(AgentMonitorAdapterContext context)
    {
        string? exe = ResolveOrcaExecutable(context);
        if (string.IsNullOrEmpty(exe))
        {
            return new AgentMonitorAdapterOutput
            {
                Health = new AgentMonitorAdapterHealth
                {
                    Source = Source,
                    Status = "offline",
                    HostVersion = "Orca",
                    Coverage = "CLI status (read-only)",
                    Confidence = "unknown",
                    ObservedAtMs = context.NowMs,
                    Detail = "未检测到 Orca CLI"
                }
            };
        }

        string? stdout = RunReadOnlyCli(exe!, "list --json", timeoutMs: 1500);
        if (string.IsNullOrWhiteSpace(stdout))
        {
            return new AgentMonitorAdapterOutput
            {
                Health = new AgentMonitorAdapterHealth
                {
                    Source = Source,
                    Status = "degraded",
                    HostVersion = "Orca",
                    Coverage = "CLI status (read-only)",
                    Confidence = "unknown",
                    ObservedAtMs = context.NowMs,
                    Detail = "Orca CLI 无响应或未运行"
                }
            };
        }

        var records = new List<AgentMonitorAdapterRecord>();
        try
        {
            using var doc = JsonDocument.Parse(stdout);
            JsonElement arr = default;
            if (doc.RootElement.ValueKind == JsonValueKind.Array)
                arr = doc.RootElement;
            else if (doc.RootElement.TryGetProperty("result", out var res) && res.TryGetProperty("agents", out var ag) && ag.ValueKind == JsonValueKind.Array)
                arr = ag;
            else if (doc.RootElement.TryGetProperty("agents", out var ag2) && ag2.ValueKind == JsonValueKind.Array)
                arr = ag2;

            if (arr.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in arr.EnumerateArray())
                {
                    string id = GetStr(item, "id");
                    if (string.IsNullOrEmpty(id)) id = GetStr(item, "session_id");
                    if (string.IsNullOrEmpty(id)) continue;

                    string rawState = GetStr(item, "state");
                    if (string.IsNullOrEmpty(rawState)) rawState = GetStr(item, "status");
                    string phase = MapOrcaPhase(rawState);

                    string repo = GetStr(item, "repo");
                    string worktree = GetStr(item, "worktree");
                    string title = GetStr(item, "title");
                    if (string.IsNullOrEmpty(title)) title = GetStr(item, "branch");

                    ulong updatedMs = ParseOptTimestamp(item, "updated_at", "updatedAt") ?? context.NowMs;
                    string? projLabel = AgentMonitorAdapterSanitizer.ProjectLabel(repo, worktree, context.AllowToolDisplayTitles);
                    string? taskLabel = AgentMonitorAdapterSanitizer.ToolSessionLabel(title, context.AllowToolDisplayTitles, context.HideSessionTitles);

                    records.Add(new AgentMonitorAdapterRecord(
                        source: Source,
                        hostAlias: context.HostAlias,
                        sessionRawId: id,
                        turnRawId: "orca-latest",
                        projectIdentity: !string.IsNullOrEmpty(worktree) ? worktree : (!string.IsNullOrEmpty(repo) ? repo : id),
                        projectLabel: projLabel,
                        taskLabel: taskLabel,
                        phase: phase,
                        confidence: "reported",
                        coverage: "CLI status (read-only)",
                        updatedAtMs: updatedMs,
                        lastProgressAtMs: updatedMs,
                        nowMs: context.NowMs
                    ));
                    if (records.Count >= 64) break;
                }
            }
        }
        catch
        {
        }

        return new AgentMonitorAdapterOutput
        {
            Health = new AgentMonitorAdapterHealth
            {
                Source = Source,
                Status = "ok",
                HostVersion = "Orca",
                Coverage = "CLI status (read-only)",
                Confidence = records.Count > 0 ? "reported" : "unknown",
                ObservedAtMs = context.NowMs,
                Detail = "Orca 只读 CLI 状态采集"
            },
            Records = records
        };
    }

    private static string? ResolveOrcaExecutable(AgentMonitorAdapterContext context)
    {
        string? env = context.GetEnv("ORCA_CLI_PATH");
        if (!string.IsNullOrEmpty(env) && File.Exists(env)) return env;

        var candidates = new[]
        {
            Path.Combine(context.LocalAppDataDirectory, "Programs", "Orca", "resources", "bin", "orca.exe"),
            Path.Combine(context.LocalAppDataDirectory, "Programs", "Orca", "orca.exe"),
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Orca", "orca.exe"),
            Path.Combine(context.HomeDirectory, ".local", "bin", "orca.exe")
        };
        foreach (string c in candidates)
            if (File.Exists(c)) return c;

        string? pathEnv = Environment.GetEnvironmentVariable("PATH");
        if (!string.IsNullOrEmpty(pathEnv))
        {
            foreach (string dir in pathEnv.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
            {
                string trimmed = dir.Trim().Trim('"');
                foreach (string name in new[] { "orca.exe", "orca.cmd" })
                {
                    string full = Path.Combine(trimmed, name);
                    if (File.Exists(full)) return full;
                }
            }
        }
        return null;
    }

    private static string? RunReadOnlyCli(string exe, string args, int timeoutMs)
    {
        try
        {
            using var proc = new Process
            {
                StartInfo = new ProcessStartInfo
                {
                    FileName = exe,
                    Arguments = args,
                    UseShellExecute = false,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    CreateNoWindow = true,
                    StandardOutputEncoding = Encoding.UTF8
                }
            };
            if (!proc.Start()) return null;
            string output = proc.StandardOutput.ReadToEnd();
            if (!proc.WaitForExit(timeoutMs))
            {
                try { proc.Kill(entireProcessTree: true); } catch { }
                return null;
            }
            return proc.ExitCode == 0 ? output : null;
        }
        catch
        {
            return null;
        }
    }

    private static string MapOrcaPhase(string raw) => raw.Trim().ToLowerInvariant() switch
    {
        "running" or "working" or "active" or "busy" => "running",
        "waiting_approval" or "approval" or "permission" => "waiting_approval",
        "waiting_input" or "waiting" or "needs_input" or "idle_prompt" => "waiting_input",
        "completed" or "done" or "idle" or "finished" => "completed",
        "failed" or "error" => "failed",
        "cancelled" or "canceled" or "aborted" => "cancelled",
        _ => "loaded"
    };

    private static string GetStr(JsonElement el, string prop)
        => el.TryGetProperty(prop, out var v) && v.ValueKind == JsonValueKind.String ? (v.GetString() ?? "") : "";

    private static ulong? ParseOptTimestamp(JsonElement el, params string[] props)
    {
        foreach (string p in props)
        {
            if (!el.TryGetProperty(p, out var v)) continue;
            if (v.ValueKind == JsonValueKind.Number && v.TryGetDouble(out double d))
                return AgentMonitorAdapterSanitizer.NormalizeEpochMs(d);
            if (v.ValueKind == JsonValueKind.String)
                return AgentMonitorAdapterSanitizer.ParseTimestampMs(v.GetString());
        }
        return null;
    }
}

/// <summary>
/// Kimi Code read-only JSON adapter (<c>%USERPROFILE%\.kimi-code</c> or <c>KIMI_CODE_HOME</c>).
/// </summary>
public sealed class WindowsKimiCodeSourceAdapter : IAgentMonitorSourceAdapter
{
    private const ulong RetentionMs = 86_400_000;
    private const ulong ActiveStaleMs = 600_000;

    public AgentMonitorSource Source => AgentMonitorSource.KimiCode;

    public AgentMonitorAdapterOutput Collect(AgentMonitorAdapterContext context)
    {
        string home = context.GetEnv("KIMI_CODE_HOME")
            ?? Path.Combine(context.HomeDirectory, ".kimi-code");
        if (!Directory.Exists(home))
        {
            return new AgentMonitorAdapterOutput
            {
                Health = new AgentMonitorAdapterHealth
                {
                    Source = Source,
                    Status = "offline",
                    HostVersion = "Kimi Code",
                    Coverage = "JSON metadata (read-only)",
                    Confidence = "unknown",
                    ObservedAtMs = context.NowMs,
                    Detail = "未检测到 Kimi Code 本地目录"
                }
            };
        }

        string sessionsRoot = Path.Combine(home, "sessions");
        var records = new List<AgentMonitorAdapterRecord>();

        if (Directory.Exists(sessionsRoot))
        {
            var stateFiles = new List<(string Path, ulong Mtime)>();
            try
            {
                foreach (string dir in Directory.EnumerateDirectories(sessionsRoot))
                {
                    string stateFile = Path.Combine(dir, "state.json");
                    ulong? mt = AgentMonitorAdapterSanitizer.FileLastWriteMs(stateFile);
                    if (mt.HasValue) stateFiles.Add((stateFile, mt.Value));
                }
            }
            catch
            {
            }

            foreach (var (statePath, mtimeMs) in stateFiles.OrderByDescending(x => x.Mtime).Take(64))
            {
                if (AgentMonitorAdapterSanitizer.AgeMs(mtimeMs, context.NowMs) > RetentionMs) continue;
                byte[]? bytes = AgentMonitorAdapterSanitizer.ReadBoundedBytes(statePath, 256 * 1024);
                if (bytes == null || bytes.Length == 0) continue;

                try
                {
                    using var doc = JsonDocument.Parse(bytes);
                    var r = doc.RootElement;
                    string sid = GetStr(r, "session_id");
                    if (string.IsNullOrEmpty(sid)) sid = Path.GetFileName(Path.GetDirectoryName(statePath) ?? "") ?? "";
                    if (string.IsNullOrEmpty(sid)) continue;

                    string status = GetStr(r, "status").ToLowerInvariant();
                    string phase = status switch
                    {
                        "running" or "working" or "in_progress" => "running",
                        "waiting_approval" or "permission_required" => "waiting_approval",
                        "waiting_input" or "question" => "waiting_input",
                        "completed" or "done" or "idle" => "completed",
                        "failed" or "error" => "failed",
                        "cancelled" or "canceled" or "interrupted" => "cancelled",
                        _ => "loaded"
                    };

                    ulong updatedMs = ParseOptTs(r, "updated_at", "updated_at_ms") ?? mtimeMs;
                    bool stale = false;
                    if (AgentMonitorAdapterSanitizer.AgeMs(updatedMs, context.NowMs) > ActiveStaleMs
                        && (phase == "running" || phase == "waiting_approval" || phase == "waiting_input"))
                    {
                        phase = "stopped_unconfirmed";
                        stale = true;
                    }

                    string cwd = GetStr(r, "cwd");
                    if (string.IsNullOrEmpty(cwd)) cwd = GetStr(r, "work_dir");
                    string title = GetStr(r, "title");
                    string? projLabel = AgentMonitorAdapterSanitizer.ProjectLabel(null, cwd, context.AllowToolDisplayTitles);
                    string? taskLabel = AgentMonitorAdapterSanitizer.ToolSessionLabel(title, context.AllowToolDisplayTitles, context.HideSessionTitles);

                    records.Add(new AgentMonitorAdapterRecord(
                        source: Source,
                        hostAlias: context.HostAlias,
                        sessionRawId: sid,
                        turnRawId: "kimi-latest",
                        projectIdentity: !string.IsNullOrEmpty(cwd) ? cwd : sid,
                        projectLabel: projLabel,
                        taskLabel: taskLabel,
                        phase: phase,
                        confidence: stale ? "inferred" : "reported",
                        coverage: "JSON metadata (read-only)",
                        updatedAtMs: updatedMs,
                        lastProgressAtMs: updatedMs,
                        nowMs: context.NowMs,
                        stale: stale
                    ));
                }
                catch
                {
                }
            }
        }

        return new AgentMonitorAdapterOutput
        {
            Health = new AgentMonitorAdapterHealth
            {
                Source = Source,
                Status = "ok",
                HostVersion = "Kimi Code",
                Coverage = "JSON metadata (read-only)",
                Confidence = records.Count > 0 ? "reported" : "unknown",
                ObservedAtMs = context.NowMs,
                Detail = "Kimi Code 本地元数据只读采集"
            },
            Records = records
        };
    }

    private static string GetStr(JsonElement el, string prop)
        => el.TryGetProperty(prop, out var v) && v.ValueKind == JsonValueKind.String ? (v.GetString() ?? "") : "";

    private static ulong? ParseOptTs(JsonElement el, params string[] props)
    {
        foreach (string p in props)
        {
            if (!el.TryGetProperty(p, out var v)) continue;
            if (v.ValueKind == JsonValueKind.Number && v.TryGetDouble(out double d))
                return AgentMonitorAdapterSanitizer.NormalizeEpochMs(d);
            if (v.ValueKind == JsonValueKind.String)
                return AgentMonitorAdapterSanitizer.ParseTimestampMs(v.GetString());
        }
        return null;
    }
}

/// <summary>
/// CodeBuddy read-only JSONL header adapter (<c>%USERPROFILE%\.codebuddy</c> or <c>CODEBUDDY_CONFIG_DIR</c>).
/// </summary>
public sealed class WindowsCodeBuddySourceAdapter : IAgentMonitorSourceAdapter
{
    private const ulong RetentionMs = 86_400_000;

    public AgentMonitorSource Source => AgentMonitorSource.CodeBuddy;

    public AgentMonitorAdapterOutput Collect(AgentMonitorAdapterContext context)
    {
        string home = context.GetEnv("CODEBUDDY_CONFIG_DIR")
            ?? Path.Combine(context.HomeDirectory, ".codebuddy");
        if (!Directory.Exists(home))
        {
            return new AgentMonitorAdapterOutput
            {
                Health = new AgentMonitorAdapterHealth
                {
                    Source = Source,
                    Status = "offline",
                    HostVersion = "CodeBuddy",
                    Coverage = "JSONL metadata (read-only)",
                    Confidence = "unknown",
                    ObservedAtMs = context.NowMs,
                    Detail = "未检测到 CodeBuddy 本地目录"
                }
            };
        }

        string projectsRoot = Path.Combine(home, "projects");
        var files = new List<(string Path, ulong Mtime)>();
        if (Directory.Exists(projectsRoot))
        {
            try
            {
                foreach (string f in Directory.EnumerateFiles(projectsRoot, "*.jsonl", SearchOption.AllDirectories))
                {
                    ulong? mt = AgentMonitorAdapterSanitizer.FileLastWriteMs(f);
                    if (mt.HasValue) files.Add((f, mt.Value));
                    if (files.Count >= 256) break;
                }
            }
            catch
            {
            }
        }

        var records = new List<AgentMonitorAdapterRecord>();
        foreach (var (file, mtimeMs) in files.OrderByDescending(x => x.Mtime).Take(64))
        {
            if (AgentMonitorAdapterSanitizer.AgeMs(mtimeMs, context.NowMs) > RetentionMs) continue;
            string sessionId = Path.GetFileNameWithoutExtension(file);
            string? cwd = null;
            string? title = null;

            byte[]? head = AgentMonitorAdapterSanitizer.ReadBoundedBytes(file, 32 * 1024);
            if (head != null && head.Length > 0)
            {
                using var reader = new StreamReader(new MemoryStream(head), Encoding.UTF8);
                for (int i = 0; i < 8; i++)
                {
                    string? line = reader.ReadLine();
                    if (line == null) break;
                    try
                    {
                        using var doc = JsonDocument.Parse(line);
                        var r = doc.RootElement;
                        if (r.TryGetProperty("session_id", out var s1) && s1.ValueKind == JsonValueKind.String && !string.IsNullOrEmpty(s1.GetString()))
                            sessionId = s1.GetString()!;
                        else if (r.TryGetProperty("sessionId", out var s2) && s2.ValueKind == JsonValueKind.String && !string.IsNullOrEmpty(s2.GetString()))
                            sessionId = s2.GetString()!;
                        if (r.TryGetProperty("cwd", out var c) && c.ValueKind == JsonValueKind.String && !string.IsNullOrEmpty(c.GetString()))
                            cwd = c.GetString();
                        if (r.TryGetProperty("title", out var t) && t.ValueKind == JsonValueKind.String && !string.IsNullOrEmpty(t.GetString()))
                            title = t.GetString();
                    }
                    catch
                    {
                    }
                }
            }

            string? projLabel = AgentMonitorAdapterSanitizer.ProjectLabel(null, cwd, context.AllowToolDisplayTitles);
            string? taskLabel = AgentMonitorAdapterSanitizer.ToolSessionLabel(title, context.AllowToolDisplayTitles, context.HideSessionTitles);

            records.Add(new AgentMonitorAdapterRecord(
                source: Source,
                hostAlias: context.HostAlias,
                sessionRawId: sessionId,
                turnRawId: "cb-latest",
                projectIdentity: cwd ?? sessionId,
                projectLabel: projLabel,
                taskLabel: taskLabel,
                phase: "loaded",
                confidence: "inferred",
                coverage: "JSONL metadata (read-only)",
                updatedAtMs: mtimeMs,
                lastProgressAtMs: mtimeMs,
                nowMs: context.NowMs
            ));
        }

        return new AgentMonitorAdapterOutput
        {
            Health = new AgentMonitorAdapterHealth
            {
                Source = Source,
                Status = "ok",
                HostVersion = "CodeBuddy",
                Coverage = "JSONL metadata (read-only)",
                Confidence = records.Count > 0 ? "reported" : "unknown",
                ObservedAtMs = context.NowMs,
                Detail = "CodeBuddy 本地 JSONL 元数据只读采集"
            },
            Records = records
        };
    }
}

/// <summary>
/// DeepSeek Harness (DSH) v2 session projection cache adapter (<c>%USERPROFILE%\.dsh</c> or <c>DSH_HOME</c>).
/// </summary>
public sealed class WindowsDshSourceAdapter : IAgentMonitorSourceAdapter
{
    private const ulong RetentionMs = 86_400_000;
    private const ulong ActiveStaleMs = 600_000;

    public AgentMonitorSource Source => AgentMonitorSource.DeepSeekHarness;

    public AgentMonitorAdapterOutput Collect(AgentMonitorAdapterContext context)
    {
        string home = context.GetEnv("DSH_HOME")
            ?? Path.Combine(context.HomeDirectory, ".dsh");
        if (!Directory.Exists(home))
        {
            return new AgentMonitorAdapterOutput
            {
                Health = new AgentMonitorAdapterHealth
                {
                    Source = Source,
                    Status = "offline",
                    HostVersion = "DeepSeek Harness",
                    Coverage = "Projection cache (read-only)",
                    Confidence = "unknown",
                    ObservedAtMs = context.NowMs,
                    Detail = "未检测到 DeepSeek Harness 本地目录"
                }
            };
        }

        string cacheRoot = Path.Combine(home, "storages", "session_projcache", "sessions");
        var records = new List<AgentMonitorAdapterRecord>();

        if (Directory.Exists(cacheRoot))
        {
            var files = new List<(string Path, ulong Mtime)>();
            try
            {
                foreach (string f in Directory.EnumerateFiles(cacheRoot, "*.json", SearchOption.TopDirectoryOnly))
                {
                    ulong? mt = AgentMonitorAdapterSanitizer.FileLastWriteMs(f);
                    if (mt.HasValue) files.Add((f, mt.Value));
                }
            }
            catch
            {
            }

            foreach (var (file, mtimeMs) in files.OrderByDescending(x => x.Mtime).Take(64))
            {
                if (AgentMonitorAdapterSanitizer.AgeMs(mtimeMs, context.NowMs) > RetentionMs) continue;
                byte[]? bytes = AgentMonitorAdapterSanitizer.ReadBoundedBytes(file, 512 * 1024);
                if (bytes == null || bytes.Length == 0) continue;

                try
                {
                    using var doc = JsonDocument.Parse(bytes);
                    var r = doc.RootElement;
                    int? ver = GetInt(r, "ver") ?? GetInt(r, "version");
                    if (ver != 2) continue;

                    JsonElement rec = r.TryGetProperty("record", out var recEl) && recEl.ValueKind == JsonValueKind.Object ? recEl : r;
                    JsonElement ident = rec.TryGetProperty("identity", out var idEl) && idEl.ValueKind == JsonValueKind.Object ? idEl : rec;

                    string sid = GetStr(ident, "session_id");
                    if (string.IsNullOrEmpty(sid)) sid = GetStr(rec, "session_id");
                    if (string.IsNullOrEmpty(sid)) sid = Path.GetFileNameWithoutExtension(file);
                    if (string.IsNullOrEmpty(sid)) continue;

                    string cwd = GetStr(ident, "cwd");
                    if (string.IsNullOrEmpty(cwd)) cwd = GetStr(rec, "cwd");
                    string title = GetStr(rec, "title");
                    string rawStatus = GetStr(rec, "status").ToLowerInvariant();
                    string phase = rawStatus switch
                    {
                        "running" or "working" or "executing" => "running",
                        "waiting_approval" or "approval" => "waiting_approval",
                        "waiting_input" or "question" => "waiting_input",
                        "completed" or "done" or "idle" => "completed",
                        "failed" or "error" => "failed",
                        "cancelled" or "canceled" or "aborted" => "cancelled",
                        _ => "loaded"
                    };

                    ulong updatedMs = ParseOptTs(rec, "updated_at") ?? ParseOptTs(r, "updated_at") ?? mtimeMs;
                    bool stale = false;
                    if (AgentMonitorAdapterSanitizer.AgeMs(updatedMs, context.NowMs) > ActiveStaleMs
                        && (phase == "running" || phase == "waiting_approval" || phase == "waiting_input"))
                    {
                        phase = "stopped_unconfirmed";
                        stale = true;
                    }

                    string? projLabel = AgentMonitorAdapterSanitizer.ProjectLabel(null, cwd, context.AllowToolDisplayTitles);
                    string? taskLabel = AgentMonitorAdapterSanitizer.ToolSessionLabel(title, context.AllowToolDisplayTitles, context.HideSessionTitles);

                    records.Add(new AgentMonitorAdapterRecord(
                        source: Source,
                        hostAlias: context.HostAlias,
                        sessionRawId: sid,
                        turnRawId: "dsh-latest",
                        projectIdentity: !string.IsNullOrEmpty(cwd) ? cwd : sid,
                        projectLabel: projLabel,
                        taskLabel: taskLabel,
                        phase: phase,
                        confidence: stale ? "inferred" : "reported",
                        coverage: "Projection cache (read-only)",
                        updatedAtMs: updatedMs,
                        lastProgressAtMs: updatedMs,
                        nowMs: context.NowMs,
                        stale: stale
                    ));
                }
                catch
                {
                }
            }
        }

        return new AgentMonitorAdapterOutput
        {
            Health = new AgentMonitorAdapterHealth
            {
                Source = Source,
                Status = "ok",
                HostVersion = "DeepSeek Harness",
                Coverage = "Projection cache (read-only)",
                Confidence = records.Count > 0 ? "reported" : "unknown",
                ObservedAtMs = context.NowMs,
                Detail = "DeepSeek Harness 投影缓存只读采集"
            },
            Records = records
        };
    }

    private static string GetStr(JsonElement el, string prop)
        => el.TryGetProperty(prop, out var v) && v.ValueKind == JsonValueKind.String ? (v.GetString() ?? "") : "";

    private static int? GetInt(JsonElement el, string prop)
        => el.TryGetProperty(prop, out var v) && v.ValueKind == JsonValueKind.Number && v.TryGetInt32(out int i) ? i : null;

    private static ulong? ParseOptTs(JsonElement el, string prop)
    {
        if (!el.TryGetProperty(prop, out var v)) return null;
        if (v.ValueKind == JsonValueKind.Number && v.TryGetDouble(out double d))
            return AgentMonitorAdapterSanitizer.NormalizeEpochMs(d);
        if (v.ValueKind == JsonValueKind.String)
            return AgentMonitorAdapterSanitizer.ParseTimestampMs(v.GetString());
        return null;
    }
}

/// <summary>
/// TRAE read-only adapter (detects Windows installation &amp; hook config; live status supplied by Hook reducer).
/// </summary>
public sealed class WindowsTraeSourceAdapter : IAgentMonitorSourceAdapter
{
    public AgentMonitorSource Source => AgentMonitorSource.Trae;

    public AgentMonitorAdapterOutput Collect(AgentMonitorAdapterContext context)
    {
        bool hasHooks = File.Exists(Path.Combine(context.HomeDirectory, ".trae-cn", "hooks.json"))
            || File.Exists(Path.Combine(context.HomeDirectory, ".trae", "hooks.json"));
        bool hasApp = Directory.Exists(Path.Combine(context.AppDataDirectory, "TRAE"))
            || Directory.Exists(Path.Combine(context.AppDataDirectory, "TRAE CN"))
            || Directory.Exists(Path.Combine(context.LocalAppDataDirectory, "Programs", "TRAE"))
            || Directory.Exists(Path.Combine(context.LocalAppDataDirectory, "Programs", "TRAE CN"));

        string status = hasHooks ? "ok" : (hasApp ? "degraded" : "offline");
        string detail = hasHooks
            ? "TRAE Hook 配置已存在，实时状态由只读 Hook 驱动"
            : (hasApp ? "已检测到 TRAE，启用只读 Hook 后可上报任务状态" : "未检测到 TRAE");

        return new AgentMonitorAdapterOutput
        {
            Health = new AgentMonitorAdapterHealth
            {
                Source = Source,
                Status = status,
                HostVersion = "TRAE",
                Coverage = "Hook events (read-only)",
                Confidence = "unknown",
                ObservedAtMs = context.NowMs,
                Detail = detail
            }
        };
    }
}
