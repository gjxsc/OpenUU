import CryptoKit
import Foundation
import SQLite3

struct AgentMonitorCodexMetadata: Equatable, Sendable {
    let projectName: String?
    let taskName: String?

    var isEmpty: Bool {
        projectName == nil && taskName == nil
    }
}

enum AgentMonitorSafeLabelValidation: Equatable, Sendable {
    case absent
    case valid(String)
    case invalid
}

struct AgentMonitorCodexMetadataStore: Sendable {
    static let defaultMaxLabelBytes = 120
    static let defaultBusyTimeoutMilliseconds: Int32 = 150

    let databaseURL: URL
    let maxLabelBytes: Int
    let busyTimeoutMilliseconds: Int32

    init(
        databaseURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/state_5.sqlite"),
        maxLabelBytes: Int = AgentMonitorCodexMetadataStore.defaultMaxLabelBytes,
        busyTimeoutMilliseconds: Int32 = AgentMonitorCodexMetadataStore
            .defaultBusyTimeoutMilliseconds
    ) {
        self.databaseURL = databaseURL
        self.maxLabelBytes = max(1, maxLabelBytes)
        self.busyTimeoutMilliseconds = max(0, busyTimeoutMilliseconds)
    }

    static func canonicalSessionID(forSessionStem stem: String) -> String {
        let digest = SHA256.hash(data: Data("session|\(stem)".utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return "session:\(hex)"
    }

    func metadata(forSessionIdentifier identifier: String) -> AgentMonitorCodexMetadata? {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        return metadataBySessionKey()[trimmed]
    }

    func metadata(
        forSessionIdentifiers identifiers: [String]
    ) -> [String: AgentMonitorCodexMetadata] {
        let index = metadataBySessionKey()
        var result: [String: AgentMonitorCodexMetadata] = [:]
        for identifier in identifiers {
            let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let metadata = index[trimmed] else {
                continue
            }
            result[identifier] = metadata
        }
        return result
    }

    func nonUserSessionIdentifiers(
        in identifiers: [String]
    ) -> Set<String> {
        guard !identifiers.isEmpty else {
            return []
        }
        let nonUserKeys = nonUserSessionKeySet()
        guard !nonUserKeys.isEmpty else {
            return []
        }
        var matched = Set<String>()
        for identifier in identifiers {
            let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, nonUserKeys.contains(trimmed) {
                matched.insert(identifier)
            }
        }
        return matched
    }

    static func isNonUserThread(
        threadSource: String,
        source: String
    ) -> Bool {
        let normalizedThreadSource = threadSource
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        if !normalizedThreadSource.isEmpty {
            if normalizedThreadSource == "guardian_review"
                || normalizedThreadSource == "subagent"
                || normalizedThreadSource == "subagent_child"
                || normalizedThreadSource == "review"
                || normalizedThreadSource == "compact"
                || normalizedThreadSource == "memory_consolidation"
                || normalizedThreadSource.contains("guardian")
                || normalizedThreadSource.contains("subagent")
            {
                return true
            }
        }
        let normalizedSource = source
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if !normalizedSource.isEmpty {
            if normalizedSource.contains("\"subagent\"")
                || normalizedSource.contains("subagent")
                || normalizedSource.contains("guardian")
            {
                return true
            }
        }
        return false
    }

    static func sanitizeLabel(
        _ raw: String?,
        maxUTF8Bytes: Int = AgentMonitorCodexMetadataStore.defaultMaxLabelBytes
    ) -> String? {
        guard let raw else {
            return nil
        }
        let limit = max(1, maxUTF8Bytes)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else {
            return nil
        }
        guard !looksLikePathOrURL(trimmed) else {
            return nil
        }

        var cleanedScalars: [Unicode.Scalar] = []
        var previousWasSpace = false
        let forbiddenPunctuation = Set("/\\<>\"'`".unicodeScalars)
        for character in trimmed.precomposedStringWithCanonicalMapping {
            for scalar in character.unicodeScalars {
                switch scalar.properties.generalCategory {
                case .control, .lineSeparator, .paragraphSeparator, .spaceSeparator:
                    if !previousWasSpace {
                        cleanedScalars.append(" ")
                        previousWasSpace = true
                    }
                    continue
                case .format:
                    if scalar.value == 0x200D {
                        cleanedScalars.append(scalar)
                    }
                    continue
                default:
                    break
                }

                if scalar == ":" || forbiddenPunctuation.contains(scalar) {
                    if !previousWasSpace {
                        cleanedScalars.append(" ")
                        previousWasSpace = true
                    }
                    continue
                }

                cleanedScalars.append(scalar)
                previousWasSpace = scalar.properties.isWhitespace
            }
        }
        let cleaned = String(String.UnicodeScalarView(cleanedScalars))

        let normalized = cleaned
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ·"))

        guard !normalized.isEmpty else {
            return nil
        }
        let candidate: String
        if normalized.utf8.count <= limit {
            candidate = normalized
        } else {
            guard let truncated = truncateUTF8(normalized, maxBytes: limit) else {
                return nil
            }
            candidate = truncated
        }
        guard case .valid(let validated) = validateDisplayLabel(
            candidate,
            maxUTF8Bytes: limit
        ) else {
            return nil
        }
        return validated
    }

    static func validateDisplayLabel(
        _ raw: String?,
        maxUTF8Bytes: Int = AgentMonitorCodexMetadataStore.defaultMaxLabelBytes
    ) -> AgentMonitorSafeLabelValidation {
        guard let raw else {
            return .absent
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .absent
        }
        guard trimmed == raw, raw.utf8.count <= max(1, maxUTF8Bytes) else {
            return .invalid
        }
        guard !looksLikePathOrURL(raw) else {
            return .invalid
        }
        let forbiddenPunctuation = Set("/\\<>\"'`".unicodeScalars)
        for scalar in raw.unicodeScalars {
            if scalar.value == 0x200D {
                continue
            }
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator, .format:
                return .invalid
            default:
                break
            }
            if forbiddenPunctuation.contains(scalar) {
                return .invalid
            }
        }
        return .valid(raw)
    }
}

private extension AgentMonitorCodexMetadataStore {
    struct ProjectRoot {
        let path: String
        let name: String
    }

