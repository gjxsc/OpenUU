import Foundation
import SQLite3

private enum AgentMonitorLocalCoverage {
    static let sqlite = "SQLite metadata (read-only)"
    static let zcodeInferred = "SQLite metadata (read-only - status inferred from activity)"
    static let cursor = "SQLite metadata (read-only - status needs Hook)"
    static let traeHooks = "Hook events (read-only)"
    static let traeApp = "App presence (read-only)"
}

private enum AgentMonitorLocalTime {
    static let freshWindowMs: UInt64 = 600_000
    static let terminalRetentionMs: UInt64 = 3_600_000
    static let cursorRetentionMs: UInt64 = 86_400_000

    static func ageMs(nowMs: UInt64, timestampMs: UInt64) -> UInt64 {
        nowMs > timestampMs ? nowMs - timestampMs : 0
    }
}

private enum AgentMonitorLocalPhase {
    static func terminal(_ raw: String?) -> String? {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "completed", "complete", "succeeded", "success":
            return "completed"
        case "failed", "failure", "error":
            return "failed"
        case "cancelled", "canceled", "aborted", "interrupted":
            return "cancelled"
        default:
            return nil
        }
    }

    static func isSubagentKind(_ raw: String?) -> Bool {
        guard let normalized = raw?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_"),
              !normalized.isEmpty
        else {
            return false
        }
        return normalized.contains("subagent")
            || normalized == "child"
            || normalized == "sub_agent"
            || normalized == "sub_agent_child"
    }
}

private enum AgentMonitorLocalSQLiteCell {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
}

private struct AgentMonitorLocalSQLiteRow {
    let values: [String: AgentMonitorLocalSQLiteCell]

    func isNull(_ column: String) -> Bool {
        guard let value = values[column] else {
            return true
        }
        if case .null = value {
            return true
        }
        return false
    }

    func text(_ column: String) -> String? {
        guard let raw = rawText(column) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func int64(_ column: String) -> Int64? {
        guard let value = values[column] else {
            return nil
        }
        switch value {
        case .null:
            return nil
        case .integer(let number):
            return number
        case .real(let number):
            guard number.isFinite,
                  number >= Double(Int64.min),
                  number <= Double(Int64.max) else {
                return nil
            }
            return Int64(number)
        case .text(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let number = Int64(trimmed) {
                return number
            }
            guard let number = Double(trimmed),
                  number.isFinite,
                  number >= Double(Int64.min),
                  number <= Double(Int64.max) else {
                return nil
            }
            return Int64(number)
        }
    }

    func trueFlag(_ column: String) -> Bool {
        guard let value = values[column] else {
            return false
        }
        switch value {
        case .null:
            return false
        case .integer(let number):
            return number != 0
        case .real(let number):
            return number != 0
        case .text(let raw):
            let normalized = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return !normalized.isEmpty
                && normalized != "0"
                && normalized != "false"
                && normalized != "no"
                && normalized != "null"
        }
    }

    func timestampMs(_ column: String) -> UInt64? {
        guard let value = values[column] else {
            return nil
        }
        switch value {
        case .null:
            return nil
        case .integer(let number):
            return AgentMonitorAdapterSanitizer.normalizeEpoch(Double(number))
        case .real(let number):
            return AgentMonitorAdapterSanitizer.normalizeEpoch(number)
        case .text(let raw):
            return AgentMonitorAdapterSanitizer.epochMs(fromISO8601: raw)
        }
    }

    func firstTimestamp(_ columns: [String]) -> UInt64? {
        for column in columns {
            if let timestamp = timestampMs(column) {
                return timestamp
            }
        }
        return nil
    }

    private func rawText(_ column: String) -> String? {
        guard let value = values[column] else {
            return nil
        }
        switch value {
        case .null:
            return nil
        case .integer(let number):
            return String(number)
        case .real(let number):
            return String(number)
        case .text(let string):
            return string
        }
    }
}

private enum AgentMonitorLocalSQLiteReader {
    static func schema(
        for table: String,
        in database: OpaquePointer
    ) -> Set<String>? {
        guard AgentMonitorReadOnlySQLite.hasTable(table, in: database) else {
            return nil
        }
        return AgentMonitorReadOnlySQLite.columns(of: table, in: database)
    }

    static func fetch(
        from database: OpaquePointer,
        table: String,
        existing: Set<String>,
        whitelist: [String],
        required: Set<String> = [],
        whereSQL: String? = nil,
        orderBySQL: String? = nil,
        limit: Int? = nil
    ) -> [AgentMonitorLocalSQLiteRow]? {
        guard required.isSubset(of: existing) else {
            return nil
        }
        var selected: [String] = []
        var seen = Set<String>()
        for column in whitelist where existing.contains(column) && seen.insert(column).inserted {
            selected.append(column)
        }
        guard !selected.isEmpty else {
            return nil
        }

        let selectedSQL = selected.map(quoteIdentifier).joined(separator: ", ")
        var sql = "SELECT \(selectedSQL) FROM \(quoteIdentifier(table))"
        if let whereSQL, !whereSQL.isEmpty {
            sql += " WHERE \(whereSQL)"
        }
        if let orderBySQL, !orderBySQL.isEmpty {
            sql += " ORDER BY \(orderBySQL)"
        }
        if limit != nil {
            sql += " LIMIT ?"
        }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement
        else {
            return nil
        }
        defer {
            sqlite3_finalize(statement)
        }
        if let limit {
            sqlite3_bind_int64(statement, 1, Int64(max(0, limit)))
        }

        var rows: [AgentMonitorLocalSQLiteRow] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE {
                break
            }
            guard step == SQLITE_ROW else {
                return nil
            }
            var values: [String: AgentMonitorLocalSQLiteCell] = [:]
            values.reserveCapacity(selected.count)
            for (offset, column) in selected.enumerated() {
                let index = Int32(offset)
                switch sqlite3_column_type(statement, index) {
                case SQLITE_NULL:
                    values[column] = .null
                case SQLITE_INTEGER:
                    values[column] = .integer(sqlite3_column_int64(statement, index))
                case SQLITE_FLOAT:
                    values[column] = .real(sqlite3_column_double(statement, index))
                default:
                    values[column] = .text(AgentMonitorReadOnlySQLite.text(statement, index))
                }
            }
            rows.append(AgentMonitorLocalSQLiteRow(values: values))
        }
        return rows
    }

    static func orderedExpression(
        columns: [String],
        existing: Set<String>
    ) -> String? {
        let available = columns.filter(existing.contains)
        guard !available.isEmpty else {
            return nil
        }
        let terms = available.map {
            "NULLIF(\(quoteIdentifier($0)), 0)"
        }
        if terms.count == 1, let term = terms.first {
            return "\(term) DESC"
        }
        return "COALESCE(\(terms.joined(separator: ", "))) DESC"
    }

    static func orderedColumn(
        _ column: String,
        existing: Set<String>
    ) -> String? {
        guard existing.contains(column) else {
            return nil
        }
        return "\(quoteIdentifier(column)) DESC"
    }

    static func quoteIdentifier(_ raw: String) -> String {
        "\"\(raw.replacingOccurrences(of: "\"", with: "\"\""))\""
    }
}

private struct AgentMonitorLocalSpaceInfo {
    let id: String
    let name: String?
    let path: String?
}

private struct AgentMonitorLocalProjectInfo {
    let id: String?
    let name: String?
    let workspacePath: String?
    let updatedAtMs: UInt64
}

private struct AgentMonitorLocalZCodeTask {
    let taskID: String
    var title: String?
    let taskStatus: String?
    let updatedAtMs: UInt64?
    let rootPath: String?
    let projectID: String?
    let titleOverridden: Bool
    var cliTitle: String?
    let cliLastOutcome: String?
    let worktreeRoot: String?
}

private struct AgentMonitorLocalZCodeIndex {
    var projectNames: [String: String] = [:]
    var projectRoots: [(projectID: String, path: String)] = []
    var tasks: [String: AgentMonitorLocalZCodeTask] = [:]
}

