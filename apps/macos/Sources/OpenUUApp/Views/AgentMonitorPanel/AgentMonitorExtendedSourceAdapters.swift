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

// MARK: - Antigravity

struct AgentMonitorAntigravityAdapter: AgentMonitorReadOnlySourceAdapter {
    let source: AgentMonitorSource = .antigravity
    private let databaseOverride: URL?
    private let conversationsDirectoryOverride: URL?
    private let maxSessions: Int

    init(
        databaseOverride: URL? = nil,
        conversationsDirectoryOverride: URL? = nil,
        maxSessions: Int = 64
    ) {
        self.databaseOverride = databaseOverride
        self.conversationsDirectoryOverride = conversationsDirectoryOverride
        self.maxSessions = max(1, maxSessions)
    }

    func collect(context: AgentMonitorAdapterContext) -> AgentMonitorAdapterOutput {
        let databaseURL = databaseOverride ?? antigravityDatabaseURL(context: context)
        guard FileManager.default.fileExists(atPath: databaseURL.path) else {
            return AgentMonitorAdapterOutput(
                health: AgentMonitorAdapterHealth(
                    source: source,
                    status: "offline",
                    hostVersion: "Antigravity",
                    coverage: "SQLite metadata (read-only)",
                    confidence: "unknown",
                    observedAtMs: context.nowMs,
                    detail: "未检测到 Antigravity 本地会话摘要库"
                ),
                records: []
            )
        }

        let conversationsDir = conversationsDirectoryOverride
            ?? databaseURL.deletingLastPathComponent()
                .appendingPathComponent("conversations", isDirectory: true)

        let scanResult = AgentMonitorReadOnlySQLite.withDatabase(at: databaseURL) { database -> (Bool, [AgentMonitorAdapterRecord]) in
            guard AgentMonitorReadOnlySQLite.hasTable("conversation_summaries", in: database) else {
                return (false, [])
            }
            let columns = AgentMonitorReadOnlySQLite.columns(
                of: "conversation_summaries",
                in: database
            )
            guard columns.contains("conversation_id") else {
                return (false, [])
            }

            let allowTitle = context.allowToolDisplayTitles && !context.hideSessionTitles
            let selectParts = [
                "COALESCE(conversation_id, '')",
                allowTitle && columns.contains("title")
                    ? "substr(COALESCE(title, ''), 1, 512)"
                    : "''",
                columns.contains("workspace_uris")
                    ? "substr(COALESCE(workspace_uris, ''), 1, 2048)"
                    : "''",
                columns.contains("status")
                    ? "substr(COALESCE(status, ''), 1, 128)"
                    : "''",
                columns.contains("project_id")
                    ? "substr(COALESCE(project_id, ''), 1, 256)"
                    : "''",
                columns.contains("parent_conversation_id")
                    ? "substr(COALESCE(parent_conversation_id, ''), 1, 256)"
                    : "''",
                columns.contains("nesting_depth")
                    ? "COALESCE(CAST(nesting_depth AS INTEGER), 0)"
                    : "0",
                columns.contains("not_fully_idle")
                    ? "COALESCE(CAST(not_fully_idle AS INTEGER), 0)"
                    : "0",
                columns.contains("killed")
                    ? "COALESCE(CAST(killed AS INTEGER), 0)"
                    : "0",
                columns.contains("last_modified_time")
                    ? "COALESCE(CAST(last_modified_time AS TEXT), '')"
                    : "''",
                columns.contains("last_user_input_time")
                    ? "COALESCE(CAST(last_user_input_time AS TEXT), '')"
                    : "''",
            ]

            var predicates: [String] = []
            if columns.contains("parent_conversation_id") {
                predicates.append("COALESCE(parent_conversation_id, '') = ''")
            }
            if columns.contains("nesting_depth") {
                predicates.append("COALESCE(CAST(nesting_depth AS INTEGER), 0) = 0")
            }
            let whereSQL = predicates.isEmpty
                ? ""
                : " WHERE \(predicates.joined(separator: " AND "))"
            let orderSQL = columns.contains("last_modified_time")
                ? " ORDER BY last_modified_time DESC"
                : ""
            let sql = "SELECT \(selectParts.joined(separator: ", ")) "
                + "FROM conversation_summaries\(whereSQL)\(orderSQL) "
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
            let activeStaleAfterMs: UInt64 = 600_000
            let retentionMs: UInt64 = 86_400_000

            while sqlite3_step(statement) == SQLITE_ROW {
                let conversationID = AgentMonitorReadOnlySQLite.text(statement, 0)
                guard !conversationID.isEmpty else {
                    continue
                }
                let parentID = AgentMonitorReadOnlySQLite.text(statement, 5)
                let nestingDepth = sqlite3_column_int64(statement, 6)
                guard parentID.isEmpty, nestingDepth == 0 else {
                    continue
                }

                let rawTitle = AgentMonitorReadOnlySQLite.text(statement, 1)
                let rawWorkspaceURIs = AgentMonitorReadOnlySQLite.text(statement, 2)
                let rawStatus = AgentMonitorReadOnlySQLite.text(statement, 3)
                let projectID = AgentMonitorReadOnlySQLite.text(statement, 4)
                let notFullyIdle = sqlite3_column_int64(statement, 7) != 0
                let killed = sqlite3_column_int64(statement, 8) != 0
                let modifiedRaw = AgentMonitorReadOnlySQLite.text(statement, 9)
                let userInputRaw = AgentMonitorReadOnlySQLite.text(statement, 10)

                let modifiedMs = parseAntigravityTimestampMs(modifiedRaw)
                let userInputMs = parseAntigravityTimestampMs(userInputRaw)
                let updatedAt = max(modifiedMs ?? 0, userInputMs ?? 0)
                guard updatedAt > 0 else {
                    continue
                }

                let age = context.nowMs > updatedAt ? context.nowMs - updatedAt : 0
                var (phase, confidence, stale) = mapStatus(
                    rawStatus: rawStatus,
                    notFullyIdle: notFullyIdle,
                    killed: killed,
                    ageMs: age,
                    staleAfterMs: activeStaleAfterMs
                )
                var turnRawID = "antigravity-main"
                var coverage = "SQLite metadata (read-only)"
                var actionable = false
                var detectedTurnNumber: Int? = nil

                let isLiveBeforeInspect = phase == "running"
                    || phase == "waiting_approval"
                    || phase == "waiting_input"
                    || phase == "background"
                    || phase == "loaded"
                if !isLiveBeforeInspect && age > retentionMs {
                    continue
                }

                // Native read-only inspection of the conversation's own `steps` table:
                // 1) counts real user turns (step_type = 14 / USER_INPUT) so turns do not stick at turn 1,
                // 2) detects CORTEX_STEP_STATUS_WAITING = 9 for read-only approval/input alerts.
                let shouldInspectWaiting = !killed
                    && (phase == "running"
                        || phase == "background"
                        || phase == "waiting_approval"
                        || phase == "waiting_input"
                        || age <= 900_000)
                if let inspection = inspectConversationSteps(
                    conversationID: conversationID,
                    conversationsDirectory: conversationsDir,
                    checkWaiting: shouldInspectWaiting
                ) {
                    if let count = inspection.turnCount, count > 0 {
                        detectedTurnNumber = count
                        turnRawID = "antigravity-turn-\(count)"
                    }
                    if let waitingStep = inspection.waitingStep {
                        phase = waitingStep.isUserInput ? "waiting_input" : "waiting_approval"
                        confidence = "reported"
                        stale = false
                        actionable = true
                        turnRawID = "agy-wait-\(waitingStep.stepIndex)-\(waitingStep.callID ?? String(waitingStep.stepType))"
                        coverage = waitingStep.safeCoverage
                    }
                }

                let isLive = phase == "running"
                    || phase == "waiting_approval"
                    || phase == "waiting_input"
                    || phase == "background"
                    || phase == "loaded"
                if !isLive && age > retentionMs {
                    continue
                }

                let workspacePath = extractFirstWorkspacePath(from: rawWorkspaceURIs)
                let projectLabel = AgentMonitorAdapterSanitizer.projectLabel(
                    explicit: nil,
                    fallbackPath: workspacePath,
                    allowToolDisplayTitles: false
                )
                let taskLabel = AgentMonitorAdapterSanitizer.toolSessionLabel(
                    rawTitle,
                    allowToolDisplayTitles: context.allowToolDisplayTitles,
                    hideSessionTitles: context.hideSessionTitles
                )
                let projectIdentity = workspacePath
                    ?? (projectID.isEmpty ? conversationID : projectID)

                records.append(
                    AgentMonitorAdapterRecord(
                        source: source,
                        hostAlias: context.hostAlias,
                        sessionRawID: conversationID,
                        turnRawID: turnRawID,
                        projectIdentity: projectIdentity,
                        projectLabel: projectLabel,
                        taskLabel: taskLabel,
                        phase: phase,
                        confidence: confidence,
                        coverage: coverage,
                        updatedAtMs: updatedAt,
                        lastProgressAtMs: updatedAt,
                        nowMs: context.nowMs,
                        actionable: actionable,
                        stale: stale,
                        turnNumber: detectedTurnNumber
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

        guard let (recognized, records) = scanResult else {
            return AgentMonitorAdapterOutput(
                health: AgentMonitorAdapterHealth(
                    source: source,
                    status: "degraded",
                    hostVersion: "Antigravity",
                    coverage: "SQLite metadata (read-only)",
                    confidence: "unknown",
                    observedAtMs: context.nowMs,
                    detail: "Antigravity 会话摘要库暂时无法只读打开"
                ),
                records: []
            )
        }
        return AgentMonitorAdapterOutput(
            health: AgentMonitorAdapterHealth(
                source: source,
                status: recognized ? "ok" : "unsupported",
                hostVersion: "Antigravity",
                coverage: "SQLite metadata (read-only)",
                confidence: records.isEmpty ? "unknown" : "reported",
                observedAtMs: context.nowMs,
                detail: recognized
                    ? "已连接 Antigravity 只读会话摘要库"
                    : "Antigravity 会话摘要库 schema 缺少必要元数据列"
            ),
            records: records
        )
    }

    private func antigravityDatabaseURL(context: AgentMonitorAdapterContext) -> URL {
        if let override = context.environment["ANTIGRAVITY_HOME"],
           override.hasPrefix("/") {
            return URL(fileURLWithPath: override, isDirectory: true)
                .appendingPathComponent("conversation_summaries.db")
        }
        return context.homeDirectory
            .appendingPathComponent(".gemini", isDirectory: true)
            .appendingPathComponent("antigravity", isDirectory: true)
            .appendingPathComponent("conversation_summaries.db")
    }

    private func mapStatus(
        rawStatus: String,
        notFullyIdle: Bool,
        killed: Bool,
        ageMs: UInt64,
        staleAfterMs: UInt64
    ) -> (phase: String, confidence: String, stale: Bool) {
        if killed {
            return ("cancelled", "reported", false)
        }
        var token = rawStatus
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        for prefix in ["cascade_run_status_", "run_state_", "status_"] {
            if token.hasPrefix(prefix) {
                token.removeFirst(prefix.count)
                break
            }
        }
        token = token.replacingOccurrences(of: "-", with: "_")

        switch token {
        case "running", "in_progress", "inprogress", "invoking", "working", "executing":
            if ageMs > staleAfterMs {
                return ("stopped_unconfirmed", "inferred", true)
            }
            return ("running", "reported", false)
        case "waiting_approval", "waitingapproval", "waiting_permission", "approval":
            if ageMs > staleAfterMs {
                return ("stopped_unconfirmed", "inferred", true)
            }
            return ("waiting_approval", "reported", false)
        case "waiting_for_user", "waiting_input", "waitinginput", "waiting_user_input":
            if ageMs > staleAfterMs {
                return ("stopped_unconfirmed", "inferred", true)
            }
            return ("waiting_input", "reported", false)
        case "background":
            if ageMs > staleAfterMs {
                return ("stopped_unconfirmed", "inferred", true)
            }
            return ("background", "reported", false)
        case "cancelling", "canceling", "cancelled", "canceled", "interrupted":
            return ("cancelled", "reported", false)
        case "failed", "error", "system_error", "systemerror":
            return ("failed", "reported", false)
        case "limited", "rate_limited", "ratelimited", "quota_exceeded", "quotaexceeded":
            return ("limited", "reported", false)
        case "completed", "complete", "done", "idle", "":
            if notFullyIdle {
                if ageMs > staleAfterMs {
                    return ("stopped_unconfirmed", "inferred", true)
                }
                return ("background", "reported", false)
            }
            return ("completed", "reported", false)
        case "loaded", "open", "active":
            if notFullyIdle {
                if ageMs > staleAfterMs {
                    return ("stopped_unconfirmed", "inferred", true)
                }
                return ("background", "reported", false)
            }
            return ("loaded", "reported", false)
        default:
            return ("unknown", "unknown", false)
        }
    }

    private func extractFirstWorkspacePath(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        if trimmed.hasPrefix("["),
           let data = trimmed.data(using: .utf8),
           let items = try? JSONSerialization.jsonObject(with: data) as? [String] {
            for item in items {
                if let path = localPath(fromWorkspaceEntry: item) {
                    return path
                }
            }
            return nil
        }
        return localPath(fromWorkspaceEntry: trimmed)
    }

    private func localPath(fromWorkspaceEntry entry: String) -> String? {
        let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        if trimmed.hasPrefix("file://"),
           let url = URL(string: trimmed),
           url.isFileURL {
            return AgentMonitorAdapterSanitizer.normalizedPath(url.path)
        }
        return AgentMonitorAdapterSanitizer.normalizedPath(trimmed)
    }

    private func parseAntigravityTimestampMs(_ raw: String) -> UInt64? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        if let value = AgentMonitorAdapterSanitizer.epochMs(fromISO8601: trimmed) {
            return value
        }
        if let numeric = Double(trimmed) {
            return AgentMonitorAdapterSanitizer.normalizeEpoch(numeric)
        }
        // Normalize SQLite datetime strings like "2026-12-25 00:57:19.286138+00:00"
        // into RFC 3339 with millisecond precision for ISO8601DateFormatter.
        var normalized = trimmed
        if normalized.count >= 11 {
            let sepIndex = normalized.index(normalized.startIndex, offsetBy: 10)
            if normalized[sepIndex] == " " {
                normalized.replaceSubrange(sepIndex...sepIndex, with: "T")
            }
        }
        if let dotIndex = normalized.firstIndex(of: ".") {
            let fracStart = normalized.index(after: dotIndex)
            var fracEnd = fracStart
            while fracEnd < normalized.endIndex, normalized[fracEnd].isASCII, normalized[fracEnd].isNumber {
                fracEnd = normalized.index(after: fracEnd)
            }
            let fracDigits = normalized[fracStart..<fracEnd]
            if fracDigits.count > 3 {
                let kept = fracDigits.prefix(3)
                normalized.replaceSubrange(fracStart..<fracEnd, with: kept)
            }
        }
        if !normalized.hasSuffix("Z")
            && !normalized.contains("+")
            && normalized.dropFirst(10).firstIndex(of: "-") == nil {
            normalized.append("Z")
        }
        return AgentMonitorAdapterSanitizer.epochMs(fromISO8601: normalized)
    }

    // MARK: - Native read-only waiting/approval step inspection

    private struct WaitingStepSummary {
        let stepIndex: Int64
        let stepType: Int64
        let callID: String?
        let isUserInput: Bool
        let safeCoverage: String
    }

    private struct ConversationStepInspection {
        let turnCount: Int?
        let waitingStep: WaitingStepSummary?
    }

    /// Antigravity `CORTEX_STEP_STATUS_WAITING` enum value.
    private static let cortexStepStatusWaiting: Int64 = 9

    private func inspectConversationSteps(
        conversationID: String,
        conversationsDirectory: URL,
        checkWaiting: Bool
    ) -> ConversationStepInspection? {
        guard !conversationID.isEmpty,
              !conversationID.contains("/"),
              !conversationID.contains("\\"),
              !conversationID.contains("..") else {
            return nil
        }
        let convDB = conversationsDirectory.appendingPathComponent("\(conversationID).db")
        guard FileManager.default.fileExists(atPath: convDB.path) else {
            return nil
        }
        return AgentMonitorReadOnlySQLite.withDatabase(at: convDB, busyTimeoutMs: 50) { db in
            guard AgentMonitorReadOnlySQLite.hasTable("steps", in: db) else {
                return nil
            }
            let cols = AgentMonitorReadOnlySQLite.columns(of: "steps", in: db)
            guard cols.contains("idx"),
                  cols.contains("step_type"),
                  cols.contains("status") else {
                return nil
            }

            // Count actual user-input turns (CORTEX_STEP_TYPE_USER_INPUT = 14; fallback to step_type = 1).
            var turnCount: Int?
            var countStmt: OpaquePointer?
            if sqlite3_prepare_v2(
                db,
                "SELECT SUM(CASE WHEN step_type = 14 THEN 1 ELSE 0 END), SUM(CASE WHEN step_type = 1 THEN 1 ELSE 0 END) FROM steps",
                -1,
                &countStmt,
                nil
            ) == SQLITE_OK, let countStmt {
                defer { sqlite3_finalize(countStmt) }
                if sqlite3_step(countStmt) == SQLITE_ROW {
                    let userInput14 = Int(sqlite3_column_int64(countStmt, 0))
                    let userInput1 = Int(sqlite3_column_int64(countStmt, 1))
                    let best = userInput14 > 0 ? userInput14 : userInput1
                    if best > 0 {
                        turnCount = min(best, 9_999)
                    }
                }
            }

            var waitingStep: WaitingStepSummary?
            if checkWaiting {
                let hasMetadata = cols.contains("metadata")
                let sql = "SELECT idx, COALESCE(step_type, 0), COALESCE(status, 0), "
                    + (hasMetadata ? "metadata" : "NULL")
                    + " FROM steps ORDER BY idx DESC LIMIT 16"
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
                   let stmt {
                    defer { sqlite3_finalize(stmt) }
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        let status = sqlite3_column_int64(stmt, 2)
                        guard status == Self.cortexStepStatusWaiting else {
                            continue
                        }
                        let stepIdx = sqlite3_column_int64(stmt, 0)
                        let stepType = sqlite3_column_int64(stmt, 1)
                        var metaData: Data?
                        if hasMetadata,
                           sqlite3_column_type(stmt, 3) == SQLITE_BLOB,
                           let bytes = sqlite3_column_blob(stmt, 3) {
                            let count = Int(sqlite3_column_bytes(stmt, 3))
                            if count > 0 && count <= 64 * 1024 {
                                metaData = Data(bytes: bytes, count: count)
                            }
                        }
                        let parsed = metaData.flatMap(parseWaitingToolMetadata)
                        let toolName = parsed?.toolName?.lowercased() ?? ""
                        let isUserInput = stepType == 138
                            || stepType == 82
                            || toolName == "ask_question"
                            || toolName == "notify_user"
                        let actionLabel = waitingActionLabel(
                            stepType: stepType,
                            toolName: toolName
                        )
                        let prefix = isUserInput ? "等待回复" : "等待审批"
                        let parts: [String]
                        if let detail = parsed?.summary, !detail.isEmpty {
                            parts = [prefix, actionLabel, detail]
                        } else {
                            parts = [prefix, actionLabel]
                        }
                        let coverage = sanitizeSafeWireCoverage(
                            parts.joined(separator: " · "),
                            fallback: isUserInput ? "等待回复 · Antigravity" : "等待审批 · Antigravity"
                        )
                        waitingStep = WaitingStepSummary(
                            stepIndex: stepIdx,
                            stepType: stepType,
                            callID: parsed?.callID,
                            isUserInput: isUserInput,
                            safeCoverage: coverage
                        )
                        break
                    }
                }
            }
            return ConversationStepInspection(
                turnCount: turnCount,
                waitingStep: waitingStep
            )
        } ?? nil
    }

    private func waitingActionLabel(stepType: Int64, toolName: String) -> String {
        if !toolName.isEmpty {
            if toolName == "run_command" || toolName.contains("command") || toolName.contains("shell") {
                return "执行命令"
            }
            if toolName == "edit_file"
                || toolName == "write_file"
                || toolName.contains("replace_file")
                || toolName.contains("file_change") {
                return "修改文件"
            }
            if toolName == "ask_question" {
                return "提问确认"
            }
            if toolName == "notify_user" {
                return "等待回复"
            }
            if toolName.hasPrefix("mcp_") {
                return "MCP 工具"
            }
            if toolName.contains("browser") {
                return "浏览器操作"
            }
            let safeTool = sanitizeSafeWireCoverage(toolName, fallback: "")
            if !safeTool.isEmpty {
                return safeTool
            }
        }
        switch stepType {
        case 21: return "执行命令"
        case 38: return "MCP 工具"
        case 40, 41, 103: return "工具调用"
        case 82: return "等待回复"
        case 85: return "浏览器操作"
        case 86: return "修改文件"
        case 100: return "终端输入"
        case 126: return "修改 Notebook"
        case 138: return "提问确认"
        default: return "操作确认"
        }
    }

    private struct ParsedWaitingToolMetadata {
        let callID: String?
        let toolName: String?
        let summary: String?
    }

    private func parseWaitingToolMetadata(_ data: Data) -> ParsedWaitingToolMetadata? {
        let topFields = decodeProtobufFields(data)
        guard let toolCallBytes = topFields.first(where: { $0.number == 4 && $0.wireType == 2 })?.bytes else {
            return nil
        }
        let callFields = decodeProtobufFields(toolCallBytes)
        let callID = callFields
            .first(where: { $0.number == 1 && $0.wireType == 2 })
            .flatMap { String(data: $0.bytes, encoding: .utf8) }
        let toolName = callFields
            .first(where: { $0.number == 2 && $0.wireType == 2 })
            .flatMap { String(data: $0.bytes, encoding: .utf8) }
        let argsJSON = callFields
            .first(where: { $0.number == 3 && $0.wireType == 2 })
            .flatMap { $0.bytes.count <= 32 * 1024 ? $0.bytes : nil }
        let summary = argsJSON.flatMap {
            extractSafeSummaryFromToolArgs(toolName: toolName ?? "", argsData: $0)
        }
        return ParsedWaitingToolMetadata(
            callID: callID,
            toolName: toolName,
            summary: summary
        )
    }

    private func extractSafeSummaryFromToolArgs(
        toolName: String,
        argsData: Data
    ) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: argsData) as? [String: Any] else {
            return nil
        }
        // Prefer Antigravity's own concise human summary field (`toolSummary`).
        if let toolSummary = obj["toolSummary"] as? String {
            let clean = sanitizeSafeWireCoverage(toolSummary, fallback: "")
            if !clean.isEmpty {
                return clean
            }
        }
        // For file writes/edits, show basename only (never full path).
        for pathKey in ["Path", "TargetFile", "path", "filePath"] {
            if let rawPath = obj[pathKey] as? String,
               let base = AgentMonitorAdapterSanitizer.basename(rawPath) {
                let clean = sanitizeSafeWireCoverage(base, fallback: "")
                if !clean.isEmpty {
                    return clean
                }
            }
        }
        // For ask_question, show the first question's sanitized summary and options.
        if let questions = obj["questions"] as? [[String: Any]],
           let first = questions.first,
           let firstQ = first["question"] as? String {
            var pieces: [String] = []
            let cleanQ = sanitizeSafeWireCoverage(firstQ, fallback: "")
            if !cleanQ.isEmpty {
                pieces.append(cleanQ)
            }
            if let opts = first["options"] as? [String], !opts.isEmpty {
                let cleanOpts = opts.prefix(4).compactMap { opt -> String? in
                    let c = sanitizeSafeWireCoverage(opt, fallback: "")
                    return c.isEmpty ? nil : c
                }
                if !cleanOpts.isEmpty {
                    pieces.append("选项(" + cleanOpts.joined(separator: "·") + ")")
                }
            }
            if !pieces.isEmpty {
                let combined = sanitizeSafeWireCoverage(pieces.joined(separator: " · "), fallback: "")
                if !combined.isEmpty {
                    return combined
                }
            }
        }
        // For notify_user reviewing artifacts, show basenames of PathsToReview or concise Message.
        if let reviewPaths = obj["PathsToReview"] as? [String], !reviewPaths.isEmpty {
            let bases = reviewPaths.prefix(3).compactMap {
                AgentMonitorAdapterSanitizer.basename($0)
            }
            if !bases.isEmpty {
                let clean = sanitizeSafeWireCoverage(bases.joined(separator: " "), fallback: "")
                if !clean.isEmpty {
                    return clean
                }
            }
        }
        if let message = obj["Message"] as? String {
            let firstLine = message
                .split(whereSeparator: \.isNewline)
                .first
                .map(String.init) ?? ""
            let lower = firstLine.lowercased()
            if !firstLine.isEmpty
                && !lower.contains("://")
                && !lower.contains("bearer ")
                && !firstLine.contains("/Users/")
                && !firstLine.contains("/Volumes/") {
                let clean = sanitizeSafeWireCoverage(firstLine, fallback: "")
                if !clean.isEmpty {
                    return clean
                }
            }
        }
        // For run_command without toolSummary, show only the safe command verb/subcommand
        // (up to 2 tokens, stripping path prefixes & secrets).
        if let cmd = obj["CommandLine"] as? String {
            let tokens = cmd.split(whereSeparator: { $0.isWhitespace }).prefix(2)
            let safeTokens: [String] = tokens.compactMap { token in
                let raw = String(token)
                if raw.contains("=") || raw.contains("/") || raw.contains("$") {
                    return raw.hasPrefix("/")
                        ? URL(fileURLWithPath: raw).lastPathComponent
                        : nil
                }
                return raw
            }
            if !safeTokens.isEmpty {
                let clean = sanitizeSafeWireCoverage(safeTokens.joined(separator: " "), fallback: "")
                if !clean.isEmpty {
                    return clean
                }
            }
        }
        return nil
    }

