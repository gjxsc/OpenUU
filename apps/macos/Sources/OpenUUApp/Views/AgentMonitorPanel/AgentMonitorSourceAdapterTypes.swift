import CryptoKit
import Foundation
import SQLite3

/// Read-only metadata contract shared by every multi-agent adapter.
/// Adapters never read prompts, message bodies, tool arguments/outputs, or
/// credentials; they only emit whitelisted fields that satisfy the host
/// projection validators.
struct AgentMonitorAdapterContext: Sendable {
    let now: Date
    let nowMs: UInt64
    let allowToolDisplayTitles: Bool
    let hideSessionTitles: Bool
    let homeDirectory: URL
    let environment: [String: String]
    let hostAlias: String

    init(
        now: Date = Date(),
        allowToolDisplayTitles: Bool = false,
        hideSessionTitles: Bool = false,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        hostAlias: String = "本机 OpenUU Host"
    ) {
        self.now = now
        self.nowMs = UInt64(max(0, now.timeIntervalSince1970 * 1_000).rounded())
        self.allowToolDisplayTitles = allowToolDisplayTitles
        self.hideSessionTitles = hideSessionTitles
        self.homeDirectory = homeDirectory
        self.environment = environment
        self.hostAlias = hostAlias
    }
}

struct AgentMonitorAdapterRecord: Codable, Equatable, Sendable {
    let source: AgentMonitorSource
    let taskID: String
    let canonicalSessionID: String
    let turnID: String
    let hostAlias: String
    let projectAlias: String
    let sessionAlias: String
    let projectLabel: String?
    let taskLabel: String?
    let phase: String
    let waitReason: String
    let confidence: String
    let coverage: String
    let observedAtMs: UInt64
    let updatedAtMs: UInt64
    let lastProgressAtMs: UInt64
    let actionable: Bool
    let stale: Bool

    init(
        source: AgentMonitorSource,
        hostAlias: String,
        sessionRawID: String,
        turnRawID: String,
        projectIdentity: String,
        projectLabel: String?,
        taskLabel: String?,
        phase: String,
        waitReason: String = "unspecified",
        confidence: String = "reported",
        coverage: String,
        updatedAtMs: UInt64,
        lastProgressAtMs: UInt64,
        nowMs: UInt64,
        actionable: Bool = false,
        stale: Bool = false,
        turnNumber: Int? = nil
    ) {
        let safeUpdated = min(max(1, updatedAtMs), max(1, nowMs))
        let safeProgress = min(max(1, lastProgressAtMs), safeUpdated)
        let resolvedWaitReason: String
        switch phase {
        case "waiting_approval":
            resolvedWaitReason = "approval"
        case "waiting_input":
            resolvedWaitReason = "user_input"
        default:
            resolvedWaitReason = "unspecified"
        }
        self.source = source
        self.hostAlias = hostAlias
        self.canonicalSessionID = "session:\(AgentMonitorAdapterSanitizer.hexDigest("\(source.rawValue)|\(sessionRawID)", prefix: 24))"
        let turnDigest = AgentMonitorAdapterSanitizer.hexDigest("\(source.rawValue)|\(sessionRawID)|\(turnRawID)", prefix: 24)
        if let turnNumber, turnNumber > 0 {
            self.turnID = AgentMonitorTurnNumberCodec.encode(turnNumber: turnNumber, digest: turnDigest)
        } else {
            self.turnID = "turn:\(turnDigest)"
        }
        self.taskID = "task:\(AgentMonitorAdapterSanitizer.hexDigest("\(source.rawValue)|\(sessionRawID)|\(turnRawID)", prefix: 32))"
        self.projectAlias = "\(source.displayName) 项目 #\(AgentMonitorAdapterSanitizer.shortDigest(projectIdentity, prefix: 8))"
        self.sessionAlias = "会话 #\(AgentMonitorAdapterSanitizer.shortDigest("\(source.rawValue)|\(sessionRawID)", prefix: 8))"
        self.projectLabel = AgentMonitorAdapterSanitizer.sanitizedLabel(projectLabel)
        self.taskLabel = AgentMonitorAdapterSanitizer.sanitizedLabel(taskLabel)
        self.phase = phase
        self.waitReason = resolvedWaitReason
        self.confidence = confidence
        self.coverage = coverage
        self.observedAtMs = safeUpdated
        self.updatedAtMs = safeUpdated
        self.lastProgressAtMs = safeProgress
        self.actionable = actionable && (phase == "waiting_approval" || phase == "waiting_input")
        self.stale = stale
    }
}

