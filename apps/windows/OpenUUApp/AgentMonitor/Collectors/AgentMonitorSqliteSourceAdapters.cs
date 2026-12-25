using System.IO;
using System.Text.Json;

namespace OpenUU.AgentMonitor.Collectors;

/// <summary>
/// Antigravity read-only SQLite adapter (<c>%USERPROFILE%\.gemini\antigravity\conversation_summaries.db</c>).
/// Inspects <c>conversation_summaries</c> and per-conversation <c>steps</c> table strictly read-only.
/// </summary>
public sealed class WindowsAntigravitySourceAdapter : IAgentMonitorSourceAdapter
{
    private const ulong ActiveStaleMs = 600_000;
    private const ulong RetentionMs = 86_400_000;

    public AgentMonitorSource Source => AgentMonitorSource.Antigravity;

    public AgentMonitorAdapterOutput Collect(AgentMonitorAdapterContext context)
    {
        string home = context.GetEnv("ANTIGRAVITY_HOME")
            ?? Path.Combine(context.HomeDirectory, ".gemini", "antigravity");
        string dbPath = Path.Combine(home, "conversation_summaries.db");
        if (!File.Exists(dbPath))
        {
            return Offline(context, "Antigravity", "未检测到 Antigravity 会话摘要库");
        }

        string convDir = Path.Combine(home, "conversations");
        var records = AgentMonitorReadOnlySqlite.WithDatabase(dbPath, db =>
        {
            var list = new List<AgentMonitorAdapterRecord>();
            if (!db.HasTable("conversation_summaries")) return list;
            var cols = db.GetColumns("conversation_summaries");
            string orderCol = cols.Contains("last_modified_time") ? "last_modified_time"
                : (cols.Contains("updated_at") ? "updated_at" : "rowid");

            var rows = db.Query($"SELECT * FROM conversation_summaries ORDER BY {AgentMonitorReadOnlySqlite.ReadOnlyDb.QuoteIdent(orderCol)} DESC LIMIT 64", 64);
            foreach (var row in rows)
            {
                string? cid = row.GetText("cascade_id", "conversation_id", "id");
                if (string.IsNullOrWhiteSpace(cid)) continue;

                ulong updatedMs = row.GetTimestampMs("last_modified_time", "updated_at", "created_time") ?? context.NowMs;
                if (AgentMonitorAdapterSanitizer.AgeMs(updatedMs, context.NowMs) > RetentionMs) continue;

                string rawStatus = row.GetText("status", "run_status") ?? "";
                bool killed = row.GetBool("killed", "is_killed");
                bool notIdle = row.GetBool("not_fully_idle");
                var (phase, confidence, stale) = MapStatus(rawStatus, notIdle, killed, AgentMonitorAdapterSanitizer.AgeMs(updatedMs, context.NowMs));

                int turnNum = 1;
                string convDbPath = Path.Combine(convDir, $"{cid}.db");
                if (File.Exists(convDbPath))
                {
                    var stepInfo = InspectConversationSteps(convDbPath);
                    if (stepInfo != null)
                    {
                        turnNum = Math.Max(1, stepInfo.Value.TurnCount);
                        if (stepInfo.Value.WaitingApproval && (phase == "running" || phase == "loaded"))
                            phase = "waiting_approval";
                        else if (stepInfo.Value.WaitingInput && (phase == "running" || phase == "loaded"))
                            phase = "waiting_input";
                    }
                }

                string? wsPath = ExtractFirstWorkspacePath(row.GetText("workspaces", "workspace_uris", "workspace_path"));
                string? title = row.GetText("summary", "title");
                string? projLabel = AgentMonitorAdapterSanitizer.ProjectLabel(null, wsPath, context.AllowToolDisplayTitles);
                string? taskLabel = AgentMonitorAdapterSanitizer.ToolSessionLabel(title, context.AllowToolDisplayTitles, context.HideSessionTitles);

                list.Add(new AgentMonitorAdapterRecord(
                    source: Source,
                    hostAlias: context.HostAlias,
                    sessionRawId: cid,
                    turnRawId: $"ag-t{turnNum}",
                    projectIdentity: wsPath ?? projLabel ?? cid,
                    projectLabel: projLabel,
                    taskLabel: taskLabel,
                    phase: phase,
                    confidence: confidence,
                    coverage: "SQLite metadata (read-only)",
                    updatedAtMs: updatedMs,
                    lastProgressAtMs: updatedMs,
                    nowMs: context.NowMs,
                    stale: stale,
                    turnNumber: turnNum
                ));
            }
            return list;
        });

        if (records == null)
        {
            return new AgentMonitorAdapterOutput
            {
                Health = new AgentMonitorAdapterHealth
                {
                    Source = Source,
                    Status = "degraded",
                    HostVersion = "Antigravity",
                    Coverage = "SQLite metadata (read-only)",
                    Confidence = "unknown",
                    ObservedAtMs = context.NowMs,
                    Detail = "Antigravity 会话摘要库暂时无法只读打开"
                }
            };
        }

        return new AgentMonitorAdapterOutput
        {
            Health = new AgentMonitorAdapterHealth
            {
                Source = Source,
                Status = "ok",
                HostVersion = "Antigravity",
                Coverage = "SQLite metadata (read-only)",
                Confidence = records.Count > 0 ? "reported" : "unknown",
                ObservedAtMs = context.NowMs,
                Detail = "已连接 Antigravity 只读会话摘要库"
            },
            Records = records
        };
    }

