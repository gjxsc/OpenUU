import Foundation
import SQLite3

// MARK: - Kimi Code

struct AgentMonitorKimiCodeAdapter: AgentMonitorReadOnlySourceAdapter {
    let source: AgentMonitorSource = .kimiCode
    private let homeOverride: URL?
    private let maxSessions: Int

    init(homeOverride: URL? = nil, maxSessions: Int = 64) {
        self.homeOverride = homeOverride
        self.maxSessions = max(1, maxSessions)
    }

    func collect(context: AgentMonitorAdapterContext) -> AgentMonitorAdapterOutput {
        let home = homeOverride ?? kimiHome(context: context)
        let indexURL = home.appendingPathComponent("session_index.jsonl")
        let hasHome = FileManager.default.fileExists(atPath: home.path)
        guard hasHome else {
            return AgentMonitorAdapterOutput(
                health: AgentMonitorAdapterHealth(
                    source: source,
                    status: "offline",
                    hostVersion: "Kimi Code",
                    coverage: "JSON metadata (read-only)",
                    confidence: "unknown",
                    observedAtMs: context.nowMs,
                    detail: "未检测到 Kimi Code 会话目录"
                ),
                records: []
            )
        }

        let index = Self.readIndex(indexURL, homeURL: home)
        let tombstoned = index.deletedIDs
        var sessionDirectories: [String: URL] = [:]
        for (id, url) in index.directories where !tombstoned.contains(id) {
            sessionDirectories[id] = url
        }

        let sessionsRoot = home.appendingPathComponent("sessions", isDirectory: true)
        if let children = try? FileManager.default.contentsOfDirectory(
            at: sessionsRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for child in children {
                let id = child.lastPathComponent
                guard !tombstoned.contains(id), sessionDirectories[id] == nil else {
                    continue
                }
                sessionDirectories[id] = child
            }
        }

        let orderedDirectories = sessionDirectories
            .map { (id: $0.key, directory: $0.value) }
            .sorted { lhs, rhs in
                let lhsURL = lhs.directory.appendingPathComponent("state.json")
                let rhsURL = rhs.directory.appendingPathComponent("state.json")
                let lhsModified = fileModificationMs(lhsURL)
                    ?? fileModificationMs(lhs.directory)
                    ?? 0
                let rhsModified = fileModificationMs(rhsURL)
                    ?? fileModificationMs(rhs.directory)
                    ?? 0
                if lhsModified != rhsModified {
                    return lhsModified > rhsModified
                }
                return lhs.id < rhs.id
            }
            .prefix(max(1, maxSessions * 8))
        var records: [AgentMonitorAdapterRecord] = []
        let retentionMs: UInt64 = 86_400_000
        for candidate in orderedDirectories {
            let sessionID = candidate.id
            let directory = candidate.directory
            guard !tombstoned.contains(sessionID),
                  let state = Self.readState(
                      directory.appendingPathComponent("state.json"),
                      allowToolDisplayTitles: context.allowToolDisplayTitles,
                      hideSessionTitles: context.hideSessionTitles
                  ),
                  state.archived != true else {
                continue
            }
            guard let updatedAt = (state.updatedAt ?? state.createdAt)?.milliseconds,
                  context.nowMs <= updatedAt || context.nowMs - updatedAt <= retentionMs else {
                continue
            }
            let projectIdentity = state.cwd ?? state.projectRoot ?? sessionID
            let projectLabel = AgentMonitorAdapterSanitizer.projectLabel(
                explicit: nil,
                fallbackPath: state.projectRoot ?? state.cwd,
                allowToolDisplayTitles: false
            )
            let explicitTitle = state.isExplicitTitle ? state.resolvedTitle : nil
            let toolTitle = state.isExplicitTitle ? nil : state.resolvedTitle
            let taskLabel = AgentMonitorAdapterSanitizer.explicitSessionLabel(
                explicitTitle,
                hideSessionTitles: context.hideSessionTitles
            ) ?? AgentMonitorAdapterSanitizer.toolSessionLabel(
                toolTitle,
                allowToolDisplayTitles: context.allowToolDisplayTitles,
                hideSessionTitles: context.hideSessionTitles
            )
            var phase: String
            var confidence: String
            switch state.lastTurnReason?.lowercased() {
            case "completed", "stop":
                phase = "completed"
                confidence = "reported"
            case "error", "failed":
                phase = "failed"
                confidence = "reported"
            case "interrupted", "cancelled", "aborted":
                phase = "cancelled"
                confidence = "reported"
            default:
                if context.nowMs > updatedAt && context.nowMs - updatedAt > 600_000 {
                    phase = "stopped_unconfirmed"
                    confidence = "inferred"
                } else {
                    phase = "loaded"
                    confidence = "unknown"
                }
            }
            let stale = phase == "stopped_unconfirmed"
            if ["completed", "failed", "cancelled", "limited", "stopped_unconfirmed"].contains(phase),
               context.nowMs > updatedAt,
               context.nowMs - updatedAt > 3_600_000 {
                continue
            }
            records.append(
                AgentMonitorAdapterRecord(
                    source: source,
                    hostAlias: context.hostAlias,
                    sessionRawID: sessionID,
                    turnRawID: "kimi-main",
                    projectIdentity: projectIdentity,
                    projectLabel: projectLabel,
                    taskLabel: taskLabel,
                    phase: phase,
                    confidence: confidence,
                    coverage: "JSON metadata (read-only - status needs Hook)",
                    updatedAtMs: updatedAt,
                    lastProgressAtMs: updatedAt,
                    nowMs: context.nowMs,
                    stale: stale
                )
            )
        }
        records.sort { lhs, rhs in
            if lhs.updatedAtMs != rhs.updatedAtMs {
                return lhs.updatedAtMs > rhs.updatedAtMs
            }
            return lhs.canonicalSessionID < rhs.canonicalSessionID
        }
        if records.count > maxSessions {
            records = Array(records.prefix(maxSessions))
        }

        return AgentMonitorAdapterOutput(
            health: AgentMonitorAdapterHealth(
                source: source,
                status: "degraded",
                hostVersion: "Kimi Code",
                coverage: "JSON metadata (read-only - status needs Hook)",
                confidence: records.isEmpty ? "unknown" : "reported",
                observedAtMs: context.nowMs,
                detail: "Kimi 会话状态需只读 Hook；当前仅投影本地会话元数据"
            ),
            records: records
        )
    }