    private func sanitizeSafeWireCoverage(
        _ raw: String,
        fallback: String
    ) -> String {
        let allowedPunct = Set(" _-.·()[]#".unicodeScalars)
        var out = ""
        var bytes = 0
        var lastWasSpace = false
        for scalar in raw.unicodeScalars {
            let ch: Character
            if CharacterSet.alphanumerics.contains(scalar) || allowedPunct.contains(scalar) {
                ch = Character(scalar)
                if ch == " " {
                    if lastWasSpace || out.isEmpty { continue }
                    lastWasSpace = true
                } else {
                    lastWasSpace = false
                }
            } else {
                if lastWasSpace || out.isEmpty { continue }
                ch = " "
                lastWasSpace = true
            }
            let s = String(ch)
            if bytes + s.utf8.count > 112 {
                break
            }
            out.append(s)
            bytes += s.utf8.count
        }
        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    private struct ProtoField {
        let number: UInt64
        let wireType: UInt8
        let bytes: Data
    }

    private func decodeProtobufFields(_ data: Data) -> [ProtoField] {
        let bytes = [UInt8](data)
        var index = 0
        var result: [ProtoField] = []

        func readVarint() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while index < bytes.count && shift < 64 {
                let b = bytes[index]
                index += 1
                value |= UInt64(b & 0x7F) << shift
                if (b & 0x80) == 0 {
                    return value
                }
                shift += 7
            }
            return nil
        }

        while index < bytes.count && result.count < 64 {
            guard let tag = readVarint(), tag > 0 else {
                break
            }
            let fieldNumber = tag >> 3
            let wireType = UInt8(tag & 0x07)
            switch wireType {
            case 0:
                guard readVarint() != nil else { return result }
            case 1:
                guard index + 8 <= bytes.count else { return result }
                index += 8
            case 2:
                guard let len = readVarint(),
                      len <= UInt64(bytes.count - index) else {
                    return result
                }
                let length = Int(len)
                let slice = Data(bytes[index..<(index + length)])
                index += length
                result.append(ProtoField(number: fieldNumber, wireType: 2, bytes: slice))
            case 5:
                guard index + 4 <= bytes.count else { return result }
                index += 4
            default:
                return result
            }
        }
        return result
    }
}