    private static (int TurnCount, bool WaitingApproval, bool WaitingInput)? InspectConversationSteps(string convDbPath)
    {
        var box = AgentMonitorReadOnlySqlite.WithDatabase(convDbPath, db =>
        {
            if (!db.HasTable("steps")) return Tuple.Create(1, false, false);
            var counts = db.Query("SELECT SUM(CASE WHEN step_type = 14 THEN 1 ELSE 0 END) AS wait_cnt, SUM(CASE WHEN step_type = 1 THEN 1 ELSE 0 END) AS user_cnt FROM steps", 1);
            int userTurns = 1;
            if (counts.Count > 0)
                userTurns = Math.Max(1, (int)(counts[0].GetInt64("user_cnt") ?? 1));

            bool waitingApproval = false;
            bool waitingInput = false;
            var recent = db.Query("SELECT step_type, status FROM steps ORDER BY idx DESC LIMIT 8", 8);
            foreach (var r in recent)
            {
                long st = r.GetInt64("step_type") ?? 0;
                long status = r.GetInt64("status") ?? 0;
                string statusText = (r.GetText("status") ?? "").ToLowerInvariant();
                bool isWaiting = status == 2 || statusText.Contains("waiting");
                if (isWaiting && st == 14) { waitingApproval = true; break; }
                if (isWaiting && st != 1) { waitingInput = true; break; }
            }
            return Tuple.Create(userTurns, waitingApproval, waitingInput);
        });
        return box == null ? null : (box.Item1, box.Item2, box.Item3);
    }

    private static (string Phase, string Confidence, bool Stale) MapStatus(string raw, bool notIdle, bool killed, ulong ageMs)
    {
        if (killed) return ("cancelled", "reported", false);
        string t = raw.Trim().ToLowerInvariant();
        foreach (string prefix in new[] { "cascade_run_status_", "run_state_", "status_" })
        {
            if (t.StartsWith(prefix, StringComparison.Ordinal))
            {
                t = t[prefix.Length..];
                break;
            }
        }
        t = t.Replace('-', '_');

        return t switch
        {
            "running" or "in_progress" or "inprogress" or "invoking" or "working" or "executing" =>
                ageMs > ActiveStaleMs ? ("stopped_unconfirmed", "inferred", true) : ("running", "reported", false),
            "waiting_for_user" or "waiting_approval" or "pending_approval" =>
                ageMs > ActiveStaleMs ? ("stopped_unconfirmed", "inferred", true) : ("waiting_approval", "reported", false),
            "waiting_input" or "needs_input" =>
                ageMs > ActiveStaleMs ? ("stopped_unconfirmed", "inferred", true) : ("waiting_input", "reported", false),
            "idle" or "completed" or "done" or "finished" =>
                notIdle && ageMs <= ActiveStaleMs ? ("running", "inferred", false) : ("completed", "reported", false),
            "failed" or "error" => ("failed", "reported", false),
            "cancelled" or "canceled" or "aborted" => ("cancelled", "reported", false),
            _ => ("loaded", "unknown", false)
        };
    }