    private func kimiHome(context: AgentMonitorAdapterContext) -> URL {
        if let override = context.environment["KIMI_CODE_HOME"], override.hasPrefix("/") {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return context.homeDirectory.appendingPathComponent(".kimi-code", isDirectory: true)
    }

    private struct IndexResult {
        var directories: [String: URL] = [:]
        var deletedIDs: Set<String> = []
    }

    private static func readIndex(_ url: URL, homeURL: URL) -> IndexResult {
        var result = IndexResult()
        guard let data = boundedData(at: url, maxBytes: 512 * 1024),
              let text = String(data: data, encoding: .utf8) else {
            return result
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let lineData = String(line).data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  let id = stringValue(object["sessionId"]) ?? stringValue(object["session_id"]) else {
                continue
            }
            if (object["deleted"] as? Bool) == true {
                result.deletedIDs.insert(id)
                result.directories.removeValue(forKey: id)
                continue
            }
            if let sessionDir = stringValue(object["sessionDir"]) ?? stringValue(object["session_dir"]) {
                let url: URL
                if sessionDir.hasPrefix("/") {
                    url = URL(fileURLWithPath: sessionDir, isDirectory: true)
                } else {
                    url = homeURL.appendingPathComponent(sessionDir, isDirectory: true)
                }
                result.directories[id] = url
            }
        }
        return result
    }

    private struct StatePayload: Decodable {
        let title: String?
        let titleKind: String?
        let customTitle: String?
        let isCustomTitle: Bool?
        let cwd: String?
        let projectRoot: String?
        let createdAt: FlexibleTimestamp?
        let updatedAt: FlexibleTimestamp?
        let archived: Bool?
        let lastTurnReason: String?

        enum CodingKeys: String, CodingKey {
            case title
            case titleKind
            case customTitle
            case isCustomTitle
            case cwd
            case projectRoot
            case createdAt
            case updatedAt
            case archived
            case lastTurnReason
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let allowToolTitles = (decoder.userInfo[
                .agentMonitorAllowToolDisplayTitles
            ] as? Bool) ?? false
            let hideSessionTitles = (decoder.userInfo[
                .agentMonitorHideSessionTitles
            ] as? Bool) ?? false

            self.cwd = try container.decodeIfPresent(String.self, forKey: .cwd)
            self.projectRoot = try container.decodeIfPresent(String.self, forKey: .projectRoot)
            self.createdAt = try container.decodeIfPresent(FlexibleTimestamp.self, forKey: .createdAt)
            self.updatedAt = try container.decodeIfPresent(FlexibleTimestamp.self, forKey: .updatedAt)
            self.archived = try container.decodeIfPresent(Bool.self, forKey: .archived)
            self.lastTurnReason = try container.decodeIfPresent(String.self, forKey: .lastTurnReason)

            if hideSessionTitles {
                self.customTitle = nil
                self.isCustomTitle = nil
                self.titleKind = nil
                self.title = nil
                return
            }

            let customTitle = try container.decodeIfPresent(String.self, forKey: .customTitle)
            let isCustomTitle = try container.decodeIfPresent(Bool.self, forKey: .isCustomTitle)
            let titleKind = try container.decodeIfPresent(String.self, forKey: .titleKind)
            self.customTitle = customTitle
            self.isCustomTitle = isCustomTitle
            self.titleKind = titleKind
            let kind = (titleKind ?? "").lowercased()
            let explicit = customTitle != nil
                || isCustomTitle == true
                || kind == "user"
                || kind == "custom"
                || kind == "manual"
                || kind == "override"
            if allowToolTitles || explicit {
                self.title = try container.decodeIfPresent(String.self, forKey: .title)
            } else {
                self.title = nil
            }
        }

        var isExplicitTitle: Bool {
            if customTitle != nil || isCustomTitle == true {
                return true
            }
            let kind = (titleKind ?? "").lowercased()
            return kind == "user" || kind == "custom" || kind == "manual" || kind == "override"
        }

        var resolvedTitle: String? {
            customTitle ?? self.title
        }
    }

    private static func readState(
        _ url: URL,
        allowToolDisplayTitles: Bool,
        hideSessionTitles: Bool
    ) -> StatePayload? {
        guard let data = boundedData(at: url, maxBytes: 256 * 1024) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.userInfo = [
            .agentMonitorAllowToolDisplayTitles: allowToolDisplayTitles,
            .agentMonitorHideSessionTitles: hideSessionTitles,
        ]
        return try? decoder.decode(StatePayload.self, from: data)
    }
}

private extension CodingUserInfoKey {
    static let agentMonitorAllowToolDisplayTitles = CodingUserInfoKey(
        rawValue: "openuu.agentMonitor.allowToolDisplayTitles"
    )!
    static let agentMonitorHideSessionTitles = CodingUserInfoKey(
        rawValue: "openuu.agentMonitor.hideSessionTitles"
    )!
}

// MARK: - CodeBuddy CLI

struct AgentMonitorCodeBuddyAdapter: AgentMonitorReadOnlySourceAdapter {
    let source: AgentMonitorSource = .codebuddy
    private let homeOverride: URL?
    private let maxSessions: Int