private struct AgentMonitorLocalMiniMaxState {
    let outcome: String?
    let updatedAtMs: UInt64
}

// MARK: - WorkBuddy

struct AgentMonitorWorkBuddyAdapter: AgentMonitorReadOnlySourceAdapter {
    let source: AgentMonitorSource = .workbuddy
    private let homeOverride: URL?
    private let databaseOverride: URL?
    private let maxSessions: Int

    init(
        homeOverride: URL? = nil,
        databaseOverride: URL? = nil,
        maxSessions: Int = 64
    ) {
        self.homeOverride = homeOverride
        self.databaseOverride = databaseOverride
        self.maxSessions = max(1, maxSessions)
    }

    init(databaseURL: URL, maxSessions: Int = 64) {
        self.init(databaseOverride: databaseURL, maxSessions: maxSessions)
    }

    func collect(context: AgentMonitorAdapterContext) -> AgentMonitorAdapterOutput {
        let databaseURL = databaseOverride ?? resolveDatabaseURL(context: context)
        guard let result = AgentMonitorReadOnlySQLite.withDatabase(
            at: databaseURL,
            { database in
                scan(database: database, context: context)
            }
        ) else {
            return output(
                context: context,
                healthStatus: "offline",
                healthConfidence: "unknown",
                detail: "WorkBuddy 数据库不可读或未安装",
                records: []
            )
        }
        if let issue = result.issue {
            return output(
                context: context,
                healthStatus: "degraded",
                healthConfidence: result.records.isEmpty ? "unknown" : "reported",
                detail: issue,
                records: result.records
            )
        }
        return output(
            context: context,
            healthStatus: "ok",
            healthConfidence: result.records.isEmpty ? "unknown" : "reported",
            detail: "WorkBuddy SQLite 元数据只读采集",
            records: result.records
        )
    }

    private func output(
        context: AgentMonitorAdapterContext,
        healthStatus: String,
        healthConfidence: String,
        detail: String,
        records: [AgentMonitorAdapterRecord]
    ) -> AgentMonitorAdapterOutput {
        AgentMonitorAdapterOutput(
            health: AgentMonitorAdapterHealth(
                source: source,
                status: healthStatus,
                hostVersion: "WorkBuddy",
                coverage: AgentMonitorLocalCoverage.sqlite,
                confidence: healthConfidence,
                observedAtMs: context.nowMs,
                detail: detail
            ),
            records: records
        )
    }

    private func resolveDatabaseURL(context: AgentMonitorAdapterContext) -> URL {
        if let env = context.environment["WORKBUDDY_HOME"], env.hasPrefix("/") {
            return URL(fileURLWithPath: env, isDirectory: true)
                .appendingPathComponent("workbuddy.db")
        }
        let base = homeOverride ?? context.homeDirectory
        let direct = base.appendingPathComponent("workbuddy.db")
        let nested = base
            .appendingPathComponent(".workbuddy", isDirectory: true)
            .appendingPathComponent("workbuddy.db")
        if homeOverride != nil,
           FileManager.default.fileExists(atPath: direct.path),
           !FileManager.default.fileExists(atPath: nested.path) {
            return direct
        }
        return nested
    }

    private struct ScanResult {
        let issue: String?
        let records: [AgentMonitorAdapterRecord]
    }

    private struct Candidate {
        let activityMs: UInt64
        let order: Int
        let record: AgentMonitorAdapterRecord
    }

    private func scan(
        database: OpaquePointer,
        context: AgentMonitorAdapterContext
    ) -> ScanResult {
        guard let existing = AgentMonitorLocalSQLiteReader.schema(
            for: "sessions",
            in: database
        ) else {
            return ScanResult(
                issue: "WorkBuddy 会话表不可用",
                records: []
            )
        }
        guard existing.contains("id") else {
            return ScanResult(
                issue: "WorkBuddy 会话表缺少必要字段 id",
                records: []
            )
        }

        var whitelist = [
            "id", "cwd", "status", "created_at",
            "updated_at", "last_activity_at", "deleted_at", "project_id",
            "space_id", "is_background_automation"
        ]
        if !context.hideSessionTitles {
            whitelist.append("custom_title")
            if context.allowToolDisplayTitles {
                whitelist.append("title")
            }
        }
        var predicates: [String] = []
        if existing.contains("deleted_at") {
            predicates.append("\(AgentMonitorLocalSQLiteReader.quoteIdentifier("deleted_at")) IS NULL")
        }
        if existing.contains("is_background_automation") {
            predicates.append(
                "COALESCE(CAST(\(AgentMonitorLocalSQLiteReader.quoteIdentifier("is_background_automation")) AS INTEGER), 0) <> 1"
            )
        }
        let whereSQL = predicates.isEmpty ? nil : predicates.joined(separator: " AND ")
        let orderSQL = AgentMonitorLocalSQLiteReader.orderedExpression(
            columns: ["last_activity_at", "updated_at", "created_at"],
            existing: existing
        )
        let fetchLimit = max(256, maxSessions * 4)
        guard let rows = AgentMonitorLocalSQLiteReader.fetch(
            from: database,
            table: "sessions",
            existing: existing,
            whitelist: whitelist,
            required: ["id"],
            whereSQL: whereSQL,
            orderBySQL: orderSQL,
            limit: fetchLimit
        ) else {
            return ScanResult(
                issue: "WorkBuddy SQLite 读取失败或忙碌",
                records: []
            )
        }

        let spaces = loadSpaces(database: database)
        let spacesByID = Dictionary(
            spaces.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let pathSpaces = spaces
            .filter { AgentMonitorAdapterSanitizer.normalizedPath($0.path) != nil }
            .sorted {
                ($0.path?.utf8.count ?? 0) > ($1.path?.utf8.count ?? 0)
            }

        var candidates: [Candidate] = []
        for row in rows {
            guard let sessionID = row.text("id") else {
                continue
            }
            if existing.contains("deleted_at"), !row.isNull("deleted_at") {
                continue
            }
            if row.trueFlag("is_background_automation") {
                continue
            }
            guard let activityMs = row.firstTimestamp(
                ["last_activity_at", "updated_at", "created_at"]
            ) else {
                continue
            }

            let status = row.text("status")?.lowercased() ?? ""
            let age = AgentMonitorLocalTime.ageMs(
                nowMs: context.nowMs,
                timestampMs: activityMs
            )
            let phase: String
            let confidence: String
            let stale: Bool
            switch status {
            case "active":
                if age <= AgentMonitorLocalTime.freshWindowMs {
                    phase = "running"
                    confidence = "reported"
                    stale = false
                } else {
                    phase = "stopped_unconfirmed"
                    confidence = "reported"
                    stale = true
                }
            case "completed":
                phase = "completed"
                confidence = "reported"
                stale = false
            case "failed", "error":
                phase = "failed"
                confidence = "reported"
                stale = false
            case "cancelled", "canceled", "aborted":
                phase = "cancelled"
                confidence = "reported"
                stale = false
            default:
                phase = "unknown"
                confidence = "unknown"
                stale = false
            }
            if phase != "running",
               age > AgentMonitorLocalTime.terminalRetentionMs {
                continue
            }

            let cwd = row.text("cwd")
            let projectID = row.text("project_id")
            let spaceID = row.text("space_id")
            let matchedSpace = resolveSpace(
                spaceID: spaceID,
                projectID: projectID,
                cwd: cwd,
                spacesByID: spacesByID,
                pathSpaces: pathSpaces
            )
            let projectLabel = AgentMonitorAdapterSanitizer.projectLabel(
                explicit: matchedSpace?.name,
                fallbackPath: cwd,
                allowToolDisplayTitles: false
            )
            let explicitTitle = AgentMonitorAdapterSanitizer.explicitSessionLabel(
                row.text("custom_title"),
                hideSessionTitles: context.hideSessionTitles
            )
            let toolTitle = AgentMonitorAdapterSanitizer.toolSessionLabel(
                row.text("title"),
                allowToolDisplayTitles: context.allowToolDisplayTitles,
                hideSessionTitles: context.hideSessionTitles
            )
            let taskLabel = explicitTitle ?? toolTitle
            let projectIdentity = projectID ?? spaceID ?? cwd ?? sessionID
            let record = AgentMonitorAdapterRecord(
                source: source,
                hostAlias: context.hostAlias,
                sessionRawID: sessionID,
                turnRawID: "workbuddy",
                projectIdentity: projectIdentity,
                projectLabel: projectLabel,
                taskLabel: taskLabel,
                phase: phase,
                confidence: confidence,
                coverage: AgentMonitorLocalCoverage.sqlite,
                updatedAtMs: activityMs,
                lastProgressAtMs: activityMs,
                nowMs: context.nowMs,
                stale: stale
            )
            candidates.append(
                Candidate(
                    activityMs: activityMs,
                    order: candidates.count,
                    record: record
                )
            )
        }

        candidates.sort {
            if $0.activityMs != $1.activityMs {
                return $0.activityMs > $1.activityMs
            }
            return $0.order < $1.order
        }
        return ScanResult(
            issue: nil,
            records: candidates.prefix(maxSessions).map(\.record)
        )
    }

    private func loadSpaces(database: OpaquePointer) -> [AgentMonitorLocalSpaceInfo] {
        guard let existing = AgentMonitorLocalSQLiteReader.schema(
            for: "spaces",
            in: database
        ) else {
            return []
        }
        guard let rows = AgentMonitorLocalSQLiteReader.fetch(
            from: database,
            table: "spaces",
            existing: existing,
            whitelist: ["id", "name", "primary_folder_path"],
            limit: 512
        ) else {
            return []
        }
        return rows.compactMap { row in
            guard let id = row.text("id") else {
                return nil
            }
            return AgentMonitorLocalSpaceInfo(
                id: id,
                name: row.text("name"),
                path: row.text("primary_folder_path")
            )
        }
    }

    private func resolveSpace(
        spaceID: String?,
        projectID: String?,
        cwd: String?,
        spacesByID: [String: AgentMonitorLocalSpaceInfo],
        pathSpaces: [AgentMonitorLocalSpaceInfo]
    ) -> AgentMonitorLocalSpaceInfo? {
        if let spaceID, let match = spacesByID[spaceID] {
            return match
        }
        if let projectID, let match = spacesByID[projectID] {
            return match
        }
        guard let normalizedCwd = AgentMonitorAdapterSanitizer.normalizedPath(cwd) else {
            return nil
        }
        for space in pathSpaces {
            guard let rawPath = space.path,
                  let root = AgentMonitorAdapterSanitizer.normalizedPath(rawPath) else {
                continue
            }
            if normalizedCwd == root
                || (root != "/" && normalizedCwd.hasPrefix(root + "/")) {
                return space
            }
        }
        return nil
    }
}

// MARK: - ZCode

struct AgentMonitorZCodeAdapter: AgentMonitorReadOnlySourceAdapter {
    let source: AgentMonitorSource = .zcode
    private let homeOverride: URL?
    private let sessionDatabaseOverride: URL?
    private let tasksIndexOverride: URL?
    private let maxSessions: Int

