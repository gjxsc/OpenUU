using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace OpenUU.AgentMonitor.Collectors;

public sealed class AgentMonitorHookInstallStatus
{
    public AgentMonitorSource Source { get; init; }
    public bool IsSupported { get; init; }
    public bool IsInstalled { get; init; }
    public string ConfigPath { get; init; } = "";
    public string Detail { get; init; } = "";
}

/// <summary>
/// Safe read-only Hook config installer and uninstaller for Windows coding agents
/// (mirroring macOS <c>AgentMonitorHookConfigInstaller</c>).
/// Always creates a timestamped backup before modifying any existing user config file
/// and writes atomically via temp file replacement.
/// </summary>
public static class AgentMonitorHookConfigInstaller
{
    private const string HookArgument = "--agent-monitor-hook";
    private const string AntigravityHookKey = "openuu-agent-monitor";
    private const string KimiBeginMarker = "# BEGIN OPENUU AGENT MONITOR HOOKS";
    private const string KimiEndMarker = "# END OPENUU AGENT MONITOR HOOKS";

    public static readonly AgentMonitorSource[] SupportedSources =
    {
        AgentMonitorSource.Antigravity,
        AgentMonitorSource.ZCode,
        AgentMonitorSource.MiniMaxCode,
        AgentMonitorSource.KimiCode,
        AgentMonitorSource.Cursor,
        AgentMonitorSource.Trae,
        AgentMonitorSource.CodeBuddy
    };

    private static readonly string[] AntigravityEvents = { "SessionStart", "PreInvocation", "Stop" };
    private static readonly string[] ZCodeEvents = { "SessionStart", "UserPromptSubmit", "PermissionRequest", "Stop" };
    private static readonly string[] MiniMaxEvents = { "SessionStart", "SessionEnd", "UserPromptSubmit", "Stop", "SubagentStart", "SubagentStop" };
    private static readonly string[] KimiEvents = { "SessionStart", "SessionEnd", "UserPromptSubmit", "TurnStarted", "Stop", "StopFailure", "Interrupt", "PermissionRequest", "PermissionResult", "SessionHeartbeat", "TaskStarted", "SubagentStart", "SubagentStop" };
    private static readonly string[] CursorEvents = { "sessionStart", "beforeSubmitPrompt", "stop", "sessionEnd", "subagentStart", "subagentStop" };
    private static readonly string[] TraeEvents = { "SessionStart", "UserPromptSubmit", "Stop", "Notification" };
    private static readonly string[] CodeBuddyEvents = { "SessionStart", "UserPromptSubmit", "PermissionRequest", "Stop", "StopFailure", "SessionEnd" };

    public static bool IsSupported(AgentMonitorSource source)
        => Array.IndexOf(SupportedSources, source) >= 0;

    public static string? ResolveConfigPath(AgentMonitorSource source)
    {
        string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        return source switch
        {
            AgentMonitorSource.Antigravity => Path.Combine(
                GetEnvOrDefault("ANTIGRAVITY_CONFIG_DIR", Path.Combine(home, ".gemini", "config")),
                "hooks.json"),
            AgentMonitorSource.ZCode => Path.Combine(home, ".zcode", "cli", "config.json"),
            AgentMonitorSource.MiniMaxCode => Path.Combine(home, ".minimax", "hooks.json"),
            AgentMonitorSource.KimiCode => Path.Combine(
                GetEnvOrDefault("KIMI_CODE_HOME", Path.Combine(home, ".kimi-code")),
                "config.toml"),
            AgentMonitorSource.Cursor => Path.Combine(home, ".cursor", "hooks.json"),
            AgentMonitorSource.Trae => Path.Combine(home, ".trae-cn", "hooks.json"),
            AgentMonitorSource.CodeBuddy => Path.Combine(
                GetEnvOrDefault("CODEBUDDY_CONFIG_DIR", Path.Combine(home, ".codebuddy")),
                "settings.json"),
            _ => null
        };
    }

    public static string BuildHookCommand(AgentMonitorSource source)
    {
        string exe = Environment.ProcessPath ?? Path.Combine(AppContext.BaseDirectory, "OpenUU.exe");
        return $"\"{exe}\" {HookArgument} {source.WireValue()}";
    }