// MARK: - Orca

struct AgentMonitorOrcaAdapter: AgentMonitorReadOnlySourceAdapter {
    typealias CommandRunner = @Sendable (String, [String], TimeInterval) -> CommandResult

    struct CommandResult: Sendable {
        let exitCode: Int32
        let stdout: Data
        let timedOut: Bool
    }

    let source: AgentMonitorSource = .orca
    private let executableOverride: String?
    private let commandRunner: CommandRunner
    private let maxSessions: Int
    private let timeoutSeconds: TimeInterval

    init(
        executableOverride: String? = nil,
        commandRunner: CommandRunner? = nil,
        maxSessions: Int = 64,
        timeoutSeconds: TimeInterval = 2.5
    ) {
        self.executableOverride = executableOverride
        self.commandRunner = commandRunner ?? { executable, arguments, timeout in
            Self.runReadOnlyCLI(
                executable: executable,
                arguments: arguments,
                timeoutSeconds: timeout
            )
        }
        self.maxSessions = max(1, maxSessions)
        self.timeoutSeconds = max(0.2, timeoutSeconds)
    }

    func collect(context: AgentMonitorAdapterContext) -> AgentMonitorAdapterOutput {
        guard let executable = resolveExecutable(context: context) else {
            return AgentMonitorAdapterOutput(
                health: AgentMonitorAdapterHealth(
                    source: source,
                    status: "offline",
                    hostVersion: "Orca CLI",
                    coverage: "Orca CLI agent list (read-only)",
                    confidence: "unknown",
                    observedAtMs: context.nowMs,
                    detail: "未检测到 Orca CLI 可执行文件"
                ),
                records: []
            )
        }

        let result = commandRunner(
            executable,
            ["agent", "list", "--environment", "local", "--json"],
            timeoutSeconds
        )
        if result.timedOut {
            return AgentMonitorAdapterOutput(
                health: AgentMonitorAdapterHealth(
                    source: source,
                    status: "degraded",
                    hostVersion: "Orca CLI",
                    coverage: "Orca CLI agent list (read-only)",
                    confidence: "unknown",
                    observedAtMs: context.nowMs,
                    detail: "查询 Orca CLI 会话列表超时"
                ),
                records: []
            )
        }
        guard !result.stdout.isEmpty,
              let envelope = try? JSONDecoder().decode(OrcaListEnvelope.self, from: result.stdout) else {
            return AgentMonitorAdapterOutput(
                health: AgentMonitorAdapterHealth(
                    source: source,
                    status: result.exitCode == 0 ? "degraded" : "offline",
                    hostVersion: "Orca CLI",
                    coverage: "Orca CLI agent list (read-only)",
                    confidence: "unknown",
                    observedAtMs: context.nowMs,
                    detail: result.exitCode == 0
                        ? "Orca CLI 返回内容无法解析"
                        : "Orca 当前未运行或无法读取本地运行时"
                ),
                records: []
            )
        }

        if envelope.ok == false {
            let errorCode = (envelope.error?.code ?? "").lowercased()
            let offline = errorCode.contains("not_running")
                || errorCode.contains("unavailable")
                || errorCode.contains("connect")
            return AgentMonitorAdapterOutput(
                health: AgentMonitorAdapterHealth(
                    source: source,
                    status: offline ? "offline" : "degraded",
                    hostVersion: "Orca CLI",
                    coverage: "Orca CLI agent list (read-only)",
                    confidence: "unknown",
                    observedAtMs: context.nowMs,
                    detail: offline
                        ? "Orca 当前未运行或运行时暂不可用"
                        : "Orca 只读查询返回错误（\(errorCode.isEmpty ? "unknown" : errorCode)）"
                ),
                records: []
            )
        }

        guard let agents = envelope.result?.agents else {
            return AgentMonitorAdapterOutput(
                health: AgentMonitorAdapterHealth(
                    source: source,
                    status: "degraded",
                    hostVersion: "Orca CLI",
                    coverage: "Orca CLI agent list (read-only)",
                    confidence: "unknown",
                    observedAtMs: context.nowMs,
                    detail: "Orca CLI 返回结构缺少 agents 列表"
                ),
                records: []
            )
        }

        let truncated = envelope.result?.truncated == true
        let activeStaleAfterMs: UInt64 = 600_000
        let retentionMs: UInt64 = 86_400_000
        let coverage = truncated
            ? "Orca CLI agent list (read-only - truncated)"
            : "Orca CLI agent list (read-only)"

        var records: [AgentMonitorAdapterRecord] = []
        var seenSessionIDs = Set<String>()

        for entry in agents {
            let rawID = (entry.orcaSessionId ?? entry.sessionId ?? entry.id ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawID.isEmpty,
                  seenSessionIDs.insert(rawID).inserted else {
                continue
            }

            let updatedAt = entry.updatedAt?.milliseconds ?? context.nowMs
            let age = context.nowMs > updatedAt ? context.nowMs - updatedAt : 0
            let (phase, confidence, stale) = mapState(
                rawState: entry.state ?? entry.status ?? "",
                waitingFor: entry.waitingFor ?? entry.waiting_for ?? "",
                outcome: entry.outcome ?? entry.terminationReason ?? "",
                ageMs: age,
                staleAfterMs: activeStaleAfterMs
            )
            let isLive = phase == "running"
                || phase == "waiting_approval"
                || phase == "waiting_input"
                || phase == "background"
                || phase == "loaded"
            if !isLive && age > retentionMs {
                continue
            }

            let projectLabel = resolveProjectLabel(
                repo: entry.repo,
                workspace: entry.workspace
            )
            let taskLabel = AgentMonitorAdapterSanitizer.toolSessionLabel(
                entry.title,
                allowToolDisplayTitles: context.allowToolDisplayTitles,
                hideSessionTitles: context.hideSessionTitles
            )
            let projectIdentity = entry.repo
                ?? entry.workspace
                ?? entry.worktreeId
                ?? rawID
            let turnRawID = entry.activeTurnId
                ?? entry.currentTurnId
                ?? "orca-\((entry.kind ?? "agent").lowercased())"

            let isActionable = (phase == "waiting_approval" || phase == "waiting_input") && !stale
            records.append(
                AgentMonitorAdapterRecord(
                    source: source,
                    hostAlias: context.hostAlias,
                    sessionRawID: rawID,
                    turnRawID: turnRawID,
                    projectIdentity: projectIdentity,
                    projectLabel: projectLabel,
                    taskLabel: taskLabel,
                    phase: phase,
                    confidence: confidence,
                    coverage: coverage,
                    updatedAtMs: updatedAt,
                    lastProgressAtMs: updatedAt,
                    nowMs: context.nowMs,
                    actionable: isActionable,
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

        return AgentMonitorAdapterOutput(
            health: AgentMonitorAdapterHealth(
                source: source,
                status: truncated ? "degraded" : "ok",
                hostVersion: "Orca CLI",
                coverage: coverage,
                confidence: records.isEmpty ? "unknown" : "reported",
                observedAtMs: context.nowMs,
                detail: truncated
                    ? "Orca 返回列表已截断，仅展示部分会话状态"
                    : "已连接 Orca 只读 CLI 会话列表"
            ),
            records: records
        )
    }

    private func resolveExecutable(context: AgentMonitorAdapterContext) -> String? {
        if let override = executableOverride, !override.isEmpty {
            return override
        }
        let fm = FileManager.default
        if let envCLI = context.environment["ORCA_CLI_COMMAND"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           envCLI.hasPrefix("/"),
           fm.isExecutableFile(atPath: envCLI) {
            return envCLI
        }
        if let pathEnv = context.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = URL(fileURLWithPath: String(dir), isDirectory: true)
                    .appendingPathComponent("orca").path
                if fm.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }
        let standardCandidates = [
            "/usr/local/bin/orca",
            "/opt/homebrew/bin/orca",
            "/Applications/Orca.app/Contents/Resources/bin/orca",
            context.homeDirectory
                .appendingPathComponent("Applications/Orca.app/Contents/Resources/bin/orca")
                .path,
        ]
        for candidate in standardCandidates where fm.isExecutableFile(atPath: candidate) {
            return candidate
        }
        return nil
    }

    private func resolveProjectLabel(repo: String?, workspace: String?) -> String? {
        for raw in [repo, workspace] {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else {
                continue
            }
            if trimmed.hasPrefix("/") {
                if let name = AgentMonitorAdapterSanitizer.basename(trimmed) {
                    return name
                }
            } else if let name = AgentMonitorAdapterSanitizer.sanitizedLabel(trimmed) {
                return name
            }
        }
        return nil
    }

    private func mapState(
        rawState: String,
        waitingFor: String,
        outcome: String,
        ageMs: UInt64,
        staleAfterMs: UInt64
    ) -> (phase: String, confidence: String, stale: Bool) {
        let state = rawState
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        let wait = waitingFor
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        let outcomeToken = outcome
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")

        switch state {
        case "working", "running", "in_progress", "inprogress", "active":
            if ageMs > staleAfterMs {
                return ("stopped_unconfirmed", "inferred", true)
            }
            return ("running", "reported", false)
        case "blocked", "waiting":
            if ageMs > staleAfterMs {
                return ("stopped_unconfirmed", "inferred", true)
            }
            switch wait {
            case "approval", "permission", "permission_request", "permissionrequest", "tool_approval", "toolapproval":
                return ("waiting_approval", "reported", false)
            default:
                return ("waiting_input", "reported", false)
            }
        case "waiting_approval", "waitingapproval":
            if ageMs > staleAfterMs {
                return ("stopped_unconfirmed", "inferred", true)
            }
            return ("waiting_approval", "reported", false)
        case "waiting_input", "waitinginput":
            if ageMs > staleAfterMs {
                return ("stopped_unconfirmed", "inferred", true)
            }
            return ("waiting_input", "reported", false)
        case "done", "completed", "complete":
            switch outcomeToken {
            case "failed", "error", "failure":
                return ("failed", "reported", false)
            case "cancelled", "canceled", "interrupted", "aborted", "stopped_by_user":
                return ("cancelled", "reported", false)
            case "limited", "rate_limited", "ratelimited", "quota_exceeded", "quotaexceeded":
                return ("limited", "reported", false)
            default:
                return ("completed", "reported", false)
            }
        case "failed", "error":
            return ("failed", "reported", false)
        case "cancelled", "canceled", "interrupted", "aborted":
            return ("cancelled", "reported", false)
        case "limited", "rate_limited", "ratelimited", "quota_exceeded":
            return ("limited", "reported", false)
        case "stopped":
            return ("stopped_unconfirmed", "inferred", true)
        case "idle", "loaded":
            return ("loaded", "reported", false)
        default:
            return ("unknown", "unknown", false)
        }
    }

    private static func runReadOnlyCLI(
        executable: String,
        arguments: [String],
        timeoutSeconds: TimeInterval
    ) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        final class OutputBox: @unchecked Sendable {
            private let lock = NSLock()
            private var data = Data()
            private let maxBytes = 2 * 1024 * 1024

            func append(_ chunk: Data) {
                guard !chunk.isEmpty else { return }
                lock.lock()
                defer { lock.unlock() }
                if data.count < maxBytes {
                    let remaining = maxBytes - data.count
                    data.append(chunk.prefix(remaining))
                }
            }

            func snapshot() -> Data {
                lock.lock()
                defer { lock.unlock() }
                return data
            }
        }

        let box = OutputBox()
        let exitSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exitSemaphore.signal()
        }

        do {
            try process.run()
        } catch {
            return CommandResult(exitCode: -1, stdout: Data(), timedOut: false)
        }

        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let handle = stdoutPipe.fileHandleForReading
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty {
                    break
                }
                box.append(chunk)
            }
            readGroup.leave()
        }
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            _ = try? stderrPipe.fileHandleForReading.readToEnd()
            readGroup.leave()
        }