    init(
        homeOverride: URL? = nil,
        sessionDatabaseOverride: URL? = nil,
        tasksIndexOverride: URL? = nil,
        maxSessions: Int = 64
    ) {
        self.homeOverride = homeOverride
        self.sessionDatabaseOverride = sessionDatabaseOverride
        self.tasksIndexOverride = tasksIndexOverride
        self.maxSessions = max(1, maxSessions)
    }

    init(
        sessionDatabaseURL: URL,
        tasksIndexURL: URL? = nil,
        maxSessions: Int = 64
    ) {
        self.init(
            sessionDatabaseOverride: sessionDatabaseURL,
            tasksIndexOverride: tasksIndexURL,
            maxSessions: maxSessions
        )
    }

    func collect(context: AgentMonitorAdapterContext) -> AgentMonitorAdapterOutput {
        let paths = resolvePaths(context: context)
        guard let result = AgentMonitorReadOnlySQLite.withDatabase(
            at: paths.session,
            { database in
                scan(
                    database: database,
                    tasksIndexURL: paths.tasksIndex,
                    context: context
                )
            }
        ) else {
            return output(
                context: context,
                healthStatus: "offline",
                healthConfidence: "unknown",
                detail: "ZCode 数据库不可读或未安装",
                records: []
            )
        }
        if let issue = result.issue {
            return output(
                context: context,
                healthStatus: "degraded",
                healthConfidence: result.records.isEmpty ? "unknown" : "reported",
                detail: issue,
                records: result.records
            )
        }
        return output(
            context: context,
            healthStatus: "ok",
            healthConfidence: result.records.isEmpty ? "unknown" : "reported",
            detail: "ZCode SQLite 元数据只读采集",
            records: result.records
        )
    }

    private func output(
        context: AgentMonitorAdapterContext,
        healthStatus: String,
        healthConfidence: String,
        detail: String,
        records: [AgentMonitorAdapterRecord]
    ) -> AgentMonitorAdapterOutput {
        AgentMonitorAdapterOutput(
            health: AgentMonitorAdapterHealth(
                source: source,
                status: healthStatus,
                hostVersion: "ZCode",
                coverage: AgentMonitorLocalCoverage.sqlite,
                confidence: healthConfidence,
                observedAtMs: context.nowMs,
                detail: detail
            ),
            records: records
        )
    }

    private func resolvePaths(
        context: AgentMonitorAdapterContext
    ) -> (session: URL, tasksIndex: URL?) {
        let base = homeOverride ?? context.homeDirectory
        let appRoot: URL
        if let env = context.environment["ZCODE_HOME"], env.hasPrefix("/") {
            appRoot = URL(fileURLWithPath: env, isDirectory: true)
        } else if homeOverride != nil {
            let directSession = base.appendingPathComponent("cli/db/db.sqlite")
            let directIndex = base.appendingPathComponent("v2/tasks-index.sqlite")
            let directDetected = FileManager.default.fileExists(atPath: directSession.path)
                || FileManager.default.fileExists(atPath: directIndex.path)
            appRoot = directDetected
                ? base
                : base.appendingPathComponent(".zcode", isDirectory: true)
        } else {
            appRoot = base.appendingPathComponent(".zcode", isDirectory: true)
        }

        let sessionURL = sessionDatabaseOverride
            ?? appRoot.appendingPathComponent("cli/db/db.sqlite")
        let tasksURL: URL?
        if let tasksIndexOverride {
            tasksURL = tasksIndexOverride
        } else if let sessionDatabaseOverride {
            tasksURL = sessionDatabaseOverride
                .deletingLastPathComponent()
                .appendingPathComponent("tasks-index.sqlite")
        } else {
            tasksURL = appRoot.appendingPathComponent("v2/tasks-index.sqlite")
        }
        return (sessionURL, tasksURL)
    }

    private struct ScanResult {
        let issue: String?
        let records: [AgentMonitorAdapterRecord]
    }

    private struct Candidate {
        let activityMs: UInt64
        let order: Int
        let record: AgentMonitorAdapterRecord
    }

