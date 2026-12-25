using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

namespace OpenUU.AgentMonitor.Collectors;

/// <summary>
/// Shared read-only metadata collection context passed to all 13 Windows adapters.
/// Adapters never read prompts, message bodies, tool arguments/outputs, or credentials.
/// </summary>
public sealed class AgentMonitorAdapterContext
{
    public DateTimeOffset Now { get; init; } = DateTimeOffset.UtcNow;
    public ulong NowMs => (ulong)Math.Max(1, Now.ToUnixTimeMilliseconds());
    public bool AllowToolDisplayTitles { get; init; }
    public bool HideSessionTitles { get; init; }
    public string HomeDirectory { get; init; } = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
    public string AppDataDirectory { get; init; } = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
    public string LocalAppDataDirectory { get; init; } = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
    public string HostAlias { get; init; } = "本机 OpenUU Host";

    public string? GetEnv(string name)
    {
        try
        {
            string? val = Environment.GetEnvironmentVariable(name);
            return string.IsNullOrWhiteSpace(val) ? null : val.Trim();
        }
        catch
        {
            return null;
        }
    }
}

public sealed class AgentMonitorAdapterRecord
{
    public AgentMonitorSource Source { get; }
    public string TaskId { get; }
    public string CanonicalSessionId { get; }
    public string TurnId { get; }
    public string HostAlias { get; }
    public string ProjectAlias { get; }
    public string SessionAlias { get; }
    public string? ProjectLabel { get; }
    public string? TaskLabel { get; }
    public string Phase { get; }
    public string WaitReason { get; }
    public string Confidence { get; }
    public string Coverage { get; }
    public ulong ObservedAtMs { get; }
    public ulong UpdatedAtMs { get; }
    public ulong LastProgressAtMs { get; }
    public bool Actionable { get; }
    public bool Stale { get; }

    public AgentMonitorAdapterRecord(
        AgentMonitorSource source,
        string hostAlias,
        string sessionRawId,
        string turnRawId,
        string projectIdentity,
        string? projectLabel,
        string? taskLabel,
        string phase,
        string confidence,
        string coverage,
        ulong updatedAtMs,
        ulong lastProgressAtMs,
        ulong nowMs,
        bool actionable = false,
        bool stale = false,
        int? turnNumber = null,
        string? overrideCanonicalSessionId = null,
        string? overrideTurnId = null,
        string? overrideTaskId = null,
        string? overrideProjectAlias = null,
        string? overrideSessionAlias = null
    )
    {
        ulong safeNow = Math.Max(1UL, nowMs);
        ulong safeUpdated = Math.Min(Math.Max(1UL, updatedAtMs), safeNow);
        ulong safeProgress = Math.Min(Math.Max(1UL, lastProgressAtMs), safeUpdated);

        string resolvedWaitReason = phase switch
        {
            "waiting_approval" => "approval",
            "waiting_input" => "user_input",
            _ => "unspecified"
        };

        string srcWire = source.WireValue();
        string canonicalSession = !string.IsNullOrWhiteSpace(overrideCanonicalSessionId)
            ? overrideCanonicalSessionId!
            : $"session:{AgentMonitorAdapterSanitizer.HexDigest($"{srcWire}|{sessionRawId}", 24)}";

        string resolvedTurnId;
        if (!string.IsNullOrWhiteSpace(overrideTurnId))
        {
            resolvedTurnId = overrideTurnId!;
        }
        else
        {
            string turnDigest = AgentMonitorAdapterSanitizer.HexDigest($"{srcWire}|{sessionRawId}|{turnRawId}", 24);
            resolvedTurnId = turnNumber is > 0
                ? $"turn:n{turnNumber.Value}:{turnDigest}"
                : $"turn:{turnDigest}";
        }

        string resolvedTaskId = !string.IsNullOrWhiteSpace(overrideTaskId)
            ? overrideTaskId!
            : $"task:{AgentMonitorAdapterSanitizer.HexDigest($"{srcWire}|{sessionRawId}|{turnRawId}", 32)}";

        Source = source;
        HostAlias = AgentMonitorAdapterSanitizer.SanitizeHostAlias(hostAlias);
        CanonicalSessionId = canonicalSession;
        TurnId = resolvedTurnId;
        TaskId = resolvedTaskId;
        ProjectAlias = AgentMonitorAdapterSanitizer.SanitizedLabel(overrideProjectAlias)
            ?? $"{source.DisplayName()} 项目 #{AgentMonitorAdapterSanitizer.HexDigest(projectIdentity, 8)}";
        SessionAlias = AgentMonitorAdapterSanitizer.SanitizedLabel(overrideSessionAlias)
            ?? $"会话 #{AgentMonitorAdapterSanitizer.HexDigest($"{srcWire}|{sessionRawId}", 8)}";
        ProjectLabel = AgentMonitorAdapterSanitizer.SanitizedLabel(projectLabel);
        TaskLabel = AgentMonitorAdapterSanitizer.SanitizedLabel(taskLabel);
        Phase = phase;
        WaitReason = resolvedWaitReason;
        Confidence = confidence;
        Coverage = AgentMonitorAdapterSanitizer.SanitizedLabel(coverage) ?? "metadata (read-only)";
        ObservedAtMs = safeUpdated;
        UpdatedAtMs = safeUpdated;
        LastProgressAtMs = safeProgress;
        Actionable = actionable && (phase == "waiting_approval" || phase == "waiting_input");
        Stale = stale;
    }
}