    init(homeOverride: URL? = nil, maxSessions: Int = 64) {
        self.homeOverride = homeOverride
        self.maxSessions = max(1, maxSessions)
    }

    func collect(context: AgentMonitorAdapterContext) -> AgentMonitorAdapterOutput {
        let home = homeOverride ?? codeBuddyHome(context: context)
        let projects = home.appendingPathComponent("projects", isDirectory: true)
        guard FileManager.default.fileExists(atPath: home.path) else {
            return AgentMonitorAdapterOutput(
                health: AgentMonitorAdapterHealth(
                    source: source,
                    status: "offline",
                    hostVersion: "CodeBuddy CLI",
                    coverage: "JSONL metadata (read-only)",
                    confidence: "unknown",
                    observedAtMs: context.nowMs,
                    detail: "未检测到 CodeBuddy CLI 数据目录"
                ),
                records: []
            )
        }
        var files: [(url: URL, modifiedAt: UInt64)] = []
        if let enumerator = FileManager.default.enumerator(
            at: projects,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) {
            for case let url as URL in enumerator {
                guard url.pathExtension.lowercased() == "jsonl" else {
                    continue
                }
                files.append((url, fileModificationMs(url) ?? 0))
                let retainedLimit = max(512, maxSessions * 8)
                if files.count > retainedLimit * 2 {
                    files.sort {
                        if $0.modifiedAt != $1.modifiedAt {
                            return $0.modifiedAt > $1.modifiedAt
                        }
                        return $0.url.path > $1.url.path
                    }
                    files.removeLast(files.count - retainedLimit)
                }
            }
        }
        files.sort {
            if $0.modifiedAt != $1.modifiedAt {
                return $0.modifiedAt > $1.modifiedAt
            }
            return $0.url.path > $1.url.path
        }
        let selectedFiles = files.prefix(maxSessions * 4)

        var candidates: [(updatedAt: UInt64, record: AgentMonitorAdapterRecord)] = []
        let retentionMs: UInt64 = 86_400_000
        for fileEntry in selectedFiles {
            let file = fileEntry.url
            guard let metadata = Self.readHeader(file) else {
                continue
            }
            let updatedAt = max(
                metadata.timestamp ?? 0,
                fileEntry.modifiedAt
            )
            guard updatedAt > 0,
                  context.nowMs <= updatedAt || context.nowMs - updatedAt <= retentionMs else {
                continue
            }
            let projectLabel = AgentMonitorAdapterSanitizer.projectLabel(
                explicit: nil,
                fallbackPath: metadata.cwd,
                allowToolDisplayTitles: false
            )
            let age = context.nowMs > updatedAt ? context.nowMs - updatedAt : 0
            guard age <= 3_600_000 else {
                continue
            }
            let stale = age > 600_000
            candidates.append(
                (
                    updatedAt: updatedAt,
                    record: AgentMonitorAdapterRecord(
                        source: source,
                        hostAlias: context.hostAlias,
                        sessionRawID: metadata.sessionID,
                        turnRawID: "codebuddy-main",
                        projectIdentity: metadata.cwd ?? metadata.sessionID,
                        projectLabel: projectLabel,
                        taskLabel: nil,
                        phase: stale ? "stopped_unconfirmed" : "loaded",
                        confidence: stale ? "inferred" : "unknown",
                        coverage: "JSONL metadata (read-only - status needs Hook)",
                        updatedAtMs: updatedAt,
                        lastProgressAtMs: updatedAt,
                        nowMs: context.nowMs,
                        stale: stale
                    )
                )
            )
        }
        candidates.sort {
            if $0.updatedAt != $1.updatedAt {
                return $0.updatedAt > $1.updatedAt
            }
            return $0.record.canonicalSessionID < $1.record.canonicalSessionID
        }
        let records = candidates.prefix(maxSessions).map(\.record)

        return AgentMonitorAdapterOutput(
            health: AgentMonitorAdapterHealth(
                source: source,
                status: "degraded",
                hostVersion: "CodeBuddy CLI",
                coverage: "JSONL metadata (read-only - status needs Hook)",
                confidence: records.isEmpty ? "unknown" : "reported",
                observedAtMs: context.nowMs,
                detail: records.isEmpty
                    ? "未发现 CodeBuddy 会话元数据；需安装 CodeBuddy CLI 并启用只读 Hook"
                    : "CodeBuddy 实时状态需只读 Hook；当前仅投影本地会话元数据"
            ),
            records: records
        )
    }