    private func scan(
        database: OpaquePointer,
        tasksIndexURL: URL?,
        context: AgentMonitorAdapterContext
    ) -> ScanResult {
        guard let existing = AgentMonitorLocalSQLiteReader.schema(
            for: "session",
            in: database
        ) else {
            return ScanResult(issue: "ZCode 会话表不可用", records: [])
        }
        guard existing.contains("id") else {
            return ScanResult(issue: "ZCode 会话表缺少必要字段 id", records: [])
        }

        var whitelist = [
            "id", "project_id", "parent_id", "directory", "path",
            "time_created", "time_updated", "time_archived",
            "task_type", "last_outcome", "slug", "owner_project_path"
        ]
        if !context.hideSessionTitles {
            whitelist.append("title_source")
            if context.allowToolDisplayTitles {
                whitelist.append("title")
            }
        }
        var predicates: [String] = []
        if existing.contains("parent_id") {
            let column = AgentMonitorLocalSQLiteReader.quoteIdentifier("parent_id")
            predicates.append(
                "(\(column) IS NULL OR TRIM(CAST(\(column) AS TEXT)) = '')"
            )
        }
        if existing.contains("task_type") {
            let column = AgentMonitorLocalSQLiteReader.quoteIdentifier("task_type")
            predicates.append(
                "LOWER(TRIM(COALESCE(CAST(\(column) AS TEXT), ''))) NOT IN ('subagent_child', 'subagent')"
            )
        }
        if existing.contains("time_archived") {
            let column = AgentMonitorLocalSQLiteReader.quoteIdentifier("time_archived")
            predicates.append("COALESCE(CAST(\(column) AS INTEGER), 0) <= 0")
        }
        let whereSQL = predicates.isEmpty ? nil : predicates.joined(separator: " AND ")
        let orderSQL = AgentMonitorLocalSQLiteReader.orderedExpression(
            columns: ["time_updated", "time_created"],
            existing: existing
        )
        guard let rows = AgentMonitorLocalSQLiteReader.fetch(
            from: database,
            table: "session",
            existing: existing,
            whitelist: whitelist,
            required: ["id"],
            whereSQL: whereSQL,
            orderBySQL: orderSQL,
            limit: max(256, maxSessions * 4)
        ) else {
            return ScanResult(
                issue: "ZCode SQLite 读取失败或忙碌",
                records: []
            )
        }

        let explicitSessionTitles = !context.hideSessionTitles
            && !context.allowToolDisplayTitles
            ? loadExplicitSessionTitles(
                database: database,
                existing: existing,
                sessionIDs: rows.compactMap { $0.text("id") }
            )
            : [:]
        let index = tasksIndexURL.flatMap {
            loadTasksIndex(at: $0, context: context)
        }
            ?? AgentMonitorLocalZCodeIndex()

        var candidates: [Candidate] = []
        for row in rows {
            guard let sessionID = row.text("id") else {
                continue
            }
            if row.text("parent_id") != nil {
                continue
            }
            let taskType = row.text("task_type")?.lowercased() ?? ""
            if taskType == "subagent_child" || taskType == "subagent" {
                continue
            }
            if row.timestampMs("time_archived") != nil {
                continue
            }

            let task = index.tasks[sessionID]
            let sessionPath = row.text("directory")
                ?? row.text("path")
                ?? row.text("owner_project_path")
            let sessionProjectID = row.text("project_id")
            let resolvedProject = resolveProject(
                projectID: sessionProjectID ?? task?.projectID,
                sessionPath: sessionPath,
                index: index
            )
            let projectIdentity = sessionProjectID
                ?? resolvedProject.id
                ?? task?.projectID
                ?? sessionPath
                ?? sessionID
            let projectLabel = AgentMonitorAdapterSanitizer.projectLabel(
                explicit: resolvedProject.name,
                fallbackPath: sessionPath,
                allowToolDisplayTitles: false
            )

            let titleSource = context.hideSessionTitles
                ? ""
                : (row.text("title_source")?.lowercased() ?? "")
            let sourceExplicit = ["user", "custom", "manual", "override"].contains(titleSource)
            let taskOverride = !context.hideSessionTitles
                && (task?.titleOverridden ?? false)
            let sessionTitle = context.allowToolDisplayTitles
                ? row.text("title")
                : (sourceExplicit ? explicitSessionTitles[sessionID] : nil)
            let taskLabel: String?
            if taskOverride {
                let raw = task?.cliTitle
                    ?? task?.title
                    ?? (sourceExplicit ? sessionTitle : nil)
                taskLabel = AgentMonitorAdapterSanitizer.explicitSessionLabel(
                    raw,
                    hideSessionTitles: context.hideSessionTitles
                )
            } else if sourceExplicit {
                let raw = sessionTitle ?? task?.cliTitle ?? task?.title
                taskLabel = AgentMonitorAdapterSanitizer.explicitSessionLabel(
                    raw,
                    hideSessionTitles: context.hideSessionTitles
                )
            } else {
                let raw = sessionTitle ?? task?.cliTitle
                taskLabel = AgentMonitorAdapterSanitizer.toolSessionLabel(
                    raw,
                    allowToolDisplayTitles: context.allowToolDisplayTitles,
                    hideSessionTitles: context.hideSessionTitles
                )
            }

            let updatedAt = row.timestampMs("time_updated")
                ?? row.timestampMs("time_created")
                ?? task?.updatedAtMs
            guard let activityMs = updatedAt else {
                continue
            }
            let age = AgentMonitorLocalTime.ageMs(
                nowMs: context.nowMs,
                timestampMs: activityMs
            )
            let terminalPhase = AgentMonitorLocalPhase.terminal(task?.taskStatus)
                ?? AgentMonitorLocalPhase.terminal(row.text("last_outcome"))
                ?? AgentMonitorLocalPhase.terminal(task?.cliLastOutcome)

            let phase: String
            let confidence: String
            let coverage: String
            let stale: Bool
            if let terminalPhase {
                phase = terminalPhase
                confidence = "reported"
                coverage = AgentMonitorLocalCoverage.sqlite
                stale = false
            } else if age <= AgentMonitorLocalTime.freshWindowMs {
                phase = "running"
                confidence = "inferred"
                coverage = AgentMonitorLocalCoverage.zcodeInferred
                stale = false
            } else {
                phase = "stopped_unconfirmed"
                confidence = "inferred"
                coverage = AgentMonitorLocalCoverage.zcodeInferred
                stale = true
            }
            if phase != "running",
               age > AgentMonitorLocalTime.terminalRetentionMs {
                continue
            }

            let record = AgentMonitorAdapterRecord(
                source: source,
                hostAlias: context.hostAlias,
                sessionRawID: sessionID,
                turnRawID: "zcode",
                projectIdentity: projectIdentity,
                projectLabel: projectLabel,
                taskLabel: taskLabel,
                phase: phase,
                confidence: confidence,
                coverage: coverage,
                updatedAtMs: activityMs,
                lastProgressAtMs: activityMs,
                nowMs: context.nowMs,
                stale: stale
            )
            candidates.append(
                Candidate(
                    activityMs: activityMs,
                    order: candidates.count,
                    record: record
                )
            )
        }

        candidates.sort {
            if $0.activityMs != $1.activityMs {
                return $0.activityMs > $1.activityMs
            }
            return $0.order < $1.order
        }
        return ScanResult(
            issue: nil,
            records: candidates.prefix(maxSessions).map(\.record)
        )
    }