public sealed class AgentMonitorAdapterHealth
{
    public AgentMonitorSource Source { get; init; }
    public string Status { get; init; } = "unknown";
    public string HostVersion { get; init; } = "OpenUU";
    public string Coverage { get; init; } = "metadata (read-only)";
    public string Confidence { get; init; } = "unknown";
    public ulong ObservedAtMs { get; init; }
    public string Detail { get; init; } = "";
}

public sealed class AgentMonitorAdapterOutput
{
    public AgentMonitorAdapterHealth Health { get; init; } = new();
    public List<AgentMonitorAdapterRecord> Records { get; init; } = new();
}

public interface IAgentMonitorSourceAdapter
{
    AgentMonitorSource Source { get; }
    AgentMonitorAdapterOutput Collect(AgentMonitorAdapterContext context);
}

public static class AgentMonitorAdapterSanitizer
{
    public const int MaxLabelBytes = 120;

    public static string HexDigest(string value, int prefix)
    {
        byte[] hash = SHA256.HashData(Encoding.UTF8.GetBytes(value ?? ""));
        string hex = Convert.ToHexString(hash).ToLowerInvariant();
        int len = Math.Clamp(prefix, 1, hex.Length);
        return hex[..len];
    }

    public static string? ExplicitSessionLabel(string? raw, bool hideSessionTitles)
        => hideSessionTitles ? null : SanitizedLabel(raw);

    public static string? ToolSessionLabel(string? raw, bool allowToolDisplayTitles, bool hideSessionTitles)
        => (allowToolDisplayTitles && !hideSessionTitles) ? SanitizedLabel(raw) : null;

    public static string? ProjectLabel(
        string? explicitName,
        string? fallbackPath,
        bool allowToolDisplayTitles,
        string? toolDisplay = null
    )
    {
        if (SanitizedLabel(explicitName) is { } exp) return exp;
        if (allowToolDisplayTitles && SanitizedLabel(toolDisplay) is { } td) return td;
        return ExtractPathBasename(fallbackPath);
    }

    public static string? ExtractPathBasename(string? rawPath)
    {
        if (string.IsNullOrWhiteSpace(rawPath)) return null;
        string trimmed = rawPath.Trim();
        if (trimmed.Contains('\0')) return null;

        // Handle file:// URIs emitted by VS Code / Antigravity / Cursor
        if (trimmed.StartsWith("file://", StringComparison.OrdinalIgnoreCase))
        {
            if (Uri.TryCreate(trimmed, UriKind.Absolute, out var uri) && uri.IsFile)
                trimmed = uri.LocalPath;
            else
                return null;
        }

        trimmed = trimmed.TrimEnd('\\', '/');
        if (string.IsNullOrEmpty(trimmed) || trimmed.EndsWith(':')) return null;

        int sep = trimmed.LastIndexOfAny(new[] { '\\', '/' });
        string baseName = sep >= 0 ? trimmed[(sep + 1)..] : trimmed;
        return SanitizedLabel(baseName);
    }

    public static string? SanitizedLabel(string? raw, int maxUtf8Bytes = MaxLabelBytes)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        if (raw.Contains('\0')) return null;

        var sb = new StringBuilder(Math.Min(raw.Length, maxUtf8Bytes));
        foreach (char c in raw)
        {
            if (c == '\r' || c == '\n' || c == '\t')
            {
                sb.Append(' ');
                continue;
            }
            if (char.IsControl(c)) return null;
            sb.Append(c);
        }

        string trimmed = sb.ToString().Trim();
        if (string.IsNullOrEmpty(trimmed)) return null;