    private func codeBuddyHome(context: AgentMonitorAdapterContext) -> URL {
        if let override = context.environment["CODEBUDDY_CONFIG_DIR"], override.hasPrefix("/") {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return context.homeDirectory.appendingPathComponent(".codebuddy", isDirectory: true)
    }

    private struct Header {
        let sessionID: String
        let cwd: String?
        let timestamp: UInt64?
    }

    private static func readHeader(_ url: URL) -> Header? {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer {
            try? handle.close()
        }
        guard let data = try? handle.read(upToCount: 256 * 1024), !data.isEmpty else {
            return nil
        }
        var fallbackSessionID = url.deletingPathExtension().lastPathComponent
        var cwd: String?
        var timestamp: UInt64?
        var lineCount = 0
        var lineStart = data.startIndex
        while lineStart < data.endIndex, lineCount < 4 {
            let lineEnd = data[lineStart...].firstIndex(of: 0x0A)
                ?? data.endIndex
            let lineData = data[lineStart..<lineEnd]
            lineStart = lineEnd < data.endIndex
                ? data.index(after: lineEnd)
                : data.endIndex
            lineCount += 1
            guard !lineData.isEmpty, lineData.count <= 128 * 1024 else {
                continue
            }
            var scanner = AgentMonitorCodeBuddyJSONMetadataScanner(lineData)
            guard scanner.parseTopLevel() else {
                continue
            }
            if scanner.isSidechain {
                return nil
            }
            if let id = scanner.sessionID, !id.isEmpty {
                fallbackSessionID = id
            }
            if let value = scanner.cwd, value.hasPrefix("/") {
                cwd = value
            }
            if timestamp == nil, let rawTimestamp = scanner.timestampRaw {
                timestamp = AgentMonitorAdapterSanitizer.epochMs(
                    fromISO8601: rawTimestamp
                )
            }
        }
        guard !fallbackSessionID.isEmpty else {
            return nil
        }
        return Header(sessionID: fallbackSessionID, cwd: cwd, timestamp: timestamp)
    }
}

private struct AgentMonitorCodeBuddyJSONMetadataScanner {
    private let bytes: [UInt8]
    private var index = 0
    private var depth = 0
    private(set) var sessionID: String?
    private(set) var cwd: String?
    private(set) var timestampRaw: String?
    private(set) var isSidechain = false

    init(_ data: Data.SubSequence) {
        self.bytes = Array(data)
    }

    mutating func parseTopLevel() -> Bool {
        skipWhitespace()
        guard consume(0x7B) else {
            return false
        }
        skipWhitespace()
        if peek == 0x7D {
            index += 1
            return true
        }
        while index < bytes.count {
            guard let key = parseString() else {
                return false
            }
            skipWhitespace()
            guard consume(0x3A) else {
                return false
            }
            skipWhitespace()
            switch key {
            case "sessionId", "session_id":
                if peek == 0x22 {
                    guard let value = parseString() else {
                        return false
                    }
                    sessionID = value
                } else if !skipValue() {
                    return false
                }
            case "cwd":
                if peek == 0x22 {
                    guard let value = parseString() else {
                        return false
                    }
                    cwd = value
                } else if !skipValue() {
                    return false
                }
            case "timestamp":
                if peek == 0x22 {
                    guard let value = parseString() else {
                        return false
                    }
                    timestampRaw = value
                } else {
                    guard let value = parsePrimitiveToken() else {
                        return false
                    }
                    timestampRaw = value
                }
            case "isSidechain":
                if let value = parsePrimitiveToken() {
                    isSidechain = value == "true"
                } else if !skipValue() {
                    return false
                }
            default:
                guard skipValue() else {
                    return false
                }
            }
            skipWhitespace()
            if consume(0x2C) {
                skipWhitespace()
                continue
            }
            if consume(0x7D) {
                return true
            }
            return false
        }
        return false
    }

    private var peek: UInt8? {
        index < bytes.count ? bytes[index] : nil
    }

    private mutating func consume(_ byte: UInt8) -> Bool {
        guard peek == byte else {
            return false
        }
        index += 1
        return true
    }

    private mutating func skipWhitespace() {
        while index < bytes.count {
            switch bytes[index] {
            case 0x20, 0x09, 0x0A, 0x0D:
                index += 1
            default:
                return
            }
        }
    }

    private mutating func parseString() -> String? {
        guard peek == 0x22 else {
            return nil
        }
        let start = index
        guard skipString() else {
            return nil
        }
        let token = Data(bytes[start..<index])
        guard let value = try? JSONSerialization.jsonObject(
            with: token,
            options: [.fragmentsAllowed]
        ) as? String else {
            return nil
        }
        return value
    }

    private mutating func skipString() -> Bool {
        guard consume(0x22) else {
            return false
        }
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if byte == 0x5C {
                guard index < bytes.count else {
                    return false
                }
                index += 1
            } else if byte == 0x22 {
                return true
            }
        }
        return false
    }

    private mutating func parsePrimitiveToken() -> String? {
        let start = index
        while index < bytes.count {
            switch bytes[index] {
            case 0x20, 0x09, 0x0A, 0x0D, 0x2C, 0x7D, 0x5D:
                break
            default:
                index += 1
                continue
            }
            break
        }
        guard index > start else {
            return nil
        }
        return String(bytes: bytes[start..<index], encoding: .utf8)
    }

    private mutating func skipValue() -> Bool {
        skipWhitespace()
        guard depth < 64, index < bytes.count else {
            return false
        }
        switch bytes[index] {
        case 0x22:
            return skipString()
        case 0x7B:
            return skipObject()
        case 0x5B:
            return skipArray()
        default:
            return parsePrimitiveToken() != nil
        }
    }