    private func loadTasksIndex(
        at url: URL,
        context: AgentMonitorAdapterContext
    ) -> AgentMonitorLocalZCodeIndex? {
        AgentMonitorReadOnlySQLite.withDatabase(at: url) { database in
            var index = AgentMonitorLocalZCodeIndex()

            if let projectsExisting = AgentMonitorLocalSQLiteReader.schema(
                for: "projects",
                in: database
            ), let rows = AgentMonitorLocalSQLiteReader.fetch(
                from: database,
                table: "projects",
                existing: projectsExisting,
                whitelist: ["id", "project_id", "name"],
                limit: max(512, maxSessions * 8)
            ) {
                for row in rows {
                    guard let projectID = row.text("id") ?? row.text("project_id"),
                          let name = row.text("name") else {
                        continue
                    }
                    index.projectNames[projectID] = name
                }
            }

            if let rootsExisting = AgentMonitorLocalSQLiteReader.schema(
                for: "project_roots",
                in: database
            ), let rows = AgentMonitorLocalSQLiteReader.fetch(
                from: database,
                table: "project_roots",
                existing: rootsExisting,
                whitelist: ["project_id", "root_path", "path"],
                limit: max(512, maxSessions * 8)
            ) {
                for row in rows {
                    guard let projectID = row.text("project_id"),
                          let path = row.text("root_path") ?? row.text("path") else {
                        continue
                    }
                    index.projectRoots.append((projectID, path))
                }
            }

            if let tasksExisting = AgentMonitorLocalSQLiteReader.schema(
                for: "tasks",
                in: database
            ) {
                let allowTitleRead = context.allowToolDisplayTitles
                    && !context.hideSessionTitles
                var taskWhitelist = [
                    "task_id", "task_status", "updated_at", "root_path",
                    "project_id", "title_overridden",
                    "cli_last_outcome", "worktree_root"
                ]
                if allowTitleRead {
                    taskWhitelist.append("title")
                    taskWhitelist.append("cli_title")
                }
                let rows = AgentMonitorLocalSQLiteReader.fetch(
                    from: database,
                    table: "tasks",
                    existing: tasksExisting,
                    whitelist: taskWhitelist,
                    orderBySQL: AgentMonitorLocalSQLiteReader.orderedColumn(
                        "updated_at",
                        existing: tasksExisting
                    ),
                    limit: max(512, maxSessions * 8)
                ) ?? []
                for row in rows {
                    guard let taskID = row.text("task_id") else {
                        continue
                    }
                    let task = AgentMonitorLocalZCodeTask(
                        taskID: taskID,
                        title: row.text("title"),
                        taskStatus: row.text("task_status"),
                        updatedAtMs: row.timestampMs("updated_at"),
                        rootPath: row.text("root_path"),
                        projectID: row.text("project_id"),
                        titleOverridden: row.trueFlag("title_overridden"),
                        cliTitle: row.text("cli_title"),
                        cliLastOutcome: row.text("cli_last_outcome"),
                        worktreeRoot: row.text("worktree_root")
                    )
                    if let existing = index.tasks[taskID],
                       let oldUpdated = existing.updatedAtMs,
                       let newUpdated = task.updatedAtMs,
                       oldUpdated > newUpdated {
                        continue
                    }
                    index.tasks[taskID] = task
                    if let projectID = task.projectID {
                        if let rootPath = task.rootPath {
                            index.projectRoots.append((projectID, rootPath))
                        }
                        if let worktreeRoot = task.worktreeRoot {
                            index.projectRoots.append((projectID, worktreeRoot))
                        }
                    }
                }
                if !allowTitleRead,
                   !context.hideSessionTitles,
                   tasksExisting.contains("title_overridden") {
                    let explicitRows = AgentMonitorLocalSQLiteReader.fetch(
                        from: database,
                        table: "tasks",
                        existing: tasksExisting,
                        whitelist: ["task_id", "title", "cli_title"],
                        required: ["task_id"],
                        whereSQL: "COALESCE(CAST(\(AgentMonitorLocalSQLiteReader.quoteIdentifier("title_overridden")) AS INTEGER), 0) <> 0",
                        limit: max(256, maxSessions * 4)
                    ) ?? []
                    for row in explicitRows {
                        guard let taskID = row.text("task_id"),
                              var task = index.tasks[taskID] else {
                            continue
                        }
                        task.title = row.text("title")
                        task.cliTitle = row.text("cli_title")
                        index.tasks[taskID] = task
                    }
                }
            }
            return index
        }
    }

    private func loadExplicitSessionTitles(
        database: OpaquePointer,
        existing: Set<String>,
        sessionIDs: [String]
    ) -> [String: String] {
        guard !sessionIDs.isEmpty,
              existing.contains("id"),
              existing.contains("title"),
              existing.contains("title_source") else {
            return [:]
        }
        let idColumn = AgentMonitorLocalSQLiteReader.quoteIdentifier("id")
        let sourceColumn = AgentMonitorLocalSQLiteReader.quoteIdentifier("title_source")
        let literals = sessionIDs.prefix(256).map {
            "'" + $0.replacingOccurrences(of: "'", with: "''") + "'"
        }
        let whereSQL = "\(idColumn) IN (\(literals.joined(separator: ", "))) "
            + "AND LOWER(TRIM(COALESCE(CAST(\(sourceColumn) AS TEXT), ''))) "
            + "IN ('user', 'custom', 'manual', 'override')"
        let rows = AgentMonitorLocalSQLiteReader.fetch(
            from: database,
            table: "session",
            existing: existing,
            whitelist: ["id", "title"],
            required: ["id"],
            whereSQL: whereSQL,
            limit: 256
        ) ?? []
        var titles: [String: String] = [:]
        for row in rows {
            if let id = row.text("id"), let title = row.text("title") {
                titles[id] = title
            }
        }
        return titles
    }

    private func resolveProject(
        projectID: String?,
        sessionPath: String?,
        index: AgentMonitorLocalZCodeIndex
    ) -> (id: String?, name: String?) {
        if let projectID, let name = index.projectNames[projectID] {
            return (projectID, name)
        }
        if let normalizedPath = AgentMonitorAdapterSanitizer.normalizedPath(sessionPath) {
            var best: (projectID: String, path: String)?
            for root in index.projectRoots {
                guard let normalizedRoot = AgentMonitorAdapterSanitizer.normalizedPath(root.path) else {
                    continue
                }
                let matches = normalizedPath == normalizedRoot
                    || (normalizedRoot != "/" && normalizedPath.hasPrefix(normalizedRoot + "/"))
                guard matches else {
                    continue
                }
                if let currentBest = best,
                   currentBest.path.utf8.count >= normalizedRoot.utf8.count {
                    continue
                }
                best = (root.projectID, normalizedRoot)
            }
            if let best {
                return (best.projectID, index.projectNames[best.projectID])
            }
        }
        if let projectID {
            return (projectID, index.projectNames[projectID])
        }
        return (nil, nil)
    }
}

// MARK: - MiniMax Code

struct AgentMonitorMiniMaxCodeAdapter: AgentMonitorReadOnlySourceAdapter {
    let source: AgentMonitorSource = .minimaxCode
    private let homeOverride: URL?
    private let databaseOverride: URL?
    private let maxSessions: Int

    init(
        homeOverride: URL? = nil,
        databaseOverride: URL? = nil,
        maxSessions: Int = 64
    ) {
        self.homeOverride = homeOverride
        self.databaseOverride = databaseOverride
        self.maxSessions = max(1, maxSessions)
    }

    init(databaseURL: URL, maxSessions: Int = 64) {
        self.init(databaseOverride: databaseURL, maxSessions: maxSessions)
    }

    func collect(context: AgentMonitorAdapterContext) -> AgentMonitorAdapterOutput {
        let databaseURL = databaseOverride ?? resolveDatabaseURL(context: context)
        guard let result = AgentMonitorReadOnlySQLite.withDatabase(
            at: databaseURL,
            { database in
                scan(database: database, context: context)
            }
        ) else {
            return output(
                context: context,
                healthStatus: "offline",
                healthConfidence: "unknown",
                detail: "MiniMax Code 数据库不可读或未安装",
                records: []
            )
        }
        if let issue = result.issue {
            return output(
                context: context,
                healthStatus: "degraded",
                healthConfidence: result.records.isEmpty ? "unknown" : "reported",
                detail: issue,
                records: result.records
            )
        }
        return output(
            context: context,
            healthStatus: "ok",
            healthConfidence: result.records.isEmpty ? "unknown" : "reported",
            detail: "MiniMax Code SQLite 元数据只读采集",
            records: result.records
        )
    }

    private func output(
        context: AgentMonitorAdapterContext,
        healthStatus: String,
        healthConfidence: String,
        detail: String,
        records: [AgentMonitorAdapterRecord]
    ) -> AgentMonitorAdapterOutput {
        AgentMonitorAdapterOutput(
            health: AgentMonitorAdapterHealth(
                source: source,
                status: healthStatus,
                hostVersion: "MiniMax Code",
                coverage: AgentMonitorLocalCoverage.sqlite,
                confidence: healthConfidence,
                observedAtMs: context.nowMs,
                detail: detail
            ),
            records: records
        )
    }