        // Reject raw filesystem paths, Windows drive paths, UNC paths, and URLs
        if (trimmed.Contains("://", StringComparison.Ordinal)
            || trimmed.StartsWith("\\\\", StringComparison.Ordinal)
            || (trimmed.Length >= 3 && char.IsLetter(trimmed[0]) && trimmed[1] == ':' && (trimmed[2] == '\\' || trimmed[2] == '/'))
            || trimmed.StartsWith("/", StringComparison.Ordinal)
            || trimmed.StartsWith("~/", StringComparison.Ordinal))
        {
            return null;
        }

        return TruncateUtf8(trimmed, maxUtf8Bytes);
    }

    public static string SanitizeHostAlias(string? input)
    {
        if (string.IsNullOrWhiteSpace(input)) return "OpenUU Host";
        var sb = new StringBuilder();
        int bytes = 0;
        foreach (char c in input.Trim())
        {
            char mapped = (char.IsLetterOrDigit(c) || " _-.:·()[]#@".IndexOf(c) >= 0) ? c : '-';
            int b = Encoding.UTF8.GetByteCount(new[] { mapped });
            if (bytes + b > MaxLabelBytes) break;
            sb.Append(mapped);
            bytes += b;
        }
        string clean = sb.ToString().Trim();
        return string.IsNullOrEmpty(clean) ? "OpenUU Host" : clean;
    }

    public static ulong? NormalizeEpochMs(double? raw)
    {
        if (raw is null || double.IsNaN(raw.Value) || double.IsInfinity(raw.Value) || raw.Value <= 0)
            return null;
        double v = raw.Value;
        if (v > 10_000_000_000_000d) return (ulong)(v / 1000d);
        if (v > 10_000_000_000d) return (ulong)v;
        return (ulong)(v * 1000d);
    }

    public static ulong? ParseTimestampMs(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        string s = raw.Trim();
        if (DateTimeOffset.TryParse(s, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out var dt))
            return (ulong)Math.Max(0, dt.ToUnixTimeMilliseconds());
        if (double.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture, out double num))
            return NormalizeEpochMs(num);
        return null;
    }

    public static ulong? FileLastWriteMs(string path)
    {
        try
        {
            if (!File.Exists(path)) return null;
            var utc = File.GetLastWriteTimeUtc(path);
            return (ulong)Math.Max(0, new DateTimeOffset(utc, TimeSpan.Zero).ToUnixTimeMilliseconds());
        }
        catch
        {
            return null;
        }
    }

    public static byte[]? ReadBoundedBytes(string path, int maxBytes = 512 * 1024)
    {
        try
        {
            if (!File.Exists(path)) return null;
            using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            int toRead = (int)Math.Min(fs.Length, maxBytes);
            if (toRead <= 0) return Array.Empty<byte>();
            var buf = new byte[toRead];
            int total = 0;
            while (total < toRead)
            {
                int n = fs.Read(buf, total, toRead - total);
                if (n <= 0) break;
                total += n;
            }
            if (total == toRead) return buf;
            Array.Resize(ref buf, total);
            return buf;
        }
        catch
        {
            return null;
        }
    }

    public static ulong AgeMs(ulong observedAtMs, ulong nowMs)
        => nowMs >= observedAtMs ? nowMs - observedAtMs : 0;

    private static string TruncateUtf8(string text, int maxBytes)
    {
        if (Encoding.UTF8.GetByteCount(text) <= maxBytes) return text;
        var sb = new StringBuilder();
        int bytes = 0;
        var enumerator = StringInfo.GetTextElementEnumerator(text);
        while (enumerator.MoveNext())
        {
            string elem = enumerator.GetTextElement();
            int b = Encoding.UTF8.GetByteCount(elem);
            if (bytes + b > maxBytes) break;
            sb.Append(elem);
            bytes += b;
        }
        return sb.ToString().TrimEnd();
    }
}

/// <summary>
/// Zero-dependency read-only SQLite reader backed by Windows 10/11 built-in <c>winsqlite3.dll</c>.
/// Opens strictly with <c>SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX</c>, WAL-aware,
/// bounded busy timeout (150ms), and <c>PRAGMA query_only = ON</c>.
/// Gracefully returns <c>null</c> if <c>winsqlite3.dll</c> is unavailable.
/// </summary>
public static class AgentMonitorReadOnlySqlite
{
    private const int SQLITE_OK = 0;
    private const int SQLITE_ROW = 100;
    private const int SQLITE_OPEN_READONLY = 0x00000001;
    private const int SQLITE_OPEN_NOMUTEX = 0x00008000;
    private const int SQLITE_INTEGER = 1;
    private const int SQLITE_FLOAT = 2;
    private const int SQLITE_TEXT = 3;
    private const int SQLITE_NULL = 5;