    private mutating func skipObject() -> Bool {
        guard consume(0x7B) else {
            return false
        }
        depth += 1
        defer {
            depth -= 1
        }
        skipWhitespace()
        if consume(0x7D) {
            return true
        }
        while index < bytes.count {
            guard skipString() else {
                return false
            }
            skipWhitespace()
            guard consume(0x3A) else {
                return false
            }
            guard skipValue() else {
                return false
            }
            skipWhitespace()
            if consume(0x2C) {
                skipWhitespace()
                continue
            }
            return consume(0x7D)
        }
        return false
    }

    private mutating func skipArray() -> Bool {
        guard consume(0x5B) else {
            return false
        }
        depth += 1
        defer {
            depth -= 1
        }
        skipWhitespace()
        if consume(0x5D) {
            return true
        }
        while index < bytes.count {
            guard skipValue() else {
                return false
            }
            skipWhitespace()
            if consume(0x2C) {
                skipWhitespace()
                continue
            }
            return consume(0x5D)
        }
        return false
    }
}

// MARK: - DeepSeek Harness (DSH)

struct AgentMonitorDSHAdapter: AgentMonitorReadOnlySourceAdapter {
    let source: AgentMonitorSource = .deepseekHarness
    private let homeOverride: URL?
    private let maxSessions: Int

    init(homeOverride: URL? = nil, maxSessions: Int = 64) {
        self.homeOverride = homeOverride
        self.maxSessions = max(1, maxSessions)
    }

    func collect(context: AgentMonitorAdapterContext) -> AgentMonitorAdapterOutput {
        let home = homeOverride ?? dshHome(context: context)
        let cacheRoot = home
            .appendingPathComponent("storages", isDirectory: true)
            .appendingPathComponent("session_projcache", isDirectory: true)
            .appendingPathComponent("sessions", isDirectory: true)
        guard FileManager.default.fileExists(atPath: home.path) else {
            return AgentMonitorAdapterOutput(
                health: AgentMonitorAdapterHealth(
                    source: source,
                    status: "offline",
                    hostVersion: "DeepSeek Harness",
                    coverage: "Projection cache (read-only)",
                    confidence: "unknown",
                    observedAtMs: context.nowMs,
                    detail: "未检测到 DeepSeek Harness 本地数据目录"
                ),
                records: []
            )
        }
        let files: [URL]
        if let names = try? FileManager.default.contentsOfDirectory(
            at: cacheRoot,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            files = Array(names
                .filter { $0.pathExtension.lowercased() == "json" }
                .sorted { lhs, rhs in
                    let lhsModified = fileModificationMs(lhs) ?? 0
                    let rhsModified = fileModificationMs(rhs) ?? 0
                    if lhsModified != rhsModified {
                        return lhsModified > rhsModified
                    }
                    return lhs.lastPathComponent < rhs.lastPathComponent
                }
                .prefix(max(1, maxSessions * 8)))
        } else {
            files = []
        }

        var records: [AgentMonitorAdapterRecord] = []
        var sawUnsupportedSchema = false
        let retentionMs: UInt64 = 86_400_000
        for file in files {
            guard let data = boundedData(at: file, maxBytes: 512 * 1024),
                  let projection = try? JSONDecoder().decode(ProjectionPayload.self, from: data) else {
                continue
            }
            let versions = [projection.ver, projection.version].compactMap { $0 }
            guard !versions.isEmpty, versions.allSatisfy({ $0 == 2 }) else {
                sawUnsupportedSchema = true
                continue
            }
            let identity = projection.record?.identity
            let sessionID = identity?.sessionId
                ?? projection.record?.sessionId
                ?? file.deletingPathExtension().lastPathComponent
            guard !sessionID.isEmpty else {
                continue
            }
            let updatedAt = projection.record?.updatedAt?.milliseconds
                ?? projection.updatedAt?.milliseconds
                ?? fileModificationMs(file)
                ?? 0
            guard updatedAt > 0,
                  context.nowMs <= updatedAt || context.nowMs - updatedAt <= retentionMs else {
                continue
            }
            let cwd = identity?.cwd ?? projection.record?.cwd
            let projectLabel = AgentMonitorAdapterSanitizer.projectLabel(
                explicit: nil,
                fallbackPath: cwd,
                allowToolDisplayTitles: false
            )
            var phase: String
            var confidence: String
            let statusValue = (projection.record?.status ?? "").lowercased()
            switch statusValue {
            case "running", "started":
                if context.nowMs > updatedAt && context.nowMs - updatedAt > 600_000 {
                    phase = "stopped_unconfirmed"
                    confidence = "inferred"
                } else {
                    phase = "running"
                    confidence = "reported"
                }
            case "completed":
                phase = "completed"
                confidence = "reported"
            case "error", "failed":
                phase = "failed"
                confidence = "reported"
            case "aborted", "interrupted", "cancelled":
                phase = "cancelled"
                confidence = "reported"
            default:
                if context.nowMs > updatedAt && context.nowMs - updatedAt > 600_000 {
                    phase = "stopped_unconfirmed"
                    confidence = "inferred"
                } else {
                    phase = "loaded"
                    confidence = "unknown"
                }
            }
            let stale = phase == "stopped_unconfirmed"
            if ["completed", "failed", "cancelled", "limited", "stopped_unconfirmed"].contains(phase),
               context.nowMs > updatedAt,
               context.nowMs - updatedAt > 3_600_000 {
                continue
            }
            records.append(
                AgentMonitorAdapterRecord(
                    source: source,
                    hostAlias: context.hostAlias,
                    sessionRawID: sessionID,
                    turnRawID: "dsh-main",
                    projectIdentity: cwd ?? sessionID,
                    projectLabel: projectLabel,
                    taskLabel: nil,
                    phase: phase,
                    confidence: confidence,
                    coverage: "Projection cache (read-only - status needs plugin)",
                    updatedAtMs: updatedAt,
                    lastProgressAtMs: updatedAt,
                    nowMs: context.nowMs,
                    stale: stale
                )
            )
        }
        records.sort { lhs, rhs in
            if lhs.updatedAtMs != rhs.updatedAtMs {
                return lhs.updatedAtMs > rhs.updatedAtMs
            }
            return lhs.canonicalSessionID < rhs.canonicalSessionID
        }
        if records.count > maxSessions {
            records = Array(records.prefix(maxSessions))
        }
        let fallbackStatus = records.isEmpty && sawUnsupportedSchema
            ? "unsupported"
            : "degraded"
        let fallbackDetail: String
        if records.isEmpty && sawUnsupportedSchema {
            fallbackDetail = "DSH 投影缓存 schema 版本不受支持；需升级或启用 metadata-only 插件/Gateway"
        } else if records.isEmpty {
            fallbackDetail = "DeepSeek Harness 需 metadata-only 插件或只读 Gateway；当前未发现投影缓存"
        } else {
            fallbackDetail = "DSH 实时状态优先使用 metadata-only 插件；当前仅投影缓存元数据"
        }

        return AgentMonitorAdapterOutput(
            health: AgentMonitorAdapterHealth(
                source: source,
                status: fallbackStatus,
                hostVersion: "DeepSeek Harness",
                coverage: "Projection cache (read-only - status needs plugin)",
                confidence: records.isEmpty ? "unknown" : "reported",
                observedAtMs: context.nowMs,
                detail: fallbackDetail
            ),
            records: records
        )
    }