    private func resolveDatabaseURL(context: AgentMonitorAdapterContext) -> URL {
        if let env = context.environment["MINIMAX_CODE_HOME"] ?? context.environment["MINIMAX_HOME"],
           env.hasPrefix("/") {
            return URL(fileURLWithPath: env, isDirectory: true)
                .appendingPathComponent("v2/sqlite/runtime-state.sqlite")
        }
        let base = homeOverride ?? context.homeDirectory
        let direct = base.appendingPathComponent("v2/sqlite/runtime-state.sqlite")
        let nested = base
            .appendingPathComponent(".minimax", isDirectory: true)
            .appendingPathComponent("v2/sqlite/runtime-state.sqlite")
        if homeOverride != nil,
           FileManager.default.fileExists(atPath: direct.path),
           !FileManager.default.fileExists(atPath: nested.path) {
            return direct
        }
        return nested
    }

    private struct ScanResult {
        let issue: String?
        let records: [AgentMonitorAdapterRecord]
    }

    private struct Candidate {
        let activityMs: UInt64
        let order: Int
        let record: AgentMonitorAdapterRecord
    }

    private func scan(
        database: OpaquePointer,
        context: AgentMonitorAdapterContext
    ) -> ScanResult {
        guard let existing = AgentMonitorLocalSQLiteReader.schema(
            for: "local_runtime_sessions",
            in: database
        ) else {
            return ScanResult(
                issue: "MiniMax Code 会话表不可用",
                records: []
            )
        }
        guard existing.contains("session_id") else {
            return ScanResult(
                issue: "MiniMax Code 会话表缺少必要字段 session_id",
                records: []
            )
        }

        var whitelist = [
            "session_id", "project_id", "parent_session_id", "status",
            "created_at_ms", "updated_at_ms", "archived", "session_kind",
            "session_type", "visibility", "workspace_dir", "project_workspace_dir"
        ]
        if context.allowToolDisplayTitles && !context.hideSessionTitles {
            whitelist.append("title")
        }
        var predicates: [String] = []
        if existing.contains("parent_session_id") {
            let column = AgentMonitorLocalSQLiteReader.quoteIdentifier("parent_session_id")
            predicates.append(
                "(\(column) IS NULL OR TRIM(CAST(\(column) AS TEXT)) = '')"
            )
        }
        if existing.contains("archived") {
            let column = AgentMonitorLocalSQLiteReader.quoteIdentifier("archived")
            predicates.append("COALESCE(CAST(\(column) AS INTEGER), 0) = 0")
        }
        if existing.contains("visibility") {
            let column = AgentMonitorLocalSQLiteReader.quoteIdentifier("visibility")
            predicates.append(
                "LOWER(TRIM(COALESCE(CAST(\(column) AS TEXT), ''))) <> 'hidden'"
            )
        }
        let whereSQL = predicates.isEmpty ? nil : predicates.joined(separator: " AND ")
        let orderSQL = AgentMonitorLocalSQLiteReader.orderedColumn(
            "updated_at_ms",
            existing: existing
        ) ?? AgentMonitorLocalSQLiteReader.orderedColumn(
            "created_at_ms",
            existing: existing
        )
        guard let rows = AgentMonitorLocalSQLiteReader.fetch(
            from: database,
            table: "local_runtime_sessions",
            existing: existing,
            whitelist: whitelist,
            required: ["session_id"],
            whereSQL: whereSQL,
            orderBySQL: orderSQL,
            limit: max(256, maxSessions * 4)
        ) else {
            return ScanResult(
                issue: "MiniMax Code SQLite 读取失败或忙碌",
                records: []
            )
        }

        let loadedProjects = loadProjects(database: database)
        let projects = loadedProjects ?? []
        let projectsByID = Dictionary(
            projects.compactMap { project -> (String, AgentMonitorLocalProjectInfo)? in
                guard let id = project.id else {
                    return nil
                }
                return (id, project)
            },
            uniquingKeysWith: { first, second in
                first.updatedAtMs >= second.updatedAtMs ? first : second
            }
        )
        let projectPaths = projects
            .filter {
                $0.workspacePath != nil
                    && AgentMonitorAdapterSanitizer.normalizedPath($0.workspacePath) != nil
            }
            .sorted {
                ($0.workspacePath?.utf8.count ?? 0) > ($1.workspacePath?.utf8.count ?? 0)
            }
        let loadedAgentStates = loadAgentStates(database: database)
        let agentStates = loadedAgentStates ?? [:]

        var candidates: [Candidate] = []
        for row in rows {
            guard let sessionID = row.text("session_id") else {
                continue
            }
            if row.text("parent_session_id") != nil {
                continue
            }
            if row.trueFlag("archived") {
                continue
            }
            if row.text("visibility")?.lowercased() == "hidden" {
                continue
            }
            if AgentMonitorLocalPhase.isSubagentKind(row.text("session_kind"))
                || AgentMonitorLocalPhase.isSubagentKind(row.text("session_type")) {
                continue
            }
            guard let activityMs = row.firstTimestamp(
                ["updated_at_ms", "created_at_ms"]
            ) else {
                continue
            }

            let sessionProjectID = row.text("project_id")
            let workspaceDir = row.text("workspace_dir")
            let projectWorkspaceDir = row.text("project_workspace_dir")
            let pathMatch = resolveProjectByPath(
                workspaceDir: workspaceDir ?? projectWorkspaceDir,
                projectPaths: projectPaths
            )
            let directProject = sessionProjectID.flatMap { projectsByID[$0] }
            let matchedProject = directProject ?? pathMatch
            let explicitProjectName = matchedProject?.name
            let projectLabel = AgentMonitorAdapterSanitizer.projectLabel(
                explicit: explicitProjectName,
                fallbackPath: workspaceDir
                    ?? projectWorkspaceDir
                    ?? matchedProject?.workspacePath,
                allowToolDisplayTitles: false
            )
            let projectIdentity = sessionProjectID
                ?? workspaceDir
                ?? projectWorkspaceDir
                ?? matchedProject?.id
                ?? sessionID
            let taskLabel = AgentMonitorAdapterSanitizer.toolSessionLabel(
                row.text("title"),
                allowToolDisplayTitles: context.allowToolDisplayTitles,
                hideSessionTitles: context.hideSessionTitles
            )

            let status = row.text("status")?.lowercased() ?? ""
            let stateOutcome = agentStates[sessionID]?.outcome
            let outcomePhase = AgentMonitorLocalPhase.terminal(stateOutcome)
            let age = AgentMonitorLocalTime.ageMs(
                nowMs: context.nowMs,
                timestampMs: activityMs
            )
            let phase: String
            let stale: Bool
            switch status {
            case "started", "running", "active":
                if age <= AgentMonitorLocalTime.freshWindowMs {
                    phase = "running"
                    stale = false
                } else {
                    phase = "stopped_unconfirmed"
                    stale = true
                }
            case "error", "failed", "failure":
                phase = "failed"
                stale = false
            case "aborted", "interrupted", "cancelled", "canceled":
                phase = "cancelled"
                stale = false
            case "completed", "complete", "succeeded", "success":
                phase = "completed"
                stale = false
            case "idle", "":
                phase = outcomePhase ?? "loaded"
                stale = false
            default:
                phase = outcomePhase ?? "loaded"
                stale = false
            }
            if phase != "running",
               age > AgentMonitorLocalTime.terminalRetentionMs {
                continue
            }

            let record = AgentMonitorAdapterRecord(
                source: source,
                hostAlias: context.hostAlias,
                sessionRawID: sessionID,
                turnRawID: "minimax_code",
                projectIdentity: projectIdentity,
                projectLabel: projectLabel,
                taskLabel: taskLabel,
                phase: phase,
                confidence: "reported",
                coverage: AgentMonitorLocalCoverage.sqlite,
                updatedAtMs: activityMs,
                lastProgressAtMs: activityMs,
                nowMs: context.nowMs,
                stale: stale
            )
            candidates.append(
                Candidate(
                    activityMs: activityMs,
                    order: candidates.count,
                    record: record
                )
            )
        }

        candidates.sort {
            if $0.activityMs != $1.activityMs {
                return $0.activityMs > $1.activityMs
            }
            return $0.order < $1.order
        }
        let metadataIssue: String?
        if loadedProjects == nil && loadedAgentStates == nil {
            metadataIssue = "MiniMax Code 项目与状态元数据表不完整"
        } else if loadedProjects == nil {
            metadataIssue = "MiniMax Code 项目元数据表不完整"
        } else if loadedAgentStates == nil {
            metadataIssue = "MiniMax Code 会话状态元数据表不完整"
        } else {
            metadataIssue = nil
        }
        return ScanResult(
            issue: metadataIssue,
            records: candidates.prefix(maxSessions).map(\.record)
        )
    }