    struct ThreadRow {
        let id: String
        let name: String
        let cwd: String
        let rolloutPath: String
        let threadSource: String
        let source: String
        let agentNickname: String
        let agentRole: String
        let projectID: String
    }

    static func looksLikePathOrURL(_ value: String) -> Bool {
        let lowered = value.lowercased()
        if lowered.hasPrefix("/")
            || lowered.hasPrefix("~/")
            || lowered.hasPrefix("./")
            || lowered.hasPrefix("../")
            || lowered.hasPrefix("\\\\")
            || lowered.hasPrefix("file:")
            || lowered.hasPrefix("http://")
            || lowered.hasPrefix("https://")
            || lowered.hasPrefix("ssh://")
            || lowered.hasPrefix("sftp://")
        {
            return true
        }
        if lowered.count >= 3 {
            let chars = Array(lowered.prefix(3))
            if chars[0].isLetter, chars[1] == ":", chars[2] == "/" || chars[2] == "\\" {
                return true
            }
        }
        for marker in [
            "/users/",
            "/home/",
            "/private/",
            "/tmp/",
            "/var/",
            "/volumes/",
            "/applications/",
            "/library/",
            "/etc/",
            "/opt/",
            ":\\",
            ":/",
            "\\users\\",
            "\\home\\",
            "\\private\\",
            "\\tmp\\",
            "\\var\\",
            "\\volumes\\",
            "../",
            "..\\",
        ] where lowered.contains(marker) {
            return true
        }
        return false
    }

    static func truncateUTF8(_ value: String, maxBytes: Int) -> String? {
        guard maxBytes > 0 else {
            return nil
        }
        if value.utf8.count <= maxBytes {
            return value
        }
        let ellipsis = "…"
        let ellipsisBytes = ellipsis.utf8.count
        guard maxBytes > ellipsisBytes else {
            var output = ""
            for character in value {
                guard output.utf8.count + character.utf8.count <= maxBytes else {
                    break
                }
                output.append(character)
            }
            return output.isEmpty ? nil : output
        }
        var output = ""
        let contentBudget = maxBytes - ellipsisBytes
        for character in value {
            guard output.utf8.count + character.utf8.count <= contentBudget else {
                break
            }
            output.append(character)
        }
        let trimmed = output.trimmingCharacters(in: CharacterSet(charactersIn: " ·"))
        guard !trimmed.isEmpty else {
            return nil
        }
        return trimmed + ellipsis
    }

    static func normalizedFilesystemPath(_ raw: String?) -> String? {
        guard let raw else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/"), !trimmed.contains("\0") else {
            return nil
        }
        var normalized = trimmed
        while normalized.count > 1, normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }

    static func basename(ofFilesystemPath raw: String?) -> String? {
        guard let normalized = normalizedFilesystemPath(raw), normalized != "/" else {
            return nil
        }
        let basename = URL(fileURLWithPath: normalized).lastPathComponent
        guard !basename.isEmpty, basename != ".", basename != "..", basename != "/" else {
            return nil
        }
        return basename
    }