        let waitResult = exitSemaphore.wait(timeout: .now() + timeoutSeconds)
        if waitResult == .timedOut {
            process.terminate()
            _ = exitSemaphore.wait(timeout: .now() + 0.5)
            try? stdoutPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForReading.close()
            return CommandResult(exitCode: -1, stdout: Data(), timedOut: true)
        }

        _ = readGroup.wait(timeout: .now() + 0.5)
        return CommandResult(
            exitCode: process.terminationStatus,
            stdout: box.snapshot(),
            timedOut: false
        )
    }

    // Strict whitelist DTO: deliberately omits `lastAssistantMessage` and any
    // free-form transcript/message fields so they are never retained or emitted.
    private struct OrcaListEnvelope: Decodable {
        let ok: Bool?
        let result: ResultPayload?
        let error: ErrorPayload?

        struct ResultPayload: Decodable {
            let agents: [AgentEntry]?
            let truncated: Bool?
        }

        struct ErrorPayload: Decodable {
            let code: String?
        }

        struct AgentEntry: Decodable {
            let orcaSessionId: String?
            let sessionId: String?
            let id: String?
            let kind: String?
            let agent: String?
            let state: String?
            let status: String?
            let waitingFor: String?
            let waiting_for: String?
            let outcome: String?
            let terminationReason: String?
            let worktreeId: String?
            let workspace: String?
            let repo: String?
            let title: String?
            let updatedAt: FlexibleTimestamp?
            let activeTurnId: String?
            let currentTurnId: String?
        }
    }
}