    private func dshHome(context: AgentMonitorAdapterContext) -> URL {
        if let override = context.environment["DSH_HOME"], override.hasPrefix("/") {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return context.homeDirectory.appendingPathComponent(".dsh", isDirectory: true)
    }

    private struct ProjectionPayload: Decodable {
        let version: Int?
        let ver: Int?
        let updatedAt: FlexibleTimestamp?
        let record: RecordPayload?

        struct RecordPayload: Decodable {
            let identity: IdentityPayload?
            let sessionId: String?
            let cwd: String?
            let status: String?
            let updatedAt: FlexibleTimestamp?
        }

        struct IdentityPayload: Decodable {
            let sessionId: String?
            let cwd: String?
        }
    }
}

// MARK: - T3 Code

struct AgentMonitorT3CodeAdapter: AgentMonitorReadOnlySourceAdapter {
    let source: AgentMonitorSource = .t3Code
    private let databaseOverride: URL?
    private let maxSessions: Int

    init(databaseOverride: URL? = nil, maxSessions: Int = 64) {
        self.databaseOverride = databaseOverride
        self.maxSessions = max(1, maxSessions)
    }

    func collect(context: AgentMonitorAdapterContext) -> AgentMonitorAdapterOutput {
        let databaseURL = databaseOverride ?? t3DatabaseURL(context: context)
        guard FileManager.default.fileExists(atPath: databaseURL.path) else {
            return AgentMonitorAdapterOutput(
                health: AgentMonitorAdapterHealth(
                    source: source,
                    status: "offline",
                    hostVersion: "T3 Code",
                    coverage: "SQLite projection (read-only)",
                    confidence: "unknown",
                    observedAtMs: context.nowMs,
                    detail: "未检测到 T3 Code 只读 MCP/CLI 或本地状态库"
                ),
                records: []
            )
        }
        let result = AgentMonitorReadOnlySQLite.withDatabase(at: databaseURL) { database -> (Bool, [AgentMonitorAdapterRecord]) in
            guard AgentMonitorReadOnlySQLite.hasTable("projection_projects", in: database)
                    || AgentMonitorReadOnlySQLite.hasTable("orchestration_v2_projection_threads", in: database) else {
                return (false, [])
            }
            let projectNames = loadProjectTitles(database: database)
            let runInfos = loadLatestRunInfos(database: database)
            let threadColumns = AgentMonitorReadOnlySQLite.columns(
                of: "orchestration_v2_projection_threads",
                in: database
            )
            guard let idColumn = ["thread_id", "threadId", "id"].first(where: { threadColumns.contains($0) }) else {
                return (false, [])
            }
            let projectColumn = ["project_id", "projectId"].first(where: { threadColumns.contains($0) })
            let titleColumn = ["title", "name"].first(where: { threadColumns.contains($0) })
            let updatedColumn = ["updated_at", "updatedAt", "created_at", "createdAt"]
                .first(where: { threadColumns.contains($0) })
            let statusColumn = ["status", "state"].first(where: { threadColumns.contains($0) })
            let createdColumn = ["created_at", "createdAt"].first(where: { threadColumns.contains($0) })
            let allowThreadTitle = context.allowToolDisplayTitles
                && !context.hideSessionTitles

            var selectParts = ["COALESCE(\(idColumn), '')"]
            selectParts.append(projectColumn.map { "COALESCE(\($0), '')" } ?? "''")
            selectParts.append(
                allowThreadTitle
                    ? (titleColumn.map { "substr(COALESCE(\($0), ''), 1, 512)" } ?? "''")
                    : "''"
            )
            selectParts.append(updatedColumn.map { "COALESCE(\($0), 0)" } ?? "0")
            selectParts.append(statusColumn.map { "substr(COALESCE(\($0), ''), 1, 64)" } ?? "''")
            selectParts.append(createdColumn.map { "COALESCE(\($0), 0)" } ?? "0")
            let orderColumn = updatedColumn ?? createdColumn
            let orderSQL = orderColumn.map {
                " ORDER BY COALESCE(\($0), 0) DESC"
            } ?? ""
            let sql = "SELECT \(selectParts.joined(separator: ", ")) "
                + "FROM orchestration_v2_projection_threads\(orderSQL) "
                + "LIMIT \(maxSessions * 4)"

            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
                  let statement else {
                return (false, [])
            }
            defer {
                sqlite3_finalize(statement)
            }
            var records: [AgentMonitorAdapterRecord] = []
            let retentionMs: UInt64 = 86_400_000
            let terminalRetentionMs: UInt64 = 3_600_000
            while sqlite3_step(statement) == SQLITE_ROW {
                let threadID = AgentMonitorReadOnlySQLite.text(statement, 0)
                guard !threadID.isEmpty else {
                    continue
                }
                let projectID = AgentMonitorReadOnlySQLite.text(statement, 1)
                let title = AgentMonitorReadOnlySQLite.text(statement, 2)
                let threadUpdatedAt = parseEpoch(AgentMonitorReadOnlySQLite.text(statement, 3))
                    ?? parseEpoch(AgentMonitorReadOnlySQLite.text(statement, 5))
                    ?? 0
                let rawStatus = AgentMonitorReadOnlySQLite.text(statement, 4)
                let runInfo = runInfos[threadID]
                let effectiveStatus = rawStatus.isEmpty
                    ? (runInfo?.status ?? "")
                    : rawStatus
                let updatedAt = max(threadUpdatedAt, runInfo?.updatedAt ?? 0)
                guard updatedAt > 0,
                      context.nowMs <= updatedAt || context.nowMs - updatedAt <= retentionMs else {
                    continue
                }
                let projectTitle = projectNames[projectID]
                let projectLabel = AgentMonitorAdapterSanitizer.projectLabel(
                    explicit: projectTitle,
                    fallbackPath: nil,
                    allowToolDisplayTitles: context.allowToolDisplayTitles,
                    toolDisplay: nil
                )
                let taskLabel = AgentMonitorAdapterSanitizer.toolSessionLabel(
                    title,
                    allowToolDisplayTitles: context.allowToolDisplayTitles,
                    hideSessionTitles: context.hideSessionTitles
                )
                let phase: String
                let confidence: String
                switch effectiveStatus.lowercased() {
                case "running", "starting", "preparing", "queued":
                    if context.nowMs > updatedAt && context.nowMs - updatedAt > 600_000 {
                        phase = "stopped_unconfirmed"
                        confidence = "inferred"
                    } else {
                        phase = "running"
                        confidence = "reported"
                    }
                case "completed":
                    phase = "completed"
                    confidence = "reported"
                case "failed":
                    phase = "failed"
                    confidence = "reported"
                case "interrupted", "cancelled", "canceled", "rolled_back":
                    phase = "cancelled"
                    confidence = "reported"
                default:
                    if context.nowMs > updatedAt && context.nowMs - updatedAt > 600_000 {
                        phase = "stopped_unconfirmed"
                        confidence = "inferred"
                    } else {
                        phase = "loaded"
                        confidence = "unknown"
                    }
                }
                let stale = phase == "stopped_unconfirmed"
                if ["completed", "failed", "cancelled", "limited", "stopped_unconfirmed"].contains(phase),
                   context.nowMs > updatedAt,
                   context.nowMs - updatedAt > terminalRetentionMs {
                    continue
                }
                records.append(
                    AgentMonitorAdapterRecord(
                        source: source,
                        hostAlias: context.hostAlias,
                        sessionRawID: threadID,
                        turnRawID: "t3-main",
                        projectIdentity: projectID.isEmpty ? threadID : projectID,
                        projectLabel: projectLabel,
                        taskLabel: taskLabel,
                        phase: phase,
                        confidence: confidence,
                        coverage: "SQLite projection (read-only - approximate)",
                        updatedAtMs: updatedAt,
                        lastProgressAtMs: updatedAt,
                        nowMs: context.nowMs,
                        stale: stale
                    )
                )
            }
            records.sort { lhs, rhs in
                if lhs.updatedAtMs != rhs.updatedAtMs {
                    return lhs.updatedAtMs > rhs.updatedAtMs
                }
                return lhs.taskID < rhs.taskID
            }
            if records.count > maxSessions {
                records = Array(records.prefix(maxSessions))
            }
            return (true, records)
        }
        guard let (recognized, records) = result else {
            return AgentMonitorAdapterOutput(
                health: AgentMonitorAdapterHealth(
                    source: source,
                    status: "degraded",
                    hostVersion: "T3 Code",
                    coverage: "SQLite projection (read-only)",
                    confidence: "unknown",
                    observedAtMs: context.nowMs,
                    detail: "T3 状态库无法只读打开或缺少可识别投影表"
                ),
                records: []
            )
        }
        return AgentMonitorAdapterOutput(
            health: AgentMonitorAdapterHealth(
                source: source,
                status: recognized ? "degraded" : "unsupported",
                hostVersion: "T3 Code",
                coverage: "SQLite projection (read-only - approximate)",
                confidence: records.isEmpty ? "unknown" : "inferred",
                observedAtMs: context.nowMs,
                detail: recognized
                    ? "T3 实时状态优先使用只读 MCP/CLI；当前仅投影只读 SQLite 元数据"
                    : "T3 状态库缺少可识别的只读投影表"
            ),
            records: records
        )
    }