    public static AgentMonitorHookInstallStatus GetStatus(AgentMonitorSource source)
    {
        string? path = ResolveConfigPath(source);
        if (!IsSupported(source) || string.IsNullOrEmpty(path))
        {
            return new AgentMonitorHookInstallStatus
            {
                Source = source,
                IsSupported = false,
                IsInstalled = false,
                Detail = "该来源无需单独安装只读 Hook"
            };
        }

        if (!File.Exists(path))
        {
            return new AgentMonitorHookInstallStatus
            {
                Source = source,
                IsSupported = true,
                IsInstalled = false,
                ConfigPath = path,
                Detail = "未安装 OpenUU 只读 Hook"
            };
        }

        try
        {
            string raw = File.ReadAllText(path, Encoding.UTF8);
            bool installed = source == AgentMonitorSource.KimiCode
                ? raw.Contains(KimiBeginMarker, StringComparison.Ordinal)
                : CheckJsonInstalled(source, raw);

            return new AgentMonitorHookInstallStatus
            {
                Source = source,
                IsSupported = true,
                IsInstalled = installed,
                ConfigPath = path,
                Detail = installed ? "已安装 OpenUU 只读 Hook" : "未安装 OpenUU 只读 Hook"
            };
        }
        catch
        {
            return new AgentMonitorHookInstallStatus
            {
                Source = source,
                IsSupported = true,
                IsInstalled = false,
                ConfigPath = path,
                Detail = "配置文件格式异常，未修改"
            };
        }
    }

    public static AgentMonitorRuntimeActionResult Install(AgentMonitorSource source, string? customConfigDir = null)
    {
        string? path = ResolveConfigPath(source);
        if (!IsSupported(source) || string.IsNullOrEmpty(path))
            return AgentMonitorRuntimeActionResult.Fail("该来源不支持 OpenUU 只读 Hook 安装。");

        try
        {
            string? existing = File.Exists(path) ? File.ReadAllText(path, Encoding.UTF8) : null;
            string updated = source == AgentMonitorSource.KimiCode
                ? InstallKimiToml(existing ?? "", BuildHookCommand(source))
                : InstallJsonHooks(source, existing, BuildHookCommand(source));

            if (existing != null) BackupFile(path, source, customConfigDir);
            WriteAtomic(path, updated);
            return AgentMonitorRuntimeActionResult.Ok($"已为 {source.DisplayName()} 安装 OpenUU 只读 Hook。");
        }
        catch (Exception ex)
        {
            return AgentMonitorRuntimeActionResult.Fail($"安装 {source.DisplayName()} Hook 失败：{ex.Message}");
        }
    }

    public static AgentMonitorRuntimeActionResult Uninstall(AgentMonitorSource source, string? customConfigDir = null)
    {
        string? path = ResolveConfigPath(source);
        if (!IsSupported(source) || string.IsNullOrEmpty(path))
            return AgentMonitorRuntimeActionResult.Fail("该来源不支持 OpenUU 只读 Hook 卸载。");

        if (!File.Exists(path))
            return AgentMonitorRuntimeActionResult.Ok($"{source.DisplayName()} 未安装 OpenUU Hook。");

        try
        {
            string existing = File.ReadAllText(path, Encoding.UTF8);
            string updated = source == AgentMonitorSource.KimiCode
                ? UninstallKimiToml(existing)
                : UninstallJsonHooks(source, existing);

            BackupFile(path, source, customConfigDir);
            WriteAtomic(path, updated);
            return AgentMonitorRuntimeActionResult.Ok($"已从 {source.DisplayName()} 卸载 OpenUU 只读 Hook（原配置已自动备份）。");
        }
        catch (Exception ex)
        {
            return AgentMonitorRuntimeActionResult.Fail($"卸载 {source.DisplayName()} Hook 失败：{ex.Message}");
        }
    }

    private static bool IsManagedCommand(string? cmd, AgentMonitorSource source)
    {
        if (string.IsNullOrWhiteSpace(cmd)) return false;
        return cmd.Contains(HookArgument, StringComparison.OrdinalIgnoreCase)
            && cmd.Contains(source.WireValue(), StringComparison.OrdinalIgnoreCase)
            && cmd.Contains("OpenUU", StringComparison.OrdinalIgnoreCase);
    }