// MARK: - 14. Gemini.app (macOS native com.google.GeminiMacOS)

/// Read-only adapter for macOS native Gemini.app (`com.google.GeminiMacOS`).
/// Inspects only non-encrypted conversation metadata in `ChatInfo2.store`
/// (`ZCHATUUID`, timestamps, turn counts — never reads `ZENCRYPTEDPROTOBYTES`)
/// combined with the tail of `Logs/diagnostic*.log` stream lifecycle events
/// (`openTurn`, `addStreamingConversation`, `RECV#`, `ProcessQuery complete`,
/// `removeStreamingConversation`, non-rollover `cancelActiveStream`).
struct AgentMonitorGeminiAdapter: AgentMonitorReadOnlySourceAdapter {
    let source: AgentMonitorSource = .gemini
    private let cacheDirectoryOverride: URL?
    private let appBundleURLOverride: URL?
    private let maxSessions: Int

    init(
        cacheDirectoryOverride: URL? = nil,
        appBundleURLOverride: URL? = nil,
        maxSessions: Int = 32
    ) {
        self.cacheDirectoryOverride = cacheDirectoryOverride
        self.appBundleURLOverride = appBundleURLOverride
        self.maxSessions = max(1, maxSessions)
    }

    func collect(context: AgentMonitorAdapterContext) -> AgentMonitorAdapterOutput {
        let fm = FileManager.default
        let cacheDir = cacheDirectoryOverride
            ?? context.homeDirectory
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Caches", isDirectory: true)
                .appendingPathComponent("com.google.GeminiMacOS", isDirectory: true)
        let appBundleURL = appBundleURLOverride
            ?? URL(fileURLWithPath: "/Applications/Gemini.app", isDirectory: true)

        let cacheExists = fm.fileExists(atPath: cacheDir.path)
        let appExists = fm.fileExists(atPath: appBundleURL.path)
        guard cacheExists || appExists else {
            return AgentMonitorAdapterOutput(
                health: AgentMonitorAdapterHealth(
                    source: source,
                    status: "offline",
                    hostVersion: "Gemini.app",
                    coverage: "Gemini.app SQLite and diagnostic log (read-only)",
                    confidence: "unknown",
                    observedAtMs: context.nowMs,
                    detail: "未检测到 Gemini.app 本地安装或缓存目录"
                ),
                records: []
            )
        }

        let chats = readChatMetadata(cacheDirectory: cacheDir, nowMs: context.nowMs)
        let stream = readLatestStreamState(cacheDirectory: cacheDir, nowMs: context.nowMs)
        let coverage = stream != nil
            ? "Gemini.app SQLite and diagnostic log (read-only)"
            : "Gemini.app SQLite metadata (read-only)"

        let staleThresholdMs: UInt64 = 1_800_000
        let retentionMs: UInt64 = 3_600_000
        let pendingReplyWindowMs: UInt64 = 120_000

        var records: [AgentMonitorAdapterRecord] = []
        var streamAppliedToChat = false

        for (index, chat) in chats.enumerated() {
            var phase = "completed"
            var confidence = "reported"
            var stale = false
            var updatedAtMs = chat.updatedAtMs
            var turnNumber = max(1, chat.userTurnCount)

            let isNewestChat = (index == 0)
            if isNewestChat,
               let stream,
               streamMatchesNewestChat(stream: stream, chat: chat)
            {
                streamAppliedToChat = true
                updatedAtMs = max(updatedAtMs, stream.lastActivityMs)
                turnNumber = max(turnNumber, stream.turnOrdinal)
                switch stream.phase {
                case .running:
                    let idleMs = context.nowMs > stream.lastActivityMs
                        ? context.nowMs - stream.lastActivityMs
                        : 0
                    if idleMs > staleThresholdMs {
                        phase = "stopped_unconfirmed"
                        stale = true
                        confidence = "inferred"
                    } else {
                        phase = "running"
                        stale = false
                        confidence = "reported"
                    }
                case .completed:
                    phase = "completed"
                    stale = false
                    confidence = "reported"
                case .cancelled:
                    phase = "cancelled"
                    stale = false
                    confidence = "reported"
                }
            } else {
                guard chat.messageCount > 0 else {
                    continue
                }
                let age = context.nowMs > updatedAtMs ? context.nowMs - updatedAtMs : 0
                if chat.lastIsUserTurn,
                   age <= pendingReplyWindowMs,
                   (stream == nil || stream!.lastActivityMs <= updatedAtMs)
                {
                    phase = "running"
                    confidence = "inferred"
                }
            }

            let age = context.nowMs > updatedAtMs ? context.nowMs - updatedAtMs : 0
            if (phase == "completed" || phase == "cancelled"), age > retentionMs {
                continue
            }

            records.append(
                AgentMonitorAdapterRecord(
                    source: source,
                    hostAlias: context.hostAlias,
                    sessionRawID: chat.chatUUID,
                    turnRawID: "gemini-turn-\(turnNumber)",
                    projectIdentity: "gemini-desktop",
                    projectLabel: "Gemini",
                    taskLabel: nil,
                    phase: phase,
                    confidence: confidence,
                    coverage: coverage,
                    updatedAtMs: updatedAtMs,
                    lastProgressAtMs: updatedAtMs,
                    nowMs: context.nowMs,
                    actionable: false,
                    stale: stale,
                    turnNumber: turnNumber
                )
            )
            if records.count >= maxSessions {
                break
            }
        }

        if !streamAppliedToChat, let stream {
            let age = context.nowMs > stream.lastActivityMs
                ? context.nowMs - stream.lastActivityMs
                : 0
            let phase: String
            let stale: Bool
            let confidence: String
            switch stream.phase {
            case .running:
                if age > staleThresholdMs {
                    phase = "stopped_unconfirmed"
                    stale = true
                    confidence = "inferred"
                } else {
                    phase = "running"
                    stale = false
                    confidence = "reported"
                }
            case .completed:
                phase = "completed"
                stale = false
                confidence = "reported"
            case .cancelled:
                phase = "cancelled"
                stale = false
                confidence = "reported"
            }
            if phase == "running" || phase == "stopped_unconfirmed" || age <= retentionMs {
                let turnNumber = max(1, stream.turnOrdinal)
                records.insert(
                    AgentMonitorAdapterRecord(
                        source: source,
                        hostAlias: context.hostAlias,
                        sessionRawID: "gemini-active-stream",
                        turnRawID: "gemini-turn-\(turnNumber)",
                        projectIdentity: "gemini-desktop",
                        projectLabel: "Gemini",
                        taskLabel: nil,
                        phase: phase,
                        confidence: confidence,
                        coverage: coverage,
                        updatedAtMs: stream.lastActivityMs,
                        lastProgressAtMs: stream.lastActivityMs,
                        nowMs: context.nowMs,
                        actionable: false,
                        stale: stale,
                        turnNumber: turnNumber
                    ),
                    at: 0
                )
            }
        }

        return AgentMonitorAdapterOutput(
            health: AgentMonitorAdapterHealth(
                source: source,
                status: "ok",
                hostVersion: "Gemini.app",
                coverage: coverage,
                confidence: records.isEmpty ? "unknown" : "reported",
                observedAtMs: context.nowMs,
                detail: records.isEmpty
                    ? "已连接 Gemini.app，当前无近期活跃会话"
                    : "已读取 \(records.count) 个 Gemini.app 会话状态"
            ),
            records: records
        )
    }