    private func t3DatabaseURL(context: AgentMonitorAdapterContext) -> URL {
        let home: URL
        if let override = context.environment["T3_HOME"], override.hasPrefix("/") {
            home = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            home = context.homeDirectory.appendingPathComponent(".t3", isDirectory: true)
        }
        return home
            .appendingPathComponent("userdata", isDirectory: true)
            .appendingPathComponent("statev2.sqlite")
    }

    private func loadProjectTitles(database: OpaquePointer) -> [String: String] {
        guard AgentMonitorReadOnlySQLite.hasTable("projection_projects", in: database) else {
            return [:]
        }
        let columns = AgentMonitorReadOnlySQLite.columns(of: "projection_projects", in: database)
        guard let idColumn = ["id", "project_id", "projectId"].first(where: { columns.contains($0) }) else {
            return [:]
        }
        let titleColumn = ["title", "name", "display_name"].first(where: { columns.contains($0) })
        let sql = "SELECT COALESCE(\(idColumn), ''), \(titleColumn.map { "substr(COALESCE(\($0), ''), 1, 256)" } ?? "''") FROM projection_projects LIMIT 256"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            return [:]
        }
        defer {
            sqlite3_finalize(statement)
        }
        var result: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = AgentMonitorReadOnlySQLite.text(statement, 0)
            let title = AgentMonitorReadOnlySQLite.text(statement, 1)
            if !id.isEmpty, !title.isEmpty {
                result[id] = title
            }
        }
        return result
    }