    private static bool CheckJsonInstalled(AgentMonitorSource source, string raw)
    {
        var root = JsonNode.Parse(raw) as JsonObject;
        if (root == null) return false;

        if (source == AgentMonitorSource.Antigravity)
        {
            if (root[AntigravityHookKey] is not JsonObject spec) return false;
            return AntigravityEvents.Any(ev =>
                spec[ev] is JsonArray arr &&
                arr.Any(item => item is JsonObject obj && IsManagedCommand(obj["command"]?.GetValue<string>(), source)));
        }

        if (root["hooks"] is not JsonObject hooks) return false;
        foreach (var kv in hooks)
        {
            if (kv.Value is not JsonArray arr) continue;
            foreach (var item in arr)
            {
                if (item is not JsonObject obj) continue;
                if (IsManagedCommand(obj["command"]?.GetValue<string>(), source))
                    return true;
                if (obj["hooks"] is JsonArray nested &&
                    nested.Any(h => h is JsonObject ho && IsManagedCommand(ho["command"]?.GetValue<string>(), source)))
                    return true;
            }
        }
        return false;
    }

    private static string InstallJsonHooks(AgentMonitorSource source, string? existingRaw, string command)
    {
        var root = string.IsNullOrWhiteSpace(existingRaw)
            ? new JsonObject()
            : (JsonNode.Parse(existingRaw) as JsonObject ?? throw new InvalidOperationException("配置文件根节点不是 JSON 对象"));

        if (source == AgentMonitorSource.Antigravity)
        {
            var spec = root[AntigravityHookKey] as JsonObject ?? new JsonObject();
            spec.Remove("enabled");
            foreach (string ev in AntigravityEvents)
            {
                var arr = spec[ev] as JsonArray ?? new JsonArray();
                RemoveManagedEntries(arr, source);
                arr.Add(new JsonObject
                {
                    ["type"] = "command",
                    ["command"] = command,
                    ["timeout"] = 5
                });
                spec[ev] = arr;
            }
            root[AntigravityHookKey] = spec;
        }
        else if (source == AgentMonitorSource.Cursor)
        {
            root["version"] ??= 1;
            var hooks = root["hooks"] as JsonObject ?? new JsonObject();
            foreach (string ev in CursorEvents)
            {
                var arr = hooks[ev] as JsonArray ?? new JsonArray();
                RemoveManagedEntries(arr, source);
                arr.Add(new JsonObject
                {
                    ["command"] = command,
                    ["timeout"] = 5
                });
                hooks[ev] = arr;
            }
            root["hooks"] = hooks;
        }
        else
        {
            var hooks = root["hooks"] as JsonObject ?? new JsonObject();
            if (source == AgentMonitorSource.ZCode) hooks["enabled"] = true;
            if (source == AgentMonitorSource.MiniMaxCode) root["enabled"] = true;
            if (source == AgentMonitorSource.Trae) root["version"] ??= 1;

            string[] events = source switch
            {
                AgentMonitorSource.ZCode => ZCodeEvents,
                AgentMonitorSource.MiniMaxCode => MiniMaxEvents,
                AgentMonitorSource.Trae => TraeEvents,
                AgentMonitorSource.CodeBuddy => CodeBuddyEvents,
                _ => Array.Empty<string>()
            };
            int timeout = source is AgentMonitorSource.Trae or AgentMonitorSource.CodeBuddy ? 10 : 5;

            foreach (string ev in events)
            {
                var arr = hooks[ev] as JsonArray ?? new JsonArray();
                RemoveManagedEntries(arr, source);
                var handler = new JsonObject
                {
                    ["type"] = "command",
                    ["command"] = command,
                    ["timeout"] = timeout
                };
                if (source == AgentMonitorSource.MiniMaxCode)
                    handler["name"] = "openuu-agent-monitor";

                arr.Add(new JsonObject
                {
                    ["hooks"] = new JsonArray(handler)
                });
                hooks[ev] = arr;
            }
            root["hooks"] = hooks;
        }

        return root.ToJsonString(new JsonSerializerOptions { WriteIndented = true }) + "\n";
    }