    func metadataBySessionKey() -> [String: AgentMonitorCodexMetadata] {
        var database: OpaquePointer?
        guard sqlite3_open_v2(
            databaseURL.path,
            &database,
            SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX,
            nil
        ) == SQLITE_OK, let database else {
            if let database {
                sqlite3_close(database)
            }
            return [:]
        }
        defer {
            sqlite3_close(database)
        }
        sqlite3_busy_timeout(database, busyTimeoutMilliseconds)
        guard sqlite3_exec(database, "PRAGMA query_only = ON", nil, nil, nil) == SQLITE_OK else {
            return [:]
        }

        let roots = loadProjectRoots(from: database)
        let projectsByID = loadProjects(from: database)
        let threads = loadThreads(from: database)
        var index: [String: AgentMonitorCodexMetadata] = [:]

        for thread in threads {
            guard !thread.id.isEmpty || !thread.rolloutPath.isEmpty else {
                continue
            }
            let taskName = resolveTaskName(for: thread)
            let projectName = resolveProjectName(
                cwd: thread.cwd,
                explicitProjectID: thread.projectID,
                roots: roots,
                projectsByID: projectsByID
            )
            let metadata = AgentMonitorCodexMetadata(
                projectName: projectName,
                taskName: taskName
            )
            guard !metadata.isEmpty else {
                continue
            }

            for key in sessionKeys(
                threadID: thread.id,
                rolloutPath: thread.rolloutPath
            ) {
                if let existing = index[key] {
                    if existing.projectName == nil, metadata.projectName != nil {
                        index[key] = AgentMonitorCodexMetadata(
                            projectName: metadata.projectName,
                            taskName: existing.taskName ?? metadata.taskName
                        )
                    } else if existing.taskName == nil, metadata.taskName != nil {
                        index[key] = AgentMonitorCodexMetadata(
                            projectName: existing.projectName ?? metadata.projectName,
                            taskName: metadata.taskName
                        )
                    }
                } else {
                    index[key] = metadata
                }
            }
        }
        return index
    }

    func nonUserSessionKeySet() -> Set<String> {
        var database: OpaquePointer?
        guard sqlite3_open_v2(
            databaseURL.path,
            &database,
            SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX,
            nil
        ) == SQLITE_OK, let database else {
            if let database {
                sqlite3_close(database)
            }
            return []
        }
        defer {
            sqlite3_close(database)
        }
        sqlite3_busy_timeout(database, busyTimeoutMilliseconds)
        guard sqlite3_exec(database, "PRAGMA query_only = ON", nil, nil, nil) == SQLITE_OK else {
            return []
        }

        let threads = loadThreads(from: database)
        var nonUserKeys = Set<String>()
        for thread in threads {
            guard Self.isNonUserThread(
                threadSource: thread.threadSource,
                source: thread.source
            ) else {
                continue
            }
            for key in sessionKeys(
                threadID: thread.id,
                rolloutPath: thread.rolloutPath
            ) {
                nonUserKeys.insert(key)
            }
        }
        return nonUserKeys
    }

    func resolveTaskName(for thread: ThreadRow) -> String? {
        if let explicitName = Self.sanitizeLabel(
            thread.name,
            maxUTF8Bytes: maxLabelBytes
        ) {
            return explicitName
        }
        guard thread.threadSource
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() == "subagent" else {
            return nil
        }
        if let nickname = Self.sanitizeLabel(
            thread.agentNickname,
            maxUTF8Bytes: maxLabelBytes
        ) {
            return nickname
        }
        return Self.sanitizeLabel(
            thread.agentRole,
            maxUTF8Bytes: maxLabelBytes
        )
    }

    func resolveProjectName(
        cwd rawCWD: String,
        explicitProjectID: String,
        roots: [ProjectRoot],
        projectsByID: [String: String]
    ) -> String? {
        let projectID = explicitProjectID
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !projectID.isEmpty,
           let projectName = projectsByID[projectID],
           let sanitized = Self.sanitizeLabel(
               projectName,
               maxUTF8Bytes: maxLabelBytes
           ) {
            return sanitized
        }
        guard let cwd = Self.normalizedFilesystemPath(rawCWD) else {
            return nil
        }
        var best: ProjectRoot?
        for root in roots where Self.path(cwd, isWithin: root.path) {
            if let current = best {
                if root.path.count > current.path.count {
                    best = root
                }
            } else {
                best = root
            }
        }
        if let matchedName = Self.sanitizeLabel(
            best?.name,
            maxUTF8Bytes: maxLabelBytes
        ) {
            return matchedName
        }
        return Self.sanitizeLabel(
            Self.basename(ofFilesystemPath: cwd),
            maxUTF8Bytes: maxLabelBytes
        )
    }

    static func path(_ candidate: String, isWithin root: String) -> Bool {
        if root == "/" {
            return candidate.hasPrefix("/")
        }
        return candidate == root || candidate.hasPrefix(root + "/")
    }