    private static string? ExtractFirstWorkspacePath(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        string s = raw.Trim();
        if (s.StartsWith("[", StringComparison.Ordinal))
        {
            try
            {
                using var doc = JsonDocument.Parse(s);
                if (doc.RootElement.ValueKind == JsonValueKind.Array && doc.RootElement.GetArrayLength() > 0)
                {
                    var first = doc.RootElement[0];
                    if (first.ValueKind == JsonValueKind.String) return first.GetString();
                    if (first.ValueKind == JsonValueKind.Object)
                    {
                        if (first.TryGetProperty("uri", out var u) && u.ValueKind == JsonValueKind.String) return u.GetString();
                        if (first.TryGetProperty("path", out var p) && p.ValueKind == JsonValueKind.String) return p.GetString();
                    }
                }
            }
            catch
            {
            }
        }
        return s;
    }

    private AgentMonitorAdapterOutput Offline(AgentMonitorAdapterContext context, string version, string detail) => new()
    {
        Health = new AgentMonitorAdapterHealth
        {
            Source = Source,
            Status = "offline",
            HostVersion = version,
            Coverage = "SQLite metadata (read-only)",
            Confidence = "unknown",
            ObservedAtMs = context.NowMs,
            Detail = detail
        }
    };
}

/// <summary>
/// Cursor read-only SQLite adapter (<c>%APPDATA%\Cursor\User\globalStorage\state.vscdb</c>).
/// </summary>
public sealed class WindowsCursorSourceAdapter : IAgentMonitorSourceAdapter
{
    private const ulong RetentionMs = 86_400_000;

    public AgentMonitorSource Source => AgentMonitorSource.Cursor;

    public AgentMonitorAdapterOutput Collect(AgentMonitorAdapterContext context)
    {
        string stateDb = context.GetEnv("CURSOR_STATE_DB")
            ?? Path.Combine(context.AppDataDirectory, "Cursor", "User", "globalStorage", "state.vscdb");
        if (!File.Exists(stateDb))
        {
            return new AgentMonitorAdapterOutput
            {
                Health = new AgentMonitorAdapterHealth
                {
                    Source = Source,
                    Status = "offline",
                    HostVersion = "Cursor",
                    Coverage = "SQLite metadata + Hook (read-only)",
                    Confidence = "unknown",
                    ObservedAtMs = context.NowMs,
                    Detail = "未检测到 Cursor 本地数据库"
                }
            };
        }

        string searchDb = context.GetEnv("CURSOR_CONVERSATION_SEARCH_DB")
            ?? Path.Combine(Path.GetDirectoryName(stateDb) ?? "", "conversation-search.db");
        var convTitles = LoadConversationTitles(searchDb);

        var records = AgentMonitorReadOnlySqlite.WithDatabase(stateDb, db =>
        {
            var list = new List<AgentMonitorAdapterRecord>();
            if (db.HasTable("composerHeaders"))
            {
                var rows = db.Query("SELECT * FROM composerHeaders ORDER BY rowid DESC LIMIT 64", 64);
                foreach (var row in rows)
                {
                    string? cid = row.GetText("composerId", "id");
                    if (string.IsNullOrWhiteSpace(cid)) continue;
                    ulong updatedMs = row.GetTimestampMs("lastUpdatedAt", "updatedAt", "createdAt") ?? context.NowMs;
                    if (AgentMonitorAdapterSanitizer.AgeMs(updatedMs, context.NowMs) > RetentionMs) continue;

                    string? title = row.GetText("name", "title") ?? (convTitles.TryGetValue(cid, out var ct) ? ct : null);
                    string? ws = row.GetText("workspaceUri", "workspacePath", "cwd");
                    string? projLabel = AgentMonitorAdapterSanitizer.ProjectLabel(null, ws, context.AllowToolDisplayTitles);
                    string? taskLabel = AgentMonitorAdapterSanitizer.ToolSessionLabel(title, context.AllowToolDisplayTitles, context.HideSessionTitles);

                    list.Add(new AgentMonitorAdapterRecord(
                        source: Source,
                        hostAlias: context.HostAlias,
                        sessionRawId: cid,
                        turnRawId: "cursor-latest",
                        projectIdentity: ws ?? cid,
                        projectLabel: projLabel,
                        taskLabel: taskLabel,
                        phase: "loaded",
                        confidence: "reported",
                        coverage: "SQLite metadata + Hook (read-only)",
                        updatedAtMs: updatedMs,
                        lastProgressAtMs: updatedMs,
                        nowMs: context.NowMs
                    ));
                }
            }
            return list;
        });

        return new AgentMonitorAdapterOutput
        {
            Health = new AgentMonitorAdapterHealth
            {
                Source = Source,
                Status = records != null ? "degraded" : "offline",
                HostVersion = "Cursor",
                Coverage = "SQLite metadata + Hook (read-only)",
                Confidence = records is { Count: > 0 } ? "reported" : "unknown",
                ObservedAtMs = context.NowMs,
                Detail = "Cursor 活动状态需启用只读 Hook；当前投影会话元数据"
            },
            Records = records ?? new List<AgentMonitorAdapterRecord>()
        };
    }