    private static volatile bool _nativeUnavailable;

    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl, EntryPoint = "sqlite3_open_v2")]
    private static extern int sqlite3_open_v2([MarshalAs(UnmanagedType.LPUTF8Str)] string filename, out IntPtr ppDb, int flags, IntPtr zVfs);

    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl, EntryPoint = "sqlite3_close")]
    private static extern int sqlite3_close(IntPtr db);

    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl, EntryPoint = "sqlite3_busy_timeout")]
    private static extern int sqlite3_busy_timeout(IntPtr db, int ms);

    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl, EntryPoint = "sqlite3_exec")]
    private static extern int sqlite3_exec(IntPtr db, [MarshalAs(UnmanagedType.LPUTF8Str)] string sql, IntPtr cb, IntPtr arg, out IntPtr errMsg);

    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl, EntryPoint = "sqlite3_free")]
    private static extern void sqlite3_free(IntPtr ptr);

    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl, EntryPoint = "sqlite3_prepare_v2")]
    private static extern int sqlite3_prepare_v2(IntPtr db, [MarshalAs(UnmanagedType.LPUTF8Str)] string zSql, int nByte, out IntPtr ppStmt, out IntPtr pzTail);

    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl, EntryPoint = "sqlite3_step")]
    private static extern int sqlite3_step(IntPtr stmt);

    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl, EntryPoint = "sqlite3_finalize")]
    private static extern int sqlite3_finalize(IntPtr stmt);

    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl, EntryPoint = "sqlite3_column_count")]
    private static extern int sqlite3_column_count(IntPtr stmt);

    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl, EntryPoint = "sqlite3_column_name")]
    private static extern IntPtr sqlite3_column_name(IntPtr stmt, int index);

    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl, EntryPoint = "sqlite3_column_type")]
    private static extern int sqlite3_column_type(IntPtr stmt, int index);

    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl, EntryPoint = "sqlite3_column_text")]
    private static extern IntPtr sqlite3_column_text(IntPtr stmt, int index);

    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl, EntryPoint = "sqlite3_column_int64")]
    private static extern long sqlite3_column_int64(IntPtr stmt, int index);

    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl, EntryPoint = "sqlite3_column_double")]
    private static extern double sqlite3_column_double(IntPtr stmt, int index);

    public sealed class Row
    {
        private readonly Dictionary<string, object?> _values;

        public Row(Dictionary<string, object?> values) => _values = values;

        public bool HasColumn(string name) => _values.ContainsKey(name);

        public string? GetText(params string[] names)
        {
            foreach (string name in names)
            {
                if (!_values.TryGetValue(name, out var val) || val is null) continue;
                string s = val switch
                {
                    string str => str,
                    long l => l.ToString(CultureInfo.InvariantCulture),
                    double d => d.ToString(CultureInfo.InvariantCulture),
                    _ => val.ToString() ?? ""
                };
                if (!string.IsNullOrWhiteSpace(s)) return s;
            }
            return null;
        }

        public long? GetInt64(params string[] names)
        {
            foreach (string name in names)
            {
                if (!_values.TryGetValue(name, out var val) || val is null) continue;
                if (val is long l) return l;
                if (val is double d) return (long)d;
                if (val is string s && long.TryParse(s.Trim(), NumberStyles.Integer, CultureInfo.InvariantCulture, out long parsed))
                    return parsed;
            }
            return null;
        }

        public bool GetBool(params string[] names)
        {
            foreach (string name in names)
            {
                if (!_values.TryGetValue(name, out var val) || val is null) continue;
                if (val is long l) return l != 0;
                if (val is double d) return Math.Abs(d) > double.Epsilon;
                if (val is string s)
                {
                    string t = s.Trim().ToLowerInvariant();
                    if (t is "1" or "true" or "yes") return true;
                    if (t is "0" or "false" or "no") return false;
                }
            }
            return false;
        }

        public ulong? GetTimestampMs(params string[] names)
        {
            foreach (string name in names)
            {
                if (!_values.TryGetValue(name, out var val) || val is null) continue;
                if (val is long l && l > 0) return AgentMonitorAdapterSanitizer.NormalizeEpochMs(l);
                if (val is double d && d > 0) return AgentMonitorAdapterSanitizer.NormalizeEpochMs(d);
                if (val is string s)
                {
                    var parsed = AgentMonitorAdapterSanitizer.ParseTimestampMs(s);
                    if (parsed.HasValue) return parsed;
                }
            }
            return null;
        }
    }

    public sealed class ReadOnlyDb : IDisposable
    {
        private IntPtr _db;

        internal ReadOnlyDb(IntPtr db) => _db = db;

        public bool HasTable(string tableName)
        {
            if (_db == IntPtr.Zero) return false;
            string safe = tableName.Replace("'", "''");
            var rows = Query($"SELECT name FROM sqlite_master WHERE type = 'table' AND name = '{safe}' LIMIT 1", 1);
            return rows.Count > 0;
        }

        public HashSet<string> GetColumns(string tableName)
        {
            var cols = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (_db == IntPtr.Zero) return cols;
            string safe = QuoteIdent(tableName);
            foreach (var row in Query($"PRAGMA table_info({safe})", 256))
            {
                string? name = row.GetText("name");
                if (!string.IsNullOrEmpty(name)) cols.Add(name);
            }
            return cols;
        }

        public List<Row> Query(string sql, int maxRows = 256)
        {
            var list = new List<Row>();
            if (_db == IntPtr.Zero) return list;

            if (sqlite3_prepare_v2(_db, sql, -1, out IntPtr stmt, out _) != SQLITE_OK || stmt == IntPtr.Zero)
                return list;

            try
            {
                int colCount = sqlite3_column_count(stmt);
                var colNames = new string[colCount];
                for (int i = 0; i < colCount; i++)
                {
                    IntPtr namePtr = sqlite3_column_name(stmt, i);
                    colNames[i] = namePtr != IntPtr.Zero ? (Marshal.PtrToStringUTF8(namePtr) ?? $"c{i}") : $"c{i}";
                }

                while (list.Count < maxRows && sqlite3_step(stmt) == SQLITE_ROW)
                {
                    var map = new Dictionary<string, object?>(colCount, StringComparer.OrdinalIgnoreCase);
                    for (int i = 0; i < colCount; i++)
                    {
                        int t = sqlite3_column_type(stmt, i);
                        object? val = t switch
                        {
                            SQLITE_NULL => null,
                            SQLITE_INTEGER => sqlite3_column_int64(stmt, i),
                            SQLITE_FLOAT => sqlite3_column_double(stmt, i),
                            SQLITE_TEXT => Marshal.PtrToStringUTF8(sqlite3_column_text(stmt, i)),
                            _ => null
                        };
                        map[colNames[i]] = val;
                    }
                    list.Add(new Row(map));
                }
            }
            finally
            {
                sqlite3_finalize(stmt);
            }
            return list;
        }

        public static string QuoteIdent(string name) => "\"" + name.Replace("\"", "\"\"") + "\"";

        public void Dispose()
        {
            if (_db != IntPtr.Zero)
            {
                try { sqlite3_close(_db); } catch { }
                _db = IntPtr.Zero;
            }
        }
    }

    public static T? WithDatabase<T>(string dbPath, Func<ReadOnlyDb, T> action, int busyTimeoutMs = 150) where T : class
    {
        if (_nativeUnavailable || string.IsNullOrWhiteSpace(dbPath) || !File.Exists(dbPath))
            return null;

        IntPtr db = IntPtr.Zero;
        try
        {
            int rc = sqlite3_open_v2(dbPath, out db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, IntPtr.Zero);
            if (rc != SQLITE_OK || db == IntPtr.Zero)
            {
                if (db != IntPtr.Zero) sqlite3_close(db);
                return null;
            }

            sqlite3_busy_timeout(db, busyTimeoutMs);
            if (sqlite3_exec(db, "PRAGMA query_only = ON;", IntPtr.Zero, IntPtr.Zero, out IntPtr errPtr) != SQLITE_OK)
            {
                if (errPtr != IntPtr.Zero) sqlite3_free(errPtr);
            }

            using var wrapper = new ReadOnlyDb(db);
            db = IntPtr.Zero; // ownership transferred to wrapper
            return action(wrapper);
        }
        catch (DllNotFoundException)
        {
            _nativeUnavailable = true;
            return null;
        }
        catch (EntryPointNotFoundException)
        {
            _nativeUnavailable = true;
            return null;
        }
        catch
        {
            if (db != IntPtr.Zero)
            {
                try { sqlite3_close(db); } catch { }
            }
            return null;
        }
    }
}