    func sessionKeys(threadID: String, rolloutPath: String) -> [String] {
        var keys: [String] = []
        let trimmedID = threadID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedID.isEmpty {
            keys.append(trimmedID)
        }
        let trimmedPath = rolloutPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPath.isEmpty {
            let filename = URL(fileURLWithPath: trimmedPath).lastPathComponent
            if !filename.isEmpty {
                keys.append(filename)
                if filename.hasSuffix(".jsonl") {
                    let stem = String(filename.dropLast(".jsonl".count))
                    if !stem.isEmpty {
                        keys.append(stem)
                        keys.append(
                            Self.canonicalSessionID(forSessionStem: stem)
                        )
                    }
                }
            }
        }
        var seen = Set<String>()
        return keys.filter { seen.insert($0).inserted }
    }

    func loadProjectRoots(from database: OpaquePointer) -> [ProjectRoot] {
        let sql = """
            SELECT COALESCE(p.name, ''), COALESCE(r.path, '')
            FROM project_roots AS r
            JOIN projects AS p ON p.id = r.project_id
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement
        else {
            return []
        }
        defer {
            sqlite3_finalize(statement)
        }

        var roots: [ProjectRoot] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let name = Self.columnText(statement, index: 0)
            let path = Self.normalizedFilesystemPath(
                Self.columnText(statement, index: 1)
            )
            guard let path else {
                continue
            }
            roots.append(ProjectRoot(path: path, name: name))
        }
        return roots
    }

    func loadProjects(from database: OpaquePointer) -> [String: String] {
        let sql = """
            SELECT COALESCE(id, ''), COALESCE(name, '')
            FROM projects
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement
        else {
            return [:]
        }
        defer {
            sqlite3_finalize(statement)
        }

        var projects: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = Self.columnText(statement, index: 0)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else {
                continue
            }
            projects[id] = Self.columnText(statement, index: 1)
        }
        return projects
    }

    func loadThreads(from database: OpaquePointer) -> [ThreadRow] {
        let columns = tableColumns(
            table: "threads",
            database: database
        )
        guard columns.contains("id") else {
            return []
        }
        let nameExpression = columns.contains("name")
            ? "substr(COALESCE(name, ''), 1, 256)"
            : "''"
        let threadSourceExpression = columns.contains("thread_source")
            ? "substr(COALESCE(thread_source, ''), 1, 64)"
            : "''"
        let sourceExpression = columns.contains("source")
            ? "substr(COALESCE(source, ''), 1, 256)"
            : "''"
        let agentNicknameExpression = columns.contains("agent_nickname")
            ? "substr(COALESCE(agent_nickname, ''), 1, 256)"
            : "''"
        let agentRoleExpression = columns.contains("agent_role")
            ? "substr(COALESCE(agent_role, ''), 1, 128)"
            : "''"
        let projectIDExpression = columns.contains("project_id")
            ? "substr(COALESCE(project_id, ''), 1, 256)"
            : "''"
        let cwdExpression = columns.contains("cwd")
            ? "COALESCE(cwd, '')"
            : "''"
        let rolloutExpression = columns.contains("rollout_path")
            ? "COALESCE(rollout_path, '')"
            : "''"
        let sql = """
            SELECT COALESCE(id, ''),
                   \(nameExpression),
                   \(cwdExpression),
                   \(rolloutExpression),
                   \(threadSourceExpression),
                   \(sourceExpression),
                   \(agentNicknameExpression),
                   \(agentRoleExpression),
                   \(projectIDExpression)
            FROM threads
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement
        else {
            return []
        }
        defer {
            sqlite3_finalize(statement)
        }

        var rows: [ThreadRow] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append(
                ThreadRow(
                    id: Self.columnText(statement, index: 0),
                    name: Self.columnText(statement, index: 1),
                    cwd: Self.columnText(statement, index: 2),
                    rolloutPath: Self.columnText(statement, index: 3),
                    threadSource: Self.columnText(statement, index: 4),
                    source: Self.columnText(statement, index: 5),
                    agentNickname: Self.columnText(statement, index: 6),
                    agentRole: Self.columnText(statement, index: 7),
                    projectID: Self.columnText(statement, index: 8)
                )
            )
        }
        return rows
    }

    func tableColumns(table: String, database: OpaquePointer) -> Set<String> {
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
            let name = Self.columnText(statement, index: 1)
            if !name.isEmpty {
                names.insert(name)
            }
        }
        return names
    }

    static func columnText(_ statement: OpaquePointer, index: Int32) -> String {
        guard let value = sqlite3_column_text(statement, index) else {
            return ""
        }
        return String(cString: value)
    }
}