    private static Dictionary<string, string> LoadConversationTitles(string path)
    {
        var map = new Dictionary<string, string>(StringComparer.Ordinal);
        AgentMonitorReadOnlySqlite.WithDatabase(path, db =>
        {
            if (!db.HasTable("conversations")) return map;
            foreach (var r in db.Query("SELECT * FROM conversations LIMIT 256", 256))
            {
                string? id = r.GetText("id", "conversationId", "composerId");
                string? title = r.GetText("title", "name");
                if (!string.IsNullOrEmpty(id) && !string.IsNullOrEmpty(title))
                    map[id] = title;
            }
            return map;
        });
        return map;
    }
}

/// <summary>
/// ZCode read-only SQLite adapter (<c>%USERPROFILE%\.zcode\cli\db\db.sqlite</c>).
/// </summary>
public sealed class WindowsZCodeSourceAdapter : IAgentMonitorSourceAdapter
{
    private const ulong RetentionMs = 86_400_000;

    public AgentMonitorSource Source => AgentMonitorSource.ZCode;

    public AgentMonitorAdapterOutput Collect(AgentMonitorAdapterContext context)
    {
        string zcodeRoot = context.GetEnv("ZCODE_HOME")
            ?? Path.Combine(context.HomeDirectory, ".zcode");
        string sessionDb = Path.Combine(zcodeRoot, "cli", "db", "db.sqlite");
        if (!File.Exists(sessionDb))
        {
            return new AgentMonitorAdapterOutput
            {
                Health = new AgentMonitorAdapterHealth
                {
                    Source = Source,
                    Status = "offline",
                    HostVersion = "ZCode",
                    Coverage = "SQLite metadata (read-only)",
                    Confidence = "unknown",
                    ObservedAtMs = context.NowMs,
                    Detail = "未检测到 ZCode 本地数据库"
                }
            };
        }

        var records = AgentMonitorReadOnlySqlite.WithDatabase(sessionDb, db =>
        {
            var list = new List<AgentMonitorAdapterRecord>();
            if (!db.HasTable("session")) return list;
            foreach (var row in db.Query("SELECT * FROM session ORDER BY rowid DESC LIMIT 64", 64))
            {
                string? sid = row.GetText("id", "session_id");
                if (string.IsNullOrWhiteSpace(sid)) continue;
                ulong updatedMs = row.GetTimestampMs("updated_at", "time_updated", "created_at") ?? context.NowMs;
                if (AgentMonitorAdapterSanitizer.AgeMs(updatedMs, context.NowMs) > RetentionMs) continue;

                string? cwd = row.GetText("directory", "cwd", "project_path");
                string? title = row.GetText("title", "name");
                string status = (row.GetText("status", "state") ?? "").ToLowerInvariant();
                string phase = status switch
                {
                    "running" or "active" or "working" => "running",
                    "waiting_approval" or "permission" => "waiting_approval",
                    "waiting_input" => "waiting_input",
                    "completed" or "done" => "completed",
                    "failed" or "error" => "failed",
                    "cancelled" or "aborted" => "cancelled",
                    _ => "loaded"
                };

                list.Add(new AgentMonitorAdapterRecord(
                    source: Source,
                    hostAlias: context.HostAlias,
                    sessionRawId: sid,
                    turnRawId: "zcode-latest",
                    projectIdentity: cwd ?? sid,
                    projectLabel: AgentMonitorAdapterSanitizer.ProjectLabel(null, cwd, context.AllowToolDisplayTitles),
                    taskLabel: AgentMonitorAdapterSanitizer.ToolSessionLabel(title, context.AllowToolDisplayTitles, context.HideSessionTitles),
                    phase: phase,
                    confidence: "reported",
                    coverage: "SQLite metadata (read-only)",
                    updatedAtMs: updatedMs,
                    lastProgressAtMs: updatedMs,
                    nowMs: context.NowMs
                ));
            }
            return list;
        });

        return new AgentMonitorAdapterOutput
        {
            Health = new AgentMonitorAdapterHealth
            {
                Source = Source,
                Status = records != null ? "ok" : "degraded",
                HostVersion = "ZCode",
                Coverage = "SQLite metadata (read-only)",
                Confidence = records is { Count: > 0 } ? "reported" : "unknown",
                ObservedAtMs = context.NowMs,
                Detail = "ZCode SQLite 元数据只读采集"
            },
            Records = records ?? new List<AgentMonitorAdapterRecord>()
        };
    }
}