    private static string UninstallJsonHooks(AgentMonitorSource source, string existingRaw)
    {
        var root = JsonNode.Parse(existingRaw) as JsonObject
            ?? throw new InvalidOperationException("配置文件根节点不是 JSON 对象");

        if (source == AgentMonitorSource.Antigravity)
        {
            if (root[AntigravityHookKey] is JsonObject spec)
            {
                foreach (string ev in AntigravityEvents)
                {
                    if (spec[ev] is JsonArray arr)
                    {
                        RemoveManagedEntries(arr, source);
                        if (arr.Count == 0) spec.Remove(ev);
                    }
                }
                if (spec.Count == 0 || (spec.Count == 1 && spec.ContainsKey("enabled")))
                    root.Remove(AntigravityHookKey);
            }
        }
        else if (root["hooks"] is JsonObject hooks)
        {
            foreach (string key in hooks.Select(kv => kv.Key).ToList())
            {
                if (hooks[key] is JsonArray arr)
                {
                    RemoveManagedEntries(arr, source);
                    if (arr.Count == 0) hooks.Remove(key);
                }
            }
        }

        return root.ToJsonString(new JsonSerializerOptions { WriteIndented = true }) + "\n";
    }

    private static void RemoveManagedEntries(JsonArray arr, AgentMonitorSource source)
    {
        for (int i = arr.Count - 1; i >= 0; i--)
        {
            if (arr[i] is not JsonObject obj) continue;
            if (IsManagedCommand(obj["command"]?.GetValue<string>(), source))
            {
                arr.RemoveAt(i);
                continue;
            }
            if (obj["hooks"] is JsonArray nested)
            {
                for (int j = nested.Count - 1; j >= 0; j--)
                {
                    if (nested[j] is JsonObject ho && IsManagedCommand(ho["command"]?.GetValue<string>(), source))
                        nested.RemoveAt(j);
                }
                if (nested.Count == 0)
                    arr.RemoveAt(i);
            }
        }
    }

    private static string InstallKimiToml(string existing, string command)
    {
        string cleaned = UninstallKimiToml(existing).TrimEnd();
        string escapedCmd = command.Replace("\\", "\\\\").Replace("\"", "\\\"");
        var sb = new StringBuilder();
        if (!string.IsNullOrEmpty(cleaned))
        {
            sb.AppendLine(cleaned);
            sb.AppendLine();
        }
        sb.AppendLine(KimiBeginMarker);
        foreach (string ev in KimiEvents)
        {
            sb.AppendLine("[[hooks]]");
            sb.AppendLine($"event = \"{ev}\"");
            sb.AppendLine($"command = \"{escapedCmd}\"");
            sb.AppendLine("timeout = 5");
            sb.AppendLine();
        }
        sb.AppendLine(KimiEndMarker);
        return sb.ToString();
    }

    private static string UninstallKimiToml(string existing)
    {
        int start = existing.IndexOf(KimiBeginMarker, StringComparison.Ordinal);
        if (start < 0) return existing;
        int end = existing.IndexOf(KimiEndMarker, start, StringComparison.Ordinal);
        if (end < 0) return existing;
        int afterEnd = end + KimiEndMarker.Length;
        while (afterEnd < existing.Length && (existing[afterEnd] == '\r' || existing[afterEnd] == '\n'))
            afterEnd++;
        return (existing[..start].TrimEnd() + "\n" + existing[afterEnd..].TrimStart()).TrimStart('\r', '\n');
    }

    private static void BackupFile(string sourcePath, AgentMonitorSource source, string? customConfigDir)
    {
        string backupDir = Path.Combine(AgentMonitorNoteStore.GetBaseDir(customConfigDir), "hook-backups");
        Directory.CreateDirectory(backupDir);
        string stamp = DateTimeOffset.UtcNow.ToString("yyyyMMdd-HHmmss");
        string name = $"{source.WireValue()}-{Path.GetFileName(sourcePath)}.{stamp}.bak";
        File.Copy(sourcePath, Path.Combine(backupDir, name), overwrite: true);
    }

    private static void WriteAtomic(string path, string content)
    {
        string? dir = Path.GetDirectoryName(path);
        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
        string tmp = path + ".openuu.tmp";
        File.WriteAllText(tmp, content, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false));
        File.Move(tmp, path, overwrite: true);
    }

    private static string GetEnvOrDefault(string envName, string fallback)
    {
        string? v = Environment.GetEnvironmentVariable(envName);
        return string.IsNullOrWhiteSpace(v) ? fallback : v.Trim();
    }
}