    private func loadProjects(
        database: OpaquePointer
    ) -> [AgentMonitorLocalProjectInfo]? {
        guard let existing = AgentMonitorLocalSQLiteReader.schema(
            for: "local_runtime_projects",
            in: database
        ), existing.contains("project_id"), existing.contains("display_name") else {
            return nil
        }
        guard let rows = AgentMonitorLocalSQLiteReader.fetch(
            from: database,
            table: "local_runtime_projects",
            existing: existing,
            whitelist: [
                "project_id", "display_name", "workspace_dir",
                "latest_activity_at_ms"
            ],
            limit: 512
        ) else {
            return nil
        }
        return rows.map { row in
            AgentMonitorLocalProjectInfo(
                id: row.text("project_id"),
                name: row.text("display_name"),
                workspacePath: row.text("workspace_dir"),
                updatedAtMs: row.timestampMs("latest_activity_at_ms") ?? 0
            )
        }
    }

    private func loadAgentStates(
        database: OpaquePointer
    ) -> [String: AgentMonitorLocalMiniMaxState]? {
        guard let existing = AgentMonitorLocalSQLiteReader.schema(
            for: "local_runtime_session_agent_state",
            in: database
        ), existing.contains("session_id"), existing.contains("terminal_outcome") else {
            return nil
        }
        guard let rows = AgentMonitorLocalSQLiteReader.fetch(
            from: database,
            table: "local_runtime_session_agent_state",
            existing: existing,
            whitelist: ["session_id", "terminal_outcome", "updated_at_ms"],
            orderBySQL: AgentMonitorLocalSQLiteReader.orderedColumn(
                "updated_at_ms",
                existing: existing
            ),
            limit: max(512, maxSessions * 8)
        ) else {
            return nil
        }
        var states: [String: AgentMonitorLocalMiniMaxState] = [:]
        for row in rows {
            guard let sessionID = row.text("session_id") else {
                continue
            }
            let updatedAt = row.timestampMs("updated_at_ms") ?? 0
            if let existing = states[sessionID],
               existing.updatedAtMs > updatedAt {
                continue
            }
            states[sessionID] = AgentMonitorLocalMiniMaxState(
                outcome: row.text("terminal_outcome"),
                updatedAtMs: updatedAt
            )
        }
        return states
    }

    private func resolveProjectByPath(
        workspaceDir: String?,
        projectPaths: [AgentMonitorLocalProjectInfo]
    ) -> AgentMonitorLocalProjectInfo? {
        guard let normalizedPath = AgentMonitorAdapterSanitizer.normalizedPath(workspaceDir) else {
            return nil
        }
        for project in projectPaths {
            guard let rawPath = project.workspacePath,
                  let root = AgentMonitorAdapterSanitizer.normalizedPath(rawPath) else {
                continue
            }
            if normalizedPath == root
                || (root != "/" && normalizedPath.hasPrefix(root + "/")) {
                return project
            }
        }
        return nil
    }
}

// MARK: - Cursor

struct AgentMonitorCursorAdapter: AgentMonitorReadOnlySourceAdapter {
    let source: AgentMonitorSource = .cursor
    private let homeOverride: URL?
    private let stateDatabaseOverride: URL?
    private let conversationSearchOverride: URL?
    private let maxSessions: Int

    init(
        homeOverride: URL? = nil,
        stateDatabaseOverride: URL? = nil,
        conversationSearchOverride: URL? = nil,
        maxSessions: Int = 64
    ) {
        self.homeOverride = homeOverride
        self.stateDatabaseOverride = stateDatabaseOverride
        self.conversationSearchOverride = conversationSearchOverride
        self.maxSessions = max(1, maxSessions)
    }

    init(
        stateDatabaseURL: URL,
        conversationSearchURL: URL? = nil,
        maxSessions: Int = 64
    ) {
        self.init(
            stateDatabaseOverride: stateDatabaseURL,
            conversationSearchOverride: conversationSearchURL,
            maxSessions: maxSessions
        )
    }

    func collect(context: AgentMonitorAdapterContext) -> AgentMonitorAdapterOutput {
        let paths = resolvePaths(context: context)
        guard let result = AgentMonitorReadOnlySQLite.withDatabase(
            at: paths.state,
            { database in
                scan(
                    database: database,
                    conversationSearchURL: paths.conversationSearch,
                    context: context
                )
            }
        ) else {
            return output(
                context: context,
                healthStatus: "offline",
                healthConfidence: "unknown",
                detail: "Cursor 数据库不可读或未安装",
                records: []
            )
        }
        if let issue = result.issue {
            return output(
                context: context,
                healthStatus: "degraded",
                healthConfidence: "unknown",
                detail: issue,
                records: result.records
            )
        }
        return output(
            context: context,
            healthStatus: "degraded",
            healthConfidence: result.records.isEmpty ? "unknown" : "reported",
            detail: "Cursor 活动状态需启用只读 Hook；当前仅投影会话元数据",
            records: result.records
        )
    }

    private func output(
        context: AgentMonitorAdapterContext,
        healthStatus: String,
        healthConfidence: String,
        detail: String,
        records: [AgentMonitorAdapterRecord]
    ) -> AgentMonitorAdapterOutput {
        AgentMonitorAdapterOutput(
            health: AgentMonitorAdapterHealth(
                source: source,
                status: healthStatus,
                hostVersion: "Cursor",
                coverage: AgentMonitorLocalCoverage.cursor,
                confidence: healthConfidence,
                observedAtMs: context.nowMs,
                detail: detail
            ),
            records: records
        )
    }

    private func resolvePaths(
        context: AgentMonitorAdapterContext
    ) -> (state: URL, conversationSearch: URL) {
        if let stateDatabaseOverride {
            let search = conversationSearchOverride
                ?? stateDatabaseOverride
                    .deletingLastPathComponent()
                    .appendingPathComponent("conversation-search.db")
            return (stateDatabaseOverride, search)
        }
        if let envState = context.environment["CURSOR_STATE_DB"], envState.hasPrefix("/") {
            let state = URL(fileURLWithPath: envState)
            let search: URL
            if let envSearch = context.environment["CURSOR_CONVERSATION_SEARCH_DB"],
               envSearch.hasPrefix("/") {
                search = URL(fileURLWithPath: envSearch)
            } else if let override = conversationSearchOverride {
                search = override
            } else {
                search = state
                    .deletingLastPathComponent()
                    .appendingPathComponent("conversation-search.db")
            }
            return (state, search)
        }

        let base = homeOverride ?? context.homeDirectory
        let directState = base.appendingPathComponent("state.vscdb")
        let directSearch = base.appendingPathComponent("conversation-search.db")
        let nestedState = base
            .appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        let nestedSearch = base
            .appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/conversation-search.db")
        let appDirectState = base
            .appendingPathComponent("User/globalStorage/state.vscdb")
        let appDirectSearch = base
            .appendingPathComponent("User/globalStorage/conversation-search.db")

        let state: URL
        let defaultSearch: URL
        if homeOverride != nil,
           FileManager.default.fileExists(atPath: directState.path),
           !FileManager.default.fileExists(atPath: nestedState.path) {
            state = directState
            defaultSearch = directSearch
        } else if homeOverride != nil,
                  FileManager.default.fileExists(atPath: appDirectState.path),
                  !FileManager.default.fileExists(atPath: nestedState.path) {
            state = appDirectState
            defaultSearch = appDirectSearch
        } else {
            state = nestedState
            defaultSearch = nestedSearch
        }
        return (state, conversationSearchOverride ?? defaultSearch)
    }