/// <summary>
/// MiniMax Code read-only SQLite adapter (<c>%USERPROFILE%\.minimax\v2\sqlite\runtime-state.sqlite</c>).
/// </summary>
public sealed class WindowsMiniMaxCodeSourceAdapter : IAgentMonitorSourceAdapter
{
    private const ulong RetentionMs = 86_400_000;

    public AgentMonitorSource Source => AgentMonitorSource.MiniMaxCode;

    public AgentMonitorAdapterOutput Collect(AgentMonitorAdapterContext context)
    {
        string root = context.GetEnv("MINIMAX_HOME")
            ?? Path.Combine(context.HomeDirectory, ".minimax");
        string dbPath = Path.Combine(root, "v2", "sqlite", "runtime-state.sqlite");
        if (!File.Exists(dbPath))
        {
            return new AgentMonitorAdapterOutput
            {
                Health = new AgentMonitorAdapterHealth
                {
                    Source = Source,
                    Status = "offline",
                    HostVersion = "MiniMax Code",
                    Coverage = "SQLite metadata (read-only)",
                    Confidence = "unknown",
                    ObservedAtMs = context.NowMs,
                    Detail = "未检测到 MiniMax Code 本地数据库"
                }
            };
        }

        var records = AgentMonitorReadOnlySqlite.WithDatabase(dbPath, db =>
        {
            var list = new List<AgentMonitorAdapterRecord>();
            if (!db.HasTable("local_runtime_sessions")) return list;

            var projects = new Dictionary<string, (string? Name, string? Path)>(StringComparer.Ordinal);
            if (db.HasTable("local_runtime_projects"))
            {
                foreach (var p in db.Query("SELECT * FROM local_runtime_projects LIMIT 256", 256))
                {
                    string? id = p.GetText("id", "project_id");
                    if (!string.IsNullOrEmpty(id))
                        projects[id] = (p.GetText("name", "title"), p.GetText("path", "root_path", "cwd"));
                }
            }

            var states = new Dictionary<string, string>(StringComparer.Ordinal);
            if (db.HasTable("local_runtime_session_agent_state"))
            {
                foreach (var st in db.Query("SELECT * FROM local_runtime_session_agent_state LIMIT 256", 256))
                {
                    string? sid = st.GetText("session_id", "id");
                    string? s = st.GetText("status", "state", "phase");
                    if (!string.IsNullOrEmpty(sid) && !string.IsNullOrEmpty(s))
                        states[sid] = s;
                }
            }

            foreach (var row in db.Query("SELECT * FROM local_runtime_sessions ORDER BY rowid DESC LIMIT 64", 64))
            {
                string? sid = row.GetText("id", "session_id");
                if (string.IsNullOrWhiteSpace(sid)) continue;
                ulong updatedMs = row.GetTimestampMs("updated_at", "last_active_at", "created_at") ?? context.NowMs;
                if (AgentMonitorAdapterSanitizer.AgeMs(updatedMs, context.NowMs) > RetentionMs) continue;

                string? pid = row.GetText("project_id");
                string? projName = null;
                string? projPath = row.GetText("cwd", "workspace_path");
                if (!string.IsNullOrEmpty(pid) && projects.TryGetValue(pid, out var pinfo))
                {
                    projName = pinfo.Name;
                    projPath ??= pinfo.Path;
                }

                string rawState = (states.TryGetValue(sid, out var ss) ? ss : row.GetText("status", "state")) ?? "";
                string phase = rawState.ToLowerInvariant() switch
                {
                    "running" or "working" or "streaming" => "running",
                    "waiting_approval" or "permission" => "waiting_approval",
                    "waiting_input" => "waiting_input",
                    "completed" or "done" or "idle" => "completed",
                    "failed" or "error" => "failed",
                    "cancelled" or "aborted" => "cancelled",
                    _ => "loaded"
                };

                list.Add(new AgentMonitorAdapterRecord(
                    source: Source,
                    hostAlias: context.HostAlias,
                    sessionRawId: sid,
                    turnRawId: "minimax-latest",
                    projectIdentity: projPath ?? projName ?? sid,
                    projectLabel: AgentMonitorAdapterSanitizer.ProjectLabel(projName, projPath, context.AllowToolDisplayTitles),
                    taskLabel: AgentMonitorAdapterSanitizer.ToolSessionLabel(row.GetText("title", "name"), context.AllowToolDisplayTitles, context.HideSessionTitles),
                    phase: phase,
                    confidence: "reported",
                    coverage: "SQLite metadata (read-only)",
                    updatedAtMs: updatedMs,
                    lastProgressAtMs: updatedMs,
                    nowMs: context.NowMs
                ));
            }
            return list;
        });

        return new AgentMonitorAdapterOutput
        {
            Health = new AgentMonitorAdapterHealth
            {
                Source = Source,
                Status = records != null ? "ok" : "degraded",
                HostVersion = "MiniMax Code",
                Coverage = "SQLite metadata (read-only)",
                Confidence = records is { Count: > 0 } ? "reported" : "unknown",
                ObservedAtMs = context.NowMs,
                Detail = "MiniMax Code SQLite 元数据只读采集"
            },
            Records = records ?? new List<AgentMonitorAdapterRecord>()
        };
    }
}