    private struct T3RunInfo {
        let status: String
        let updatedAt: UInt64
    }

    private func loadLatestRunInfos(
        database: OpaquePointer
    ) -> [String: T3RunInfo] {
        guard AgentMonitorReadOnlySQLite.hasTable("orchestration_v2_projection_runs", in: database) else {
            return [:]
        }
        let columns = AgentMonitorReadOnlySQLite.columns(
            of: "orchestration_v2_projection_runs",
            in: database
        )
        guard let threadColumn = ["thread_id", "threadId"].first(where: { columns.contains($0) }),
              let statusColumn = ["status", "state"].first(where: { columns.contains($0) }) else {
            return [:]
        }
        let updatedColumn = ["updated_at", "updatedAt", "completed_at", "created_at"]
            .first(where: { columns.contains($0) })
        let updatedExpression = updatedColumn.map {
            "COALESCE(\($0), 0)"
        } ?? "0"
        let sql = "SELECT COALESCE(\(threadColumn), ''), "
            + "substr(COALESCE(\(statusColumn), ''), 1, 64), "
            + "\(updatedExpression) "
            + "FROM orchestration_v2_projection_runs"
            + (updatedColumn.map { " ORDER BY COALESCE(\($0), 0) DESC" } ?? "")
            + " LIMIT 512"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            return [:]
        }
        defer {
            sqlite3_finalize(statement)
        }
        var result: [String: T3RunInfo] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            let threadID = AgentMonitorReadOnlySQLite.text(statement, 0)
            let status = AgentMonitorReadOnlySQLite.text(statement, 1)
            let updatedRaw = AgentMonitorReadOnlySQLite.text(statement, 2)
            if !threadID.isEmpty, result[threadID] == nil {
                result[threadID] = T3RunInfo(
                    status: status,
                    updatedAt: parseEpoch(updatedRaw) ?? 0
                )
            }
        }
        return result
    }

    private func parseEpoch(_ raw: String) -> UInt64? {
        if let value = AgentMonitorAdapterSanitizer.epochMs(fromISO8601: raw) {
            return value
        }
        if let number = Double(raw) {
            return AgentMonitorAdapterSanitizer.normalizeEpoch(number)
        }
        return nil
    }
}

// MARK: - Shared helpers

private struct FlexibleTimestamp: Decodable {
    let milliseconds: UInt64?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Double.self) {
            self.milliseconds = AgentMonitorAdapterSanitizer.normalizeEpoch(number)
        } else if let text = try? container.decode(String.self) {
            self.milliseconds = AgentMonitorAdapterSanitizer.epochMs(fromISO8601: text)
        } else {
            self.milliseconds = nil
        }
    }
}

private func boundedData(at url: URL, maxBytes: Int) -> Data? {
    guard let handle = try? FileHandle(forReadingFrom: url) else {
        return nil
    }
    defer {
        try? handle.close()
    }
    return try? handle.read(upToCount: maxBytes)
}

private func stringValue(_ value: Any?) -> String? {
    guard let text = value as? String else {
        return nil
    }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

private func fileModificationMs(_ url: URL) -> UInt64? {
    guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
          let date = values.contentModificationDate else {
        return nil
    }
    return UInt64(max(0, date.timeIntervalSince1970 * 1_000).rounded())
}