struct AgentMonitorAdapterHealth: Codable, Equatable, Sendable {
    let source: AgentMonitorSource
    let status: String
    let hostVersion: String
    let coverage: String
    let confidence: String
    let observedAtMs: UInt64
    let detail: String

    init(
        source: AgentMonitorSource,
        status: String,
        hostVersion: String,
        coverage: String,
        confidence: String = "reported",
        observedAtMs: UInt64,
        detail: String
    ) {
        self.source = source
        self.status = status
        self.hostVersion = hostVersion
        self.coverage = coverage
        self.confidence = confidence
        self.observedAtMs = observedAtMs
        self.detail = detail
    }
}

struct AgentMonitorAdapterOutput: Codable, Sendable {
    let health: AgentMonitorAdapterHealth
    let records: [AgentMonitorAdapterRecord]
}

/// Metadata the read-only DB adapters can supply to the hook reducer so a
/// live hook event keeps the project/session labels already discovered from
/// local metadata without ever putting raw prompt content on the wire.
struct AgentMonitorSessionMetadataHint: Equatable, Sendable {
    let canonicalSessionID: String
    let projectIdentity: String
    let projectLabel: String?
    let taskLabel: String?
    let projectAlias: String?
    let sessionAlias: String?
    let turnID: String?
    let taskID: String?

    init(
        source: AgentMonitorSource,
        sessionRawID: String,
        projectIdentity: String,
        projectLabel: String?,
        taskLabel: String?,
        projectAlias: String? = nil,
        sessionAlias: String? = nil,
        turnID: String? = nil,
        taskID: String? = nil
    ) {
        self.canonicalSessionID = "session:\(AgentMonitorAdapterSanitizer.hexDigest("\(source.rawValue)|\(sessionRawID)", prefix: 24))"
        self.projectIdentity = projectIdentity
        self.projectLabel = projectLabel
        self.taskLabel = taskLabel
        self.projectAlias = projectAlias
        self.sessionAlias = sessionAlias
        self.turnID = turnID
        self.taskID = taskID
    }

    init(
        canonicalSessionID: String,
        projectIdentity: String,
        projectLabel: String?,
        taskLabel: String?,
        projectAlias: String? = nil,
        sessionAlias: String? = nil,
        turnID: String? = nil,
        taskID: String? = nil
    ) {
        self.canonicalSessionID = canonicalSessionID
        self.projectIdentity = projectIdentity
        self.projectLabel = projectLabel
        self.taskLabel = taskLabel
        self.projectAlias = projectAlias
        self.sessionAlias = sessionAlias
        self.turnID = turnID
        self.taskID = taskID
    }
}

protocol AgentMonitorReadOnlySourceAdapter: Sendable {
    var source: AgentMonitorSource { get }
    func collect(context: AgentMonitorAdapterContext) -> AgentMonitorAdapterOutput
}

enum AgentMonitorAdapterSanitizer {
    static let maxLabelBytes = 120