/// <summary>
/// WorkBuddy read-only SQLite adapter (<c>%USERPROFILE%\.workbuddy\workbuddy.db</c> or <c>WORKBUDDY_HOME</c>).
/// </summary>
public sealed class WindowsWorkBuddySourceAdapter : IAgentMonitorSourceAdapter
{
    private const ulong RetentionMs = 86_400_000;

    public AgentMonitorSource Source => AgentMonitorSource.WorkBuddy;

    public AgentMonitorAdapterOutput Collect(AgentMonitorAdapterContext context)
    {
        string? envHome = context.GetEnv("WORKBUDDY_HOME");
        string dbPath = !string.IsNullOrEmpty(envHome)
            ? Path.Combine(envHome, "workbuddy.db")
            : Path.Combine(context.HomeDirectory, ".workbuddy", "workbuddy.db");
        if (!File.Exists(dbPath))
        {
            return new AgentMonitorAdapterOutput
            {
                Health = new AgentMonitorAdapterHealth
                {
                    Source = Source,
                    Status = "offline",
                    HostVersion = "WorkBuddy",
                    Coverage = "SQLite metadata (read-only)",
                    Confidence = "unknown",
                    ObservedAtMs = context.NowMs,
                    Detail = "未检测到 WorkBuddy 本地数据库"
                }
            };
        }

        var records = AgentMonitorReadOnlySqlite.WithDatabase(dbPath, db =>
        {
            var list = new List<AgentMonitorAdapterRecord>();
            if (!db.HasTable("sessions")) return list;

            var spaces = new Dictionary<string, (string? Name, string? Path)>(StringComparer.Ordinal);
            if (db.HasTable("spaces"))
            {
                foreach (var sp in db.Query("SELECT * FROM spaces LIMIT 256", 256))
                {
                    string? id = sp.GetText("id", "space_id");
                    if (!string.IsNullOrEmpty(id))
                        spaces[id] = (sp.GetText("name", "title"), sp.GetText("path", "root_path", "cwd"));
                }
            }

            foreach (var row in db.Query("SELECT * FROM sessions ORDER BY rowid DESC LIMIT 64", 64))
            {
                string? sid = row.GetText("id", "session_id");
                if (string.IsNullOrWhiteSpace(sid)) continue;
                ulong updatedMs = row.GetTimestampMs("updated_at", "last_message_at", "created_at") ?? context.NowMs;
                if (AgentMonitorAdapterSanitizer.AgeMs(updatedMs, context.NowMs) > RetentionMs) continue;

                string? spId = row.GetText("space_id");
                string? spName = null;
                string? spPath = row.GetText("workspace_path", "cwd");
                if (!string.IsNullOrEmpty(spId) && spaces.TryGetValue(spId, out var sinfo))
                {
                    spName = sinfo.Name;
                    spPath ??= sinfo.Path;
                }

                string status = (row.GetText("status", "state") ?? "").ToLowerInvariant();
                string phase = status switch
                {
                    "running" or "working" => "running",
                    "waiting_approval" => "waiting_approval",
                    "waiting_input" => "waiting_input",
                    "completed" or "done" or "idle" => "completed",
                    "failed" or "error" => "failed",
                    "cancelled" or "aborted" => "cancelled",
                    _ => "loaded"
                };

                string? customTitle = row.GetText("custom_title");
                string? taskLabel = !string.IsNullOrEmpty(customTitle)
                    ? AgentMonitorAdapterSanitizer.ExplicitSessionLabel(customTitle, context.HideSessionTitles)
                    : AgentMonitorAdapterSanitizer.ToolSessionLabel(row.GetText("title", "name"), context.AllowToolDisplayTitles, context.HideSessionTitles);

                list.Add(new AgentMonitorAdapterRecord(
                    source: Source,
                    hostAlias: context.HostAlias,
                    sessionRawId: sid,
                    turnRawId: "wb-latest",
                    projectIdentity: spPath ?? spName ?? sid,
                    projectLabel: AgentMonitorAdapterSanitizer.ProjectLabel(spName, spPath, context.AllowToolDisplayTitles),
                    taskLabel: taskLabel,
                    phase: phase,
                    confidence: "reported",
                    coverage: "SQLite metadata (read-only)",
                    updatedAtMs: updatedMs,
                    lastProgressAtMs: updatedMs,
                    nowMs: context.NowMs
                ));
            }
            return list;
        });

        return new AgentMonitorAdapterOutput
        {
            Health = new AgentMonitorAdapterHealth
            {
                Source = Source,
                Status = records != null ? "ok" : "degraded",
                HostVersion = "WorkBuddy",
                Coverage = "SQLite metadata (read-only)",
                Confidence = records is { Count: > 0 } ? "reported" : "unknown",
                ObservedAtMs = context.NowMs,
                Detail = "WorkBuddy SQLite 元数据只读采集"
            },
            Records = records ?? new List<AgentMonitorAdapterRecord>()
        };
    }
}