    private struct ChatRow {
        let chatUUID: String
        let updatedAtMs: UInt64
        let messageCount: Int
        let userTurnCount: Int
        let lastIsUserTurn: Bool
    }

    private enum StreamPhase {
        case running
        case completed
        case cancelled
    }

    private struct StreamState {
        let phase: StreamPhase
        let lastActivityMs: UInt64
        let turnOrdinal: Int
    }

    private func streamMatchesNewestChat(
        stream: StreamState,
        chat: ChatRow
    ) -> Bool {
        let twoHoursMs: UInt64 = 7_200_000
        let diff = stream.lastActivityMs > chat.updatedAtMs
            ? stream.lastActivityMs - chat.updatedAtMs
            : chat.updatedAtMs - stream.lastActivityMs
        return diff <= twoHoursMs
    }

    private func readChatMetadata(
        cacheDirectory: URL,
        nowMs: UInt64
    ) -> [ChatRow] {
        let storeURLs = discoverChatInfoStores(in: cacheDirectory)
        guard !storeURLs.isEmpty else {
            return []
        }

        var byUUID: [String: ChatRow] = [:]
        let coreDataEpochOffset: Double = 978_307_200.0
        let limit = maxSessions * 2

        for storeURL in storeURLs {
            let rows: [ChatRow] = AgentMonitorReadOnlySQLite.withDatabase(at: storeURL) { database in
                guard AgentMonitorReadOnlySQLite.hasTable("ZCHATINFOSTOREDMODEL", in: database) else {
                    return []
                }
                let hasMessages = AgentMonitorReadOnlySQLite.hasTable("ZCHATMESSAGESTOREDMODEL", in: database)
                let sql: String
                if hasMessages {
                    sql = """
                    SELECT COALESCE(c.ZCHATUUID, ''),
                           COALESCE(c.ZLASTUPDATEDTIME, 0),
                           COUNT(m.Z_PK),
                           SUM(CASE WHEN COALESCE(m.ZISUSERTURN, 0) = 1 THEN 1 ELSE 0 END),
                           MAX(COALESCE(m.ZCREATEDTIME, 0)),
                           COALESCE((
                               SELECT m2.ZISUSERTURN
                               FROM ZCHATMESSAGESTOREDMODEL AS m2
                               WHERE m2.ZCHATUUID = c.ZCHATUUID
                               ORDER BY COALESCE(m2.ZMESSAGEINDEX, 0) DESC,
                                        COALESCE(m2.ZCREATEDTIME, 0) DESC,
                                        m2.Z_PK DESC
                               LIMIT 1
                           ), 0)
                    FROM ZCHATINFOSTOREDMODEL AS c
                    LEFT JOIN ZCHATMESSAGESTOREDMODEL AS m ON m.ZCHATUUID = c.ZCHATUUID
                    GROUP BY c.ZCHATUUID
                    ORDER BY COALESCE(c.ZLASTUPDATEDTIME, 0) DESC
                    LIMIT \(limit)
                    """
                } else {
                    sql = """
                    SELECT COALESCE(ZCHATUUID, ''),
                           COALESCE(ZLASTUPDATEDTIME, 0),
                           0, 0, 0, 0
                    FROM ZCHATINFOSTOREDMODEL
                    ORDER BY COALESCE(ZLASTUPDATEDTIME, 0) DESC
                    LIMIT \(limit)
                    """
                }
                var statement: OpaquePointer?
                guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
                      let statement else {
                    return []
                }
                defer {
                    sqlite3_finalize(statement)
                }

                var result: [ChatRow] = []
                while sqlite3_step(statement) == SQLITE_ROW {
                    let uuid = AgentMonitorReadOnlySQLite.text(statement, 0)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !uuid.isEmpty else { continue }
                    let chatCoreDataSec = sqlite3_column_double(statement, 1)
                    let msgCount = Int(sqlite3_column_int64(statement, 2))
                    let userTurnCount = Int(sqlite3_column_int64(statement, 3))
                    let maxMsgCoreDataSec = sqlite3_column_double(statement, 4)
                    let lastIsUser = sqlite3_column_int64(statement, 5) == 1

                    let bestCoreDataSec = max(chatCoreDataSec, maxMsgCoreDataSec)
                    guard bestCoreDataSec > 0 else { continue }
                    let unixMs = UInt64(max(1, ((bestCoreDataSec + coreDataEpochOffset) * 1_000.0).rounded()))
                    let clampedMs = min(unixMs, nowMs)
                    result.append(
                        ChatRow(
                            chatUUID: uuid,
                            updatedAtMs: clampedMs,
                            messageCount: msgCount,
                            userTurnCount: userTurnCount,
                            lastIsUserTurn: lastIsUser
                        )
                    )
                }
                return result
            } ?? []

            for row in rows {
                if let existing = byUUID[row.chatUUID] {
                    if row.updatedAtMs > existing.updatedAtMs {
                        byUUID[row.chatUUID] = row
                    }
                } else {
                    byUUID[row.chatUUID] = row
                }
            }
        }

        return byUUID.values.sorted { lhs, rhs in
            if lhs.updatedAtMs != rhs.updatedAtMs {
                return lhs.updatedAtMs > rhs.updatedAtMs
            }
            return lhs.chatUUID < rhs.chatUUID
        }
    }