    static func hexDigest(_ value: String, prefix: Int) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(max(1, prefix)))
    }

    static func shortDigest(_ value: String, prefix: Int) -> String {
        hexDigest(value, prefix: prefix)
    }

    /// Explicit/user-named labels such as WorkBuddy `custom_title` or
    /// `title_overridden` are always eligible unless the session-title hide
    /// switch is on.
    static func explicitSessionLabel(
        _ raw: String?,
        hideSessionTitles: Bool
    ) -> String? {
        guard !hideSessionTitles else {
            return nil
        }
        return sanitizedLabel(raw)
    }

    /// Tool UI titles (which may be generated from a first prompt) are only
    /// read after explicit authorization and are still hidden by the switch.
    static func toolSessionLabel(
        _ raw: String?,
        allowToolDisplayTitles: Bool,
        hideSessionTitles: Bool
    ) -> String? {
        guard allowToolDisplayTitles, !hideSessionTitles else {
            return nil
        }
        return sanitizedLabel(raw)
    }

    static func projectLabel(
        explicit: String?,
        fallbackPath: String?,
        allowToolDisplayTitles: Bool,
        toolDisplay: String? = nil
    ) -> String? {
        if let value = sanitizedLabel(explicit) {
            return value
        }
        if allowToolDisplayTitles, let value = sanitizedLabel(toolDisplay) {
            return value
        }
        guard let path = normalizedPath(fallbackPath) else {
            return nil
        }
        return sanitizedLabel(URL(fileURLWithPath: path).lastPathComponent)
    }

    static func sanitizedLabel(_ raw: String?) -> String? {
        guard let raw else {
            return nil
        }
        guard !raw.contains("\0") else {
            return nil
        }
        // Collapse line breaks into single spaces, while rejecting non-whitespace
        // control characters and hidden format characters.
        var normalized = ""
        normalized.reserveCapacity(min(raw.count, maxLabelBytes * 2))
        for scalar in raw.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .lineSeparator, .paragraphSeparator:
                normalized.append(" ")
            case .control:
                if scalar == "\n" || scalar == "\r" || scalar == "\t" {
                    normalized.append(" ")
                } else {
                    return nil
                }
            case .format:
                if scalar.value != 0x200D {
                    return nil
                }
                normalized.unicodeScalars.append(scalar)
            default:
                normalized.unicodeScalars.append(scalar)
            }
        }
        let trimmed = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        // Reuse the strict metadata sanitizer so path-like or URL-like values
        // are rejected instead of being rewritten into a partial path.
        return AgentMonitorCodexMetadataStore.sanitizeLabel(
            trimmed,
            maxUTF8Bytes: maxLabelBytes
        )
    }

    static func normalizedPath(_ raw: String?) -> String? {
        guard let raw else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/"), !trimmed.contains("\0") else {
            return nil
        }
        return URL(fileURLWithPath: trimmed).standardizedFileURL.path
    }

    static func basename(_ raw: String?) -> String? {
        guard let path = normalizedPath(raw), path != "/" else {
            return nil
        }
        return sanitizedLabel(URL(fileURLWithPath: path).lastPathComponent)
    }

    static func epochMs(fromISO8601 raw: String?) -> UInt64? {
        guard let raw else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: trimmed) {
            return UInt64(max(0, date.timeIntervalSince1970 * 1_000).rounded())
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        if let date = standard.date(from: trimmed) {
            return UInt64(max(0, date.timeIntervalSince1970 * 1_000).rounded())
        }
        if let numeric = Double(trimmed), numeric > 0 {
            return numeric > 10_000_000_000
                ? UInt64(numeric.rounded())
                : UInt64((numeric * 1_000).rounded())
        }
        return nil
    }

    /// Converts any positive DB timestamp (seconds, milliseconds, microseconds)
    /// into epoch milliseconds.
    static func normalizeEpoch(_ raw: Double?) -> UInt64? {
        guard let raw, raw > 0 else {
            return nil
        }
        if raw > 10_000_000_000_000 {
            return UInt64(raw / 1_000)
        }
        if raw > 10_000_000_000 {
            return UInt64(raw)
        }
        return UInt64(raw * 1_000)
    }
}

/// SQLite access is always `SQLITE_OPEN_READONLY`, WAL-aware (no
/// `immutable=1`), bounded by a short busy timeout, and never copies the DB.
enum AgentMonitorReadOnlySQLite {
    static func withDatabase<T>(
        at url: URL,
        busyTimeoutMs: Int32 = 150,
        _ body: (OpaquePointer) -> T
    ) -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(url.path, &database, flags, nil) == SQLITE_OK,
              let database
        else {
            if let database {
                sqlite3_close(database)
            }
            return nil
        }
        defer {
            sqlite3_close(database)
        }
        sqlite3_busy_timeout(database, busyTimeoutMs)
        _ = sqlite3_exec(database, "PRAGMA query_only = ON;", nil, nil, nil)
        return body(database)
    }

    static func columns(of table: String, in database: OpaquePointer) -> Set<String> {
        var statement: OpaquePointer?
        let sql = "PRAGMA table_info(\(table))"
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement
        else {
            return []
        }
        defer {
            sqlite3_finalize(statement)
        }
        var names = Set<String>()
        while sqlite3_step(statement) == SQLITE_ROW {
            names.insert(text(statement, 1))
        }
        return names
    }

    static func hasTable(_ table: String, in database: OpaquePointer) -> Bool {
        var statement: OpaquePointer?
        let sql = "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1"
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement
        else {
            return false
        }
        defer {
            sqlite3_finalize(statement)
        }
        sqlite3_bind_text(statement, 1, table, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        return sqlite3_step(statement) == SQLITE_ROW
    }

    static func text(_ statement: OpaquePointer, _ index: Int32) -> String {
        guard let value = sqlite3_column_text(statement, index) else {
            return ""
        }
        return String(cString: value)
    }

    static func int64(_ statement: OpaquePointer, _ index: Int32) -> Int64 {
        sqlite3_column_int64(statement, index)
    }

    static func double(_ statement: OpaquePointer, _ index: Int32) -> Double? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL else {
            return nil
        }
        return sqlite3_column_double(statement, index)
    }

    static func isNull(_ statement: OpaquePointer, _ index: Int32) -> Bool {
        sqlite3_column_type(statement, index) == SQLITE_NULL
    }
}