/// <summary>
/// T3 Code read-only SQLite adapter (<c>%USERPROFILE%\.t3\userdata\statev2.sqlite</c> or <c>T3_HOME</c>).
/// </summary>
public sealed class WindowsT3CodeSourceAdapter : IAgentMonitorSourceAdapter
{
    private const ulong RetentionMs = 86_400_000;

    public AgentMonitorSource Source => AgentMonitorSource.T3Code;

    public AgentMonitorAdapterOutput Collect(AgentMonitorAdapterContext context)
    {
        string home = context.GetEnv("T3_HOME")
            ?? Path.Combine(context.HomeDirectory, ".t3");
        string dbPath = Path.Combine(home, "userdata", "statev2.sqlite");
        if (!File.Exists(dbPath))
        {
            return new AgentMonitorAdapterOutput
            {
                Health = new AgentMonitorAdapterHealth
                {
                    Source = Source,
                    Status = "offline",
                    HostVersion = "T3 Code",
                    Coverage = "SQLite metadata (read-only)",
                    Confidence = "unknown",
                    ObservedAtMs = context.NowMs,
                    Detail = "未检测到 T3 Code 本地数据库"
                }
            };
        }

        var records = AgentMonitorReadOnlySqlite.WithDatabase(dbPath, db =>
        {
            var list = new List<AgentMonitorAdapterRecord>();
            if (!db.HasTable("orchestration_v2_projection_threads")) return list;

            var projects = new Dictionary<string, string>(StringComparer.Ordinal);
            if (db.HasTable("projection_projects"))
            {
                foreach (var p in db.Query("SELECT * FROM projection_projects LIMIT 256", 256))
                {
                    string? id = p.GetText("id", "project_id");
                    string? title = p.GetText("title", "name", "workspace_root");
                    if (!string.IsNullOrEmpty(id) && !string.IsNullOrEmpty(title))
                        projects[id] = title;
                }
            }

            var runStates = new Dictionary<string, string>(StringComparer.Ordinal);
            if (db.HasTable("orchestration_v2_projection_runs"))
            {
                foreach (var run in db.Query("SELECT * FROM orchestration_v2_projection_runs ORDER BY rowid DESC LIMIT 256", 256))
                {
                    string? tid = run.GetText("thread_id");
                    string? st = run.GetText("status", "state");
                    if (!string.IsNullOrEmpty(tid) && !string.IsNullOrEmpty(st) && !runStates.ContainsKey(tid))
                        runStates[tid] = st;
                }
            }

            foreach (var row in db.Query("SELECT * FROM orchestration_v2_projection_threads ORDER BY rowid DESC LIMIT 64", 64))
            {
                string? tid = row.GetText("id", "thread_id");
                if (string.IsNullOrWhiteSpace(tid)) continue;
                ulong updatedMs = row.GetTimestampMs("updated_at", "last_activity_at", "created_at") ?? context.NowMs;
                if (AgentMonitorAdapterSanitizer.AgeMs(updatedMs, context.NowMs) > RetentionMs) continue;

                string? pid = row.GetText("project_id");
                string? projRaw = pid != null && projects.TryGetValue(pid, out var pTitle) ? pTitle : row.GetText("workspace_root", "cwd");
                string rawState = (runStates.TryGetValue(tid, out var rs) ? rs : row.GetText("status", "state")) ?? "";
                string phase = rawState.ToLowerInvariant() switch
                {
                    "running" or "in_progress" or "working" => "running",
                    "waiting_approval" or "approval" => "waiting_approval",
                    "waiting_input" or "needs_input" => "waiting_input",
                    "completed" or "done" or "idle" => "completed",
                    "failed" or "error" => "failed",
                    "cancelled" or "canceled" or "aborted" => "cancelled",
                    _ => "loaded"
                };

                list.Add(new AgentMonitorAdapterRecord(
                    source: Source,
                    hostAlias: context.HostAlias,
                    sessionRawId: tid,
                    turnRawId: "t3-latest",
                    projectIdentity: projRaw ?? tid,
                    projectLabel: AgentMonitorAdapterSanitizer.ProjectLabel(projRaw, projRaw, context.AllowToolDisplayTitles),
                    taskLabel: AgentMonitorAdapterSanitizer.ToolSessionLabel(row.GetText("title", "name"), context.AllowToolDisplayTitles, context.HideSessionTitles),
                    phase: phase,
                    confidence: "reported",
                    coverage: "SQLite metadata (read-only)",
                    updatedAtMs: updatedMs,
                    lastProgressAtMs: updatedMs,
                    nowMs: context.NowMs
                ));
            }
            return list;
        });

        return new AgentMonitorAdapterOutput
        {
            Health = new AgentMonitorAdapterHealth
            {
                Source = Source,
                Status = records != null ? "ok" : "degraded",
                HostVersion = "T3 Code",
                Coverage = "SQLite metadata (read-only)",
                Confidence = records is { Count: > 0 } ? "reported" : "unknown",
                ObservedAtMs = context.NowMs,
                Detail = "T3 Code SQLite 元数据只读采集"
            },
            Records = records ?? new List<AgentMonitorAdapterRecord>()
        };
    }
}