    private func discoverChatInfoStores(in cacheDirectory: URL) -> [URL] {
        let fm = FileManager.default
        let geminiDir = cacheDirectory.appendingPathComponent("Gemini", isDirectory: true)
        var stores: [URL] = []
        let direct = geminiDir.appendingPathComponent("ChatInfo2.store")
        if fm.fileExists(atPath: direct.path) {
            stores.append(direct)
        }
        if let children = try? fm.contentsOfDirectory(
            at: geminiDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for child in children {
                let candidate = child.appendingPathComponent("ChatInfo2.store")
                if fm.fileExists(atPath: candidate.path) {
                    stores.append(candidate)
                }
            }
        }
        return stores
    }

    private func readLatestStreamState(
        cacheDirectory: URL,
        nowMs: UInt64
    ) -> StreamState? {
        let fm = FileManager.default
        let logsDir = cacheDirectory.appendingPathComponent("Logs", isDirectory: true)
        guard let entries = try? fm.contentsOfDirectory(
            at: logsDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        let diagnosticLogs = entries.filter {
            let name = $0.lastPathComponent
            return name.hasPrefix("diagnostic") && name.hasSuffix(".log")
        }
        guard let newestLog = diagnosticLogs.max(by: { lhs, rhs in
            (fileModificationMs(lhs) ?? 0) < (fileModificationMs(rhs) ?? 0)
        }) else {
            return nil
        }

        guard let tailData = readTailData(at: newestLog, maxBytes: 512 * 1024),
              let text = String(data: tailData, encoding: .utf8)
                ?? String(bytes: tailData, encoding: .isoLatin1) else {
            return nil
        }

        var phase: StreamPhase?
        var lastActivityMs: UInt64 = 0
        var turnOrdinal = 0
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)

        for rawLine in lines {
            let line = String(rawLine)
            guard line.count >= 20 else { continue }

            let isStart = line.contains("RobinProcessQueryStreamer.swift openTurn(")
                || line.contains("[Stream] SEND#1: initialRequest")
                || line.contains("ConversationUpdateMonitor: addStreamingConversation() called.")
                || line.contains("RobinProcessQueryStreamer.swift openResume(")
                || line.contains("[Stream] Resuming turn")
            let isHeartbeat = line.contains("RobinProcessQueryStreamer.swift finishGenerateResponse(")
                || line.contains("RobinProcessQueryStreamer.swift ensureRemoteToolSession(")
                || line.contains("RemoteControlServiceImpl.swift runSingleStream(")
                || line.contains("RemoteControlServiceImpl.swift runRemoteToolSession(")
                || line.contains("Suppressing push refresh — streaming is active")
            let isComplete = line.contains("[Stream] ProcessQuery complete")
                || line.contains("ConversationUpdateMonitor: removeStreamingConversation() called.")
            let isCancel = line.contains("cancelActiveStream(reason:")
                && !line.contains("proactiveRollover")

            guard isStart || isHeartbeat || isComplete || isCancel else {
                continue
            }
            guard let tsMs = Self.parseDiagnosticTimestampMs(line) else {
                continue
            }
            let clampedMs = min(tsMs, nowMs)

            if isComplete {
                phase = .completed
                lastActivityMs = max(lastActivityMs, clampedMs)
            } else if isCancel {
                phase = .cancelled
                lastActivityMs = max(lastActivityMs, clampedMs)
            } else if isStart {
                if line.contains("RobinProcessQueryStreamer.swift openTurn(")
                    || line.contains("[Stream] SEND#1: initialRequest")
                {
                    turnOrdinal += 1
                }
                phase = .running
                lastActivityMs = max(lastActivityMs, clampedMs)
            } else if isHeartbeat {
                if phase == nil || phase == .running {
                    phase = .running
                    lastActivityMs = max(lastActivityMs, clampedMs)
                }
            }
        }

        guard let resolvedPhase = phase, lastActivityMs > 0 else {
            return nil
        }
        return StreamState(
            phase: resolvedPhase,
            lastActivityMs: lastActivityMs,
            turnOrdinal: max(1, turnOrdinal)
        )
    }