    private struct ScanResult {
        let issue: String?
        let records: [AgentMonitorAdapterRecord]
    }

    private struct Candidate {
        let activityMs: UInt64
        let order: Int
        let record: AgentMonitorAdapterRecord
    }

    private func scan(
        database: OpaquePointer,
        conversationSearchURL: URL,
        context: AgentMonitorAdapterContext
    ) -> ScanResult {
        guard let existing = AgentMonitorLocalSQLiteReader.schema(
            for: "composerHeaders",
            in: database
        ) else {
            return ScanResult(
                issue: "Cursor composerHeaders 表不可用",
                records: []
            )
        }
        guard existing.contains("composerId") else {
            return ScanResult(
                issue: "Cursor composerHeaders 表缺少必要字段 composerId",
                records: []
            )
        }

        let whitelist = [
            "composerId", "workspaceId", "createdAt", "lastUpdatedAt",
            "isArchived", "isSubagent"
        ]
        var predicates: [String] = []
        if existing.contains("isArchived") {
            let column = AgentMonitorLocalSQLiteReader.quoteIdentifier("isArchived")
            predicates.append("COALESCE(CAST(\(column) AS INTEGER), 0) = 0")
        }
        if existing.contains("isSubagent") {
            let column = AgentMonitorLocalSQLiteReader.quoteIdentifier("isSubagent")
            predicates.append("COALESCE(CAST(\(column) AS INTEGER), 0) = 0")
        }
        let whereSQL = predicates.isEmpty ? nil : predicates.joined(separator: " AND ")
        let orderSQL = AgentMonitorLocalSQLiteReader.orderedExpression(
            columns: ["lastUpdatedAt", "createdAt"],
            existing: existing
        )
        guard let rows = AgentMonitorLocalSQLiteReader.fetch(
            from: database,
            table: "composerHeaders",
            existing: existing,
            whitelist: whitelist,
            required: ["composerId"],
            whereSQL: whereSQL,
            orderBySQL: orderSQL,
            limit: max(256, maxSessions * 4)
        ) else {
            return ScanResult(
                issue: "Cursor SQLite 读取失败或忙碌",
                records: []
            )
        }

        let titles = context.allowToolDisplayTitles && !context.hideSessionTitles
            ? loadConversationTitles(at: conversationSearchURL)
            : [:]
        var candidates: [Candidate] = []
        for row in rows {
            guard let composerID = row.text("composerId") else {
                continue
            }
            if row.trueFlag("isArchived") || row.trueFlag("isSubagent") {
                continue
            }
            guard let activityMs = row.firstTimestamp(["lastUpdatedAt", "createdAt"]) else {
                continue
            }
            let age = AgentMonitorLocalTime.ageMs(
                nowMs: context.nowMs,
                timestampMs: activityMs
            )
            guard age <= AgentMonitorLocalTime.cursorRetentionMs else {
                continue
            }

            let workspaceID = row.text("workspaceId")
            let taskLabel = AgentMonitorAdapterSanitizer.toolSessionLabel(
                titles[composerID],
                allowToolDisplayTitles: context.allowToolDisplayTitles,
                hideSessionTitles: context.hideSessionTitles
            )
            let record = AgentMonitorAdapterRecord(
                source: source,
                hostAlias: context.hostAlias,
                sessionRawID: composerID,
                turnRawID: "cursor",
                projectIdentity: workspaceID ?? composerID,
                projectLabel: nil,
                taskLabel: taskLabel,
                phase: "loaded",
                confidence: "unknown",
                coverage: AgentMonitorLocalCoverage.cursor,
                updatedAtMs: activityMs,
                lastProgressAtMs: activityMs,
                nowMs: context.nowMs,
                stale: false
            )
            candidates.append(
                Candidate(
                    activityMs: activityMs,
                    order: candidates.count,
                    record: record
                )
            )
        }

        candidates.sort {
            if $0.activityMs != $1.activityMs {
                return $0.activityMs > $1.activityMs
            }
            return $0.order < $1.order
        }
        return ScanResult(
            issue: nil,
            records: candidates.prefix(maxSessions).map(\.record)
        )
    }

    private func loadConversationTitles(at url: URL) -> [String: String] {
        AgentMonitorReadOnlySQLite.withDatabase(at: url) { database in
            guard let existing = AgentMonitorLocalSQLiteReader.schema(
                for: "conversations",
                in: database
            ), let rows = AgentMonitorLocalSQLiteReader.fetch(
                from: database,
                table: "conversations",
                existing: existing,
                whitelist: ["id", "title", "updated_at", "is_archived"],
                required: ["id"],
                orderBySQL: AgentMonitorLocalSQLiteReader.orderedColumn(
                    "updated_at",
                    existing: existing
                ),
                limit: 512
            ) else {
                return [:]
            }
            var titles: [String: String] = [:]
            for row in rows {
                guard let id = row.text("id"),
                      let title = row.text("title") else {
                    continue
                }
                if row.trueFlag("is_archived") {
                    continue
                }
                titles[id] = title
            }
            return titles
        } ?? [:]
    }
}

// MARK: - TRAE

struct AgentMonitorTraeAdapter: AgentMonitorReadOnlySourceAdapter {
    let source: AgentMonitorSource = .trae
    private let homeOverride: URL?
    private let applicationDirectoriesOverride: [URL]?
    private let hookFilesOverride: [URL]?

    init(
        homeOverride: URL? = nil,
        applicationDirectoriesOverride: [URL]? = nil,
        hookFilesOverride: [URL]? = nil
    ) {
        self.homeOverride = homeOverride
        self.applicationDirectoriesOverride = applicationDirectoriesOverride
        self.hookFilesOverride = hookFilesOverride
    }

    func collect(context: AgentMonitorAdapterContext) -> AgentMonitorAdapterOutput {
        let home = homeOverride ?? context.homeDirectory
        let fileManager = FileManager.default
        let defaultHookFiles: [URL]
        if homeOverride != nil,
           home.lastPathComponent == ".trae-cn" || home.lastPathComponent == ".trae" {
            defaultHookFiles = [home.appendingPathComponent("hooks.json")]
        } else {
            defaultHookFiles = [
                home.appendingPathComponent(".trae-cn/hooks.json"),
                home.appendingPathComponent(".trae/hooks.json")
            ]
        }
        let hookFiles = hookFilesOverride ?? defaultHookFiles
        if hookFiles.contains(where: { fileManager.fileExists(atPath: $0.path) }) {
            return AgentMonitorAdapterOutput(
                health: AgentMonitorAdapterHealth(
                    source: source,
                    status: "degraded",
                    hostVersion: "TRAE Hooks",
                    coverage: AgentMonitorLocalCoverage.traeHooks,
                    confidence: "unknown",
                    observedAtMs: context.nowMs,
                    detail: "TRAE 会话列表需只读 Hook 事件；主库不可明文读取"
                ),
                records: []
            )
        }

        let applicationDirectories = applicationDirectoriesOverride ?? [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true)
        ]
        let appNames = ["TRAE.app", "TRAE CN.app"]
        let hasApplication = applicationDirectories.contains { directory in
            appNames.contains {
                fileManager.fileExists(
                    atPath: directory.appendingPathComponent($0).path
                )
            }
        }
        if hasApplication {
            return AgentMonitorAdapterOutput(
                health: AgentMonitorAdapterHealth(
                    source: source,
                    status: "degraded",
                    hostVersion: "TRAE",
                    coverage: AgentMonitorLocalCoverage.traeApp,
                    confidence: "unknown",
                    observedAtMs: context.nowMs,
                    detail: "TRAE 已安装但未启用只读 Hook"
                ),
                records: []
            )
        }

        return AgentMonitorAdapterOutput(
            health: AgentMonitorAdapterHealth(
                source: source,
                status: "offline",
                hostVersion: "TRAE",
                coverage: AgentMonitorLocalCoverage.traeHooks,
                confidence: "unknown",
                observedAtMs: context.nowMs,
                detail: "未检测到 TRAE 或只读 Hook"
            ),
            records: []
        )
    }
}