    private func readTailData(at url: URL, maxBytes: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer {
            try? handle.close()
        }
        guard let fileSize = try? handle.seekToEnd() else {
            return nil
        }
        let limit = UInt64(max(1, maxBytes))
        let startOffset = fileSize > limit ? fileSize - limit : 0
        do {
            try handle.seek(toOffset: startOffset)
            return try handle.readToEnd()
        } catch {
            return nil
        }
    }

    /// Parses Gemini.app diagnostic UTC timestamp prefix `YYYYMMDD-HHMMSS.mmm`.
    static func parseDiagnosticTimestampMs(_ line: String) -> UInt64? {
        let bytes = Array(line.utf8)
        guard bytes.count >= 19,
              bytes[8] == 0x2D, // '-'
              bytes[15] == 0x2E // '.'
        else {
            return nil
        }
        func digits(_ start: Int, _ count: Int) -> Int? {
            var value = 0
            for i in start..<(start + count) {
                let b = bytes[i]
                guard b >= 48 && b <= 57 else { return nil }
                value = value * 10 + Int(b - 48)
            }
            return value
        }
        guard let year = digits(0, 4),
              let month = digits(4, 2), (1...12).contains(month),
              let day = digits(6, 2), (1...31).contains(day),
              let hour = digits(9, 2), (0...23).contains(hour),
              let minute = digits(11, 2), (0...59).contains(minute),
              let second = digits(13, 2), (0...60).contains(second),
              let millis = digits(16, 3)
        else {
            return nil
        }
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        guard let date = components.date else {
            return nil
        }
        let sec = date.timeIntervalSince1970
        guard sec.isFinite, sec > 0 else {
            return nil
        }
        return UInt64(sec) * 1_000 + UInt64(millis)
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
