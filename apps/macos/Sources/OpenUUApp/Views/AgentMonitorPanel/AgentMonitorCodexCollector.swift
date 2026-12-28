import CryptoKit
import Foundation

struct AgentMonitorCodexCollectorConfiguration {
    let sessionsDirectory: URL
    let hostAlias: String
    let streamID: String
    let maxRecentFiles: Int
    let terminalRetention: TimeInterval
    let runningStaleInterval: TimeInterval
    let maxLineBytes: Int
    let metadataStore: AgentMonitorCodexMetadataStore?
    let metadataRefreshInterval: TimeInterval

    init(
        sessionsDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/sessions", isDirectory: true),
        hostAlias: String = "本机 OpenUU Host",
        streamID: String = "codex-jsonl-local",
        maxRecentFiles: Int = 24,
        terminalRetention: TimeInterval = 3600,
        runningStaleInterval: TimeInterval = 1800,
        maxLineBytes: Int = 262144,
        metadataStore: AgentMonitorCodexMetadataStore? = nil,
        metadataRefreshInterval: TimeInterval = 15
    ) {
        self.sessionsDirectory = sessionsDirectory
        self.hostAlias = hostAlias
        self.streamID = streamID
        self.maxRecentFiles = maxRecentFiles
        self.terminalRetention = terminalRetention
        self.runningStaleInterval = runningStaleInterval
        self.maxLineBytes = maxLineBytes
        self.metadataStore = metadataStore
        self.metadataRefreshInterval = metadataRefreshInterval
    }
}

final class AgentMonitorCodexCollector {
    private(set) var visibleTaskCount: Int = 0
    private(set) var sourceHealthy: Bool = false

    private let configuration: AgentMonitorCodexCollectorConfiguration
    private let now: () -> Date
    private let fileManager: FileManager
    private let safeHostAlias: String
    private let iso8601Formatter: ISO8601DateFormatter
    private let iso8601FractionalFormatter: ISO8601DateFormatter

    private var fileStates: [String: TrackedFileState] = [:]
    private var headerNonUserCache: [String: HeaderClassification] = [:]
    private var lastWatermark: UInt64 = 0
    private var lastSentHealth: Bool?
    private var lastSentRecords: [ProjectedRecord]?
    private var forcedSnapshotRequested = false
    private var metadataCache: [String: AgentMonitorCodexMetadata] = [:]
    private var metadataNonUserSessionIDs: Set<String> = []
    private var metadataKnownSessionIDs: Set<String> = []
    private var lastMetadataRefreshMs: UInt64?

    init(
        configuration: AgentMonitorCodexCollectorConfiguration = .init(),
        now: @escaping () -> Date = Date.init
    ) {
        self.configuration = configuration
        self.now = now
        self.fileManager = FileManager.default
        self.safeHostAlias = Self.sanitizedHostAlias(configuration.hostAlias)

        let standardFormatter = ISO8601DateFormatter()
        standardFormatter.formatOptions = [.withInternetDateTime]
        self.iso8601Formatter = standardFormatter

        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.iso8601FractionalFormatter = fractionalFormatter
    }

    func poll(includeMetadata: Bool = false) -> String? {
        let nowMs = Self.millisecondsSinceEpoch(now())
        let scan = scanRecentFiles()

        var allFilesReadable = scan.healthy
        let selectedKeys = Set(scan.files.map(\.pathKey))

        if scan.healthy {
            fileStates = fileStates.filter { selectedKeys.contains($0.key) }

            for candidate in scan.files {
                var state = fileStates[candidate.pathKey] ?? TrackedFileState(candidate: candidate)
                do {
                    try update(
                        state: &state,
                        candidate: candidate,
                        nowMs: nowMs
                    )
                    fileStates[candidate.pathKey] = state
                } catch {
                    allFilesReadable = false
                }
            }
        } else {
            fileStates.removeAll(keepingCapacity: false)
        }

        let hasOversizedLifecycleGap = fileStates.values.contains {
            !$0.isNonUserSession && $0.hasOversizedLifecycleGap
        }
        sourceHealthy = scan.healthy && allFilesReadable && !hasOversizedLifecycleGap
        let baseRecords = makeProjectedRecords(nowMs: nowMs)
        let projectedRecords = applyingMetadataAndNonUserFilter(
            to: baseRecords,
            includeMetadata: includeMetadata,
            nowMs: nowMs
        )
        visibleTaskCount = projectedRecords.count

        let healthChanged = lastSentHealth != sourceHealthy
        let recordsChanged = lastSentRecords != projectedRecords
        let isFirstSnapshot = lastSentRecords == nil
        guard forcedSnapshotRequested || isFirstSnapshot || healthChanged || recordsChanged else {
            return nil
        }

        let watermark: UInt64
        if lastWatermark == .max {
            watermark = .max
        } else {
            watermark = max(lastWatermark + 1, nowMs)
        }

        let payload = SnapshotPayload(
            streamID: configuration.streamID,
            watermark: watermark,
            earliestReplayable: 0,
            generatedAtMs: nowMs,
            sources: [
                SourcePayload(
                    source: Constants.source,
                    status: sourceHealthy ? "ok" : "degraded",
                    hostVersion: Constants.hostVersion,
                    coverage: Constants.coverage,
                    confidence: Constants.confidence,
                    observedAtMs: nowMs
                )
            ],
            records: projectedRecords.map(\.payload)
        )

        guard let data = try? JSONEncoder().encode(payload),
              let json = String(data: data, encoding: .utf8)
        else {
            return nil
        }

        lastWatermark = watermark
        lastSentHealth = sourceHealthy
        lastSentRecords = projectedRecords
        forcedSnapshotRequested = false
        return json
    }

    func requestForcedSnapshot() {
        forcedSnapshotRequested = true
    }
}

private extension AgentMonitorCodexCollector {
    enum Constants {
        static let source = "codex"
        static let hostVersion = "Codex JSONL"
        static let coverage = "Codex JSONL lifecycle (read-only)"
        static let confidence = "reported"
        static let maxVisibleRecords = 64
        static let readChunkSize = 64 * 1024
        static let fingerprintWindow = 64
        static let maxLabelBytes = 128
        static let oversizedPrefixProbeBytes = 8192
        static let headerProbeBytes = 8192
        static let headerProbeCandidateMultiplier = 8
        static let minHeaderProbeCandidates = 128
        static let activityHeartbeatIntervalMs: UInt64 = 60_000

        static let sessionMetaMarker = Data("\"session_meta\"".utf8)
        static let timestampMarker = Data("\"timestamp\"".utf8)
        static let eventMessageMarker = Data("\"event_msg\"".utf8)
        static let taskStartedMarker = Data("\"task_started\"".utf8)
        static let taskCompleteMarker = Data("\"task_complete\"".utf8)
        static let turnAbortedMarker = Data("\"turn_aborted\"".utf8)
    }

    struct HeaderClassification {
        let identity: String?
        let isNonUser: Bool
    }

    enum LifecyclePhase: String {
        case running
        case completed
        case cancelled

        var isTerminal: Bool {
            self == .completed || self == .cancelled
        }
    }

    struct TaskState {
        let turnID: String
        let taskID: String
        let projectAlias: String
        let sessionAlias: String
        var phase: LifecyclePhase
        var observedAtMs: UInt64
        var updatedAtMs: UInt64
        var lastProgressAtMs: UInt64
    }

    struct TrackedFileState {
        let sessionStem: String
        let canonicalSessionID: String
        let projectAlias: String
        let sessionAlias: String
        var fileIdentity: String?
        var offset: UInt64
        var pendingLine: Data
        var discardingOversizedLine: Bool
        var currentLinePrefix: Data
        var hasOversizedLifecycleGap: Bool
        var isNonUserSession: Bool
        var latestActivityAtMs: UInt64
        var observedModificationMs: UInt64
        var headLength: Int
        var headDigest: Data?
        var boundaryLength: Int
        var boundaryDigest: Data?
        var tasks: [String: TaskState]

        init(candidate: FileCandidate) {
            let sessionHash = DomainDigest.hex32("session|\(candidate.sessionStem)")
            let canonicalSessionID = "session:\(sessionHash)"
            let projectHash = DomainDigest.hex32("project|\(canonicalSessionID)")

            self.sessionStem = candidate.sessionStem
            self.canonicalSessionID = canonicalSessionID
            self.projectAlias = "Codex 项目 #\(projectHash.prefix(8))"
            self.sessionAlias = "会话 #\(sessionHash.prefix(8))"
            self.fileIdentity = candidate.identity
            self.offset = 0
            self.pendingLine = Data()
            self.discardingOversizedLine = false
            self.currentLinePrefix = Data()
            self.hasOversizedLifecycleGap = false
            self.isNonUserSession = false
            self.latestActivityAtMs = 0
            self.observedModificationMs = candidate.modificationMs
            self.headLength = 0
            self.headDigest = nil
            self.boundaryLength = 0
            self.boundaryDigest = nil
            self.tasks = [:]
        }

        mutating func resetForRebuild(identity: String?) {
            fileIdentity = identity
            offset = 0
            pendingLine.removeAll(keepingCapacity: false)
            discardingOversizedLine = false
            currentLinePrefix.removeAll(keepingCapacity: false)
            hasOversizedLifecycleGap = false
            isNonUserSession = false
            latestActivityAtMs = 0
            headLength = 0
            headDigest = nil
            boundaryLength = 0
            boundaryDigest = nil
            tasks.removeAll(keepingCapacity: false)
        }
    }

    struct FileCandidate {
        let url: URL
        let pathKey: String
        let sessionStem: String
        let modificationMs: UInt64
        let identity: String?
    }

    struct ScanResult {
        let healthy: Bool
        let files: [FileCandidate]
    }

    struct ProjectedRecord: Equatable {
        let taskID: String
        let canonicalSessionID: String
        let turnID: String
        let hostAlias: String
        let projectAlias: String
        let sessionAlias: String
        let phase: String
        let observedAtMs: UInt64
        let updatedAtMs: UInt64
        let lastProgressAtMs: UInt64
        let stale: Bool
        let projectLabel: String?
        let taskLabel: String?

        var payload: TaskPayload {
            TaskPayload(
                taskID: taskID,
                canonicalSessionID: canonicalSessionID,
                turnID: turnID,
                source: Constants.source,
                hostAlias: hostAlias,
                projectAlias: projectAlias,
                sessionAlias: sessionAlias,
                phase: phase,
                waitReason: "unspecified",
                confidence: Constants.confidence,
                coverage: Constants.coverage,
                observedAtMs: observedAtMs,
                updatedAtMs: updatedAtMs,
                lastProgressAtMs: lastProgressAtMs,
                actionable: false,
                stale: stale,
                projectLabel: projectLabel,
                taskLabel: taskLabel
            )
        }

        func applying(
            projectLabel: String?,
            taskLabel: String?
        ) -> ProjectedRecord {
            ProjectedRecord(
                taskID: taskID,
                canonicalSessionID: canonicalSessionID,
                turnID: turnID,
                hostAlias: hostAlias,
                projectAlias: projectAlias,
                sessionAlias: sessionAlias,
                phase: phase,
                observedAtMs: observedAtMs,
                updatedAtMs: updatedAtMs,
                lastProgressAtMs: lastProgressAtMs,
                stale: stale,
                projectLabel: projectLabel,
                taskLabel: taskLabel
            )
        }
    }

    struct SnapshotPayload: Encodable {
        let streamID: String
        let watermark: UInt64
        let earliestReplayable: UInt64
        let generatedAtMs: UInt64
        let sources: [SourcePayload]
        let records: [TaskPayload]

        enum CodingKeys: String, CodingKey {
            case streamID = "stream_id"
            case watermark
            case earliestReplayable = "earliest_replayable"
            case generatedAtMs = "generated_at_ms"
            case sources
            case records
        }
    }

    struct SourcePayload: Encodable {
        let source: String
        let status: String
        let hostVersion: String
        let coverage: String
        let confidence: String
        let observedAtMs: UInt64

        enum CodingKeys: String, CodingKey {
            case source
            case status
            case hostVersion = "host_version"
            case coverage
            case confidence
            case observedAtMs = "observed_at_ms"
        }
    }

    struct TaskPayload: Encodable {
        let taskID: String
        let canonicalSessionID: String
        let turnID: String
        let source: String
        let hostAlias: String
        let projectAlias: String
        let sessionAlias: String
        let phase: String
        let waitReason: String
        let confidence: String
        let coverage: String
        let observedAtMs: UInt64
        let updatedAtMs: UInt64
        let lastProgressAtMs: UInt64
        let actionable: Bool
        let stale: Bool
        let projectLabel: String?
        let taskLabel: String?

        enum CodingKeys: String, CodingKey {
            case taskID = "task_id"
            case canonicalSessionID = "canonical_session_id"
            case turnID = "turn_id"
            case source
            case hostAlias = "host_alias"
            case projectAlias = "project_alias"
            case sessionAlias = "session_alias"
            case phase
            case waitReason = "wait_reason"
            case confidence
            case coverage
            case observedAtMs = "observed_at_ms"
            case updatedAtMs = "updated_at_ms"
            case lastProgressAtMs = "last_progress_at_ms"
            case actionable
            case stale
            case projectLabel = "project_label"
            case taskLabel = "task_label"
        }
    }
}

private extension AgentMonitorCodexCollector {
    func scanRecentFiles() -> ScanResult {
        let rootURL = configuration.sessionsDirectory.standardizedFileURL
        let rootPath = rootURL.path
        var isDirectory: ObjCBool = false

        guard fileManager.fileExists(atPath: rootPath, isDirectory: &isDirectory),
              isDirectory.boolValue,
              fileManager.isReadableFile(atPath: rootPath)
        else {
            return ScanResult(healthy: false, files: [])
        }

        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .contentModificationDateKey,
            .creationDateKey,
            .fileResourceIdentifierKey
        ]
        var enumerationFailed = false
        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in
                enumerationFailed = true
                return false
            }
        ) else {
            return ScanResult(healthy: false, files: [])
        }

        let rootComponents = rootURL.pathComponents
        var candidates: [FileCandidate] = []

        for case let url as URL in enumerator {
            guard !enumerationFailed else { break }
            guard let sessionStem = sessionStemIfMatchingSessionPath(
                url,
                rootComponents: rootComponents
            ) else {
                continue
            }

            do {
                let values = try url.resourceValues(forKeys: keys)
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    continue
                }

                let modificationMs = values.contentModificationDate
                    .map(Self.millisecondsSinceEpoch) ?? 0
                let creationMs = values.creationDate
                    .map(Self.millisecondsSinceEpoch) ?? 0
                let identity = fileIdentity(
                    resourceIdentifier: values.fileResourceIdentifier,
                    creationMs: creationMs
                )

                candidates.append(
                    FileCandidate(
                        url: url,
                        pathKey: url.path,
                        sessionStem: sessionStem,
                        modificationMs: modificationMs,
                        identity: identity
                    )
                )
            } catch {
                continue
            }
        }

        guard !enumerationFailed else {
            return ScanResult(healthy: false, files: [])
        }

        candidates.sort { lhs, rhs in
            if lhs.modificationMs != rhs.modificationMs {
                return lhs.modificationMs > rhs.modificationMs
            }
            return lhs.pathKey < rhs.pathKey
        }

        let limit = max(0, configuration.maxRecentFiles)
        guard limit > 0 else {
            headerNonUserCache.removeAll(keepingCapacity: false)
            return ScanResult(healthy: true, files: [])
        }

        let probeLimit = max(
            limit * Constants.headerProbeCandidateMultiplier,
            Constants.minHeaderProbeCandidates
        )
        let probedCandidates = Array(candidates.prefix(probeLimit))
        let probedKeys = Set(probedCandidates.map(\.pathKey))
        headerNonUserCache = headerNonUserCache.filter { probedKeys.contains($0.key) }

        var selected: [FileCandidate] = []
        selected.reserveCapacity(limit)
        for candidate in probedCandidates {
            if isCandidateNonUserSession(candidate) {
                continue
            }
            selected.append(candidate)
            if selected.count >= limit {
                break
            }
        }
        return ScanResult(healthy: true, files: selected)
    }

    func isCandidateNonUserSession(_ candidate: FileCandidate) -> Bool {
        if let state = fileStates[candidate.pathKey],
           state.fileIdentity == candidate.identity,
           state.offset > 0
        {
            return state.isNonUserSession
        }
        if let cached = headerNonUserCache[candidate.pathKey],
           cached.identity == candidate.identity
        {
            return cached.isNonUser
        }

        guard let handle = try? FileHandle(forReadingFrom: candidate.url) else {
            return false
        }
        defer {
            try? handle.close()
        }
        guard let prefix = try? handle.read(upToCount: Constants.headerProbeBytes),
              !prefix.isEmpty
        else {
            return false
        }
        let firstLine: Data
        if let newline = prefix.firstIndex(of: 0x0A) {
            firstLine = Data(prefix[prefix.startIndex..<newline])
        } else {
            firstLine = prefix
        }
        let isNonUser = Self.isNonUserSessionMetaData(firstLine)
        headerNonUserCache[candidate.pathKey] = HeaderClassification(
            identity: candidate.identity,
            isNonUser: isNonUser
        )
        return isNonUser
    }

    func sessionStemIfMatchingSessionPath(
        _ url: URL,
        rootComponents: [String]
    ) -> String? {
        let components = url.standardizedFileURL.pathComponents
        guard components.count == rootComponents.count + 4,
              Array(components.prefix(rootComponents.count)) == rootComponents
        else {
            return nil
        }

        let relative = Array(components.suffix(4))
        let year = relative[0]
        let month = relative[1]
        let day = relative[2]
        let filename = relative[3]

        guard Self.isASCIIDigits(year, count: 4),
              Self.isASCIIDigits(month, count: 2),
              Self.isASCIIDigits(day, count: 2),
              let monthNumber = Int(month),
              (1...12).contains(monthNumber),
              let dayNumber = Int(day),
              (1...31).contains(dayNumber),
              filename.hasPrefix("rollout-"),
              filename.hasSuffix(".jsonl")
        else {
            return nil
        }

        return String(filename.dropLast(".jsonl".count))
    }

    func fileIdentity(
        resourceIdentifier: (any NSCopying & NSObjectProtocol)?,
        creationMs: UInt64
    ) -> String? {
        var parts: [String] = []
        if let resourceIdentifier {
            parts.append(String(describing: resourceIdentifier))
        }
        if creationMs > 0 {
            parts.append(String(creationMs))
        }
        return parts.isEmpty ? nil : parts.joined(separator: "|")
    }

    func update(
        state: inout TrackedFileState,
        candidate: FileCandidate,
        nowMs: UInt64
    ) throws {
        let handle = try FileHandle(forReadingFrom: candidate.url)
        defer {
            try? handle.close()
        }

        let endOffset = try handle.seekToEnd()
        let fileMayHaveChanged = endOffset != state.offset
            || state.observedModificationMs != candidate.modificationMs
        guard fileMayHaveChanged else {
            return
        }

        var needsRebuild = state.fileIdentity != candidate.identity
            || endOffset < state.offset

        if !needsRebuild, state.offset > 0 {
            needsRebuild = try fingerprintsDoNotMatch(state: state, handle: handle)
        }

        if needsRebuild {
            state.resetForRebuild(identity: candidate.identity)
        } else if state.fileIdentity == nil {
            state.fileIdentity = candidate.identity
        }

        if endOffset == state.offset {
            state.observedModificationMs = candidate.modificationMs
            return
        }

        try handle.seek(toOffset: state.offset)
        let maxLineBytes = max(1, configuration.maxLineBytes)

        while true {
            guard let chunk = try handle.read(upToCount: Constants.readChunkSize),
                  !chunk.isEmpty
            else {
                break
            }

            state.offset += UInt64(chunk.count)
            consume(
                chunk: chunk,
                state: &state,
                maxLineBytes: maxLineBytes,
                fileModificationMs: candidate.modificationMs,
                nowMs: nowMs
            )
        }

        state.observedModificationMs = candidate.modificationMs
        try refreshFingerprints(state: &state, handle: handle)
    }

    func fingerprintsDoNotMatch(
        state: TrackedFileState,
        handle: FileHandle
    ) throws -> Bool {
        if state.headLength > 0, let expected = state.headDigest {
            try handle.seek(toOffset: 0)
            let head = try readExactly(
                from: handle,
                count: state.headLength
            )
            guard head.count == state.headLength,
                  Data(SHA256.hash(data: head)) == expected
            else {
                return true
            }
        }

        if state.boundaryLength > 0, let expected = state.boundaryDigest {
            let boundaryStart = state.offset - UInt64(state.boundaryLength)
            try handle.seek(toOffset: boundaryStart)
            let boundary = try readExactly(
                from: handle,
                count: state.boundaryLength
            )
            guard boundary.count == state.boundaryLength,
                  Data(SHA256.hash(data: boundary)) == expected
            else {
                return true
            }
        }

        return false
    }

    func refreshFingerprints(
        state: inout TrackedFileState,
        handle: FileHandle
    ) throws {
        guard state.offset > 0 else {
            state.headLength = 0
            state.headDigest = nil
            state.boundaryLength = 0
            state.boundaryDigest = nil
            return
        }

        let windowLength = Int(
            min(UInt64(Constants.fingerprintWindow), state.offset)
        )

        try handle.seek(toOffset: 0)
        let head = try readExactly(from: handle, count: windowLength)
        guard head.count == windowLength else {
            throw CocoaError(.fileReadCorruptFile)
        }
        state.headLength = head.count
        state.headDigest = Data(SHA256.hash(data: head))

        try handle.seek(toOffset: state.offset - UInt64(windowLength))
        let boundary = try readExactly(from: handle, count: windowLength)
        guard boundary.count == windowLength else {
            throw CocoaError(.fileReadCorruptFile)
        }
        state.boundaryLength = boundary.count
        state.boundaryDigest = Data(SHA256.hash(data: boundary))
    }

    func readExactly(from handle: FileHandle, count: Int) throws -> Data {
        var result = Data()
        while result.count < count {
            guard let part = try handle.read(upToCount: count - result.count),
                  !part.isEmpty
            else {
                break
            }
            result.append(part)
        }
        return result
    }

    func consume(
        chunk: Data,
        state: inout TrackedFileState,
        maxLineBytes: Int,
        fileModificationMs: UInt64,
        nowMs: UInt64
    ) {
        var cursor = chunk.startIndex

        while cursor < chunk.endIndex,
              let newline = chunk[cursor...].firstIndex(of: 0x0A)
        {
            let segment = chunk[cursor..<newline]
            consumeLineSegment(
                segment,
                terminated: true,
                state: &state,
                maxLineBytes: maxLineBytes,
                fileModificationMs: fileModificationMs,
                nowMs: nowMs
            )
            cursor = chunk.index(after: newline)
        }

        if cursor < chunk.endIndex {
            consumeLineSegment(
                chunk[cursor..<chunk.endIndex],
                terminated: false,
                state: &state,
                maxLineBytes: maxLineBytes,
                fileModificationMs: fileModificationMs,
                nowMs: nowMs
            )
        }
    }

    func consumeLineSegment(
        _ segment: Data.SubSequence,
        terminated: Bool,
        state: inout TrackedFileState,
        maxLineBytes: Int,
        fileModificationMs: UInt64,
        nowMs: UInt64
    ) {
        appendToCurrentLinePrefix(
            segment,
            state: &state
        )

        if state.discardingOversizedLine {
            detectNonUserSessionFromPrefixIfNeeded(state: &state)
            markOversizedLifecycleGapIfNeeded(state: &state)
        }

        if !state.discardingOversizedLine {
            if state.pendingLine.count + segment.count > maxLineBytes {
                state.discardingOversizedLine = true
                state.pendingLine.removeAll(keepingCapacity: false)
                detectNonUserSessionFromPrefixIfNeeded(state: &state)
                markOversizedLifecycleGapIfNeeded(state: &state)
            } else {
                state.pendingLine.append(contentsOf: segment)
            }
        }

        guard terminated else {
            return
        }

        defer {
            state.discardingOversizedLine = false
            state.pendingLine.removeAll(keepingCapacity: true)
            state.currentLinePrefix.removeAll(keepingCapacity: true)
        }

        guard !state.discardingOversizedLine else {
            detectNonUserSessionFromPrefixIfNeeded(state: &state)
            markOversizedLifecycleGapIfNeeded(state: &state)
            if !state.isNonUserSession, !state.hasOversizedLifecycleGap {
                recordActivityTimestamp(
                    from: state.currentLinePrefix,
                    state: &state,
                    nowMs: nowMs
                )
            }
            return
        }

        if state.pendingLine.last == 0x0D {
            state.pendingLine.removeLast()
        }

        let line = state.pendingLine
        if line.range(of: Constants.sessionMetaMarker) != nil {
            if Self.isNonUserSessionMetaData(line) {
                markStateAsNonUserSession(&state)
            }
            return
        }
        guard !state.isNonUserSession else {
            return
        }
        recordActivityTimestamp(
            from: line,
            state: &state,
            nowMs: nowMs
        )
        guard mightContainLifecycleEvent(line) else {
            return
        }
        processLifecycleLine(
            line,
            state: &state,
            fileModificationMs: fileModificationMs,
            nowMs: nowMs
        )
    }

    func recordActivityTimestamp(
        from data: Data,
        state: inout TrackedFileState,
        nowMs: UInt64
    ) {
        let probe = data.prefix(Constants.oversizedPrefixProbeBytes)
        guard probe.range(of: Constants.timestampMarker) != nil else {
            return
        }
        let bytes = Array(probe)
        let rootStart = Self.skipJSONWhitespace(in: bytes, from: 0)
        guard rootStart < bytes.count, bytes[rootStart] == 0x7B,
              let rawTimestamp = Self.firstLevelStringField(
                  in: bytes,
                  objectStart: rootStart,
                  key: "timestamp"
              ),
              let parsedMs = parseTimestampMs(rawTimestamp)
        else {
            return
        }
        let evidenceAtMs = min(parsedMs, nowMs)
        if evidenceAtMs > state.latestActivityAtMs {
            state.latestActivityAtMs = evidenceAtMs
        }
    }

    func parseTimestampMs(_ rawTimestamp: String) -> UInt64? {
        guard let date = iso8601FractionalFormatter.date(from: rawTimestamp)
            ?? iso8601Formatter.date(from: rawTimestamp)
        else {
            return nil
        }
        let parsed = Self.millisecondsSinceEpoch(date)
        return parsed > 0 ? parsed : nil
    }

    func markStateAsNonUserSession(_ state: inout TrackedFileState) {
        state.isNonUserSession = true
        state.hasOversizedLifecycleGap = false
        state.tasks.removeAll(keepingCapacity: false)
    }

    func detectNonUserSessionFromPrefixIfNeeded(
        state: inout TrackedFileState
    ) {
        guard !state.isNonUserSession else {
            return
        }
        if Self.isNonUserSessionMetaData(state.currentLinePrefix) {
            markStateAsNonUserSession(&state)
        }
    }

    func appendToCurrentLinePrefix(
        _ segment: Data.SubSequence,
        state: inout TrackedFileState
    ) {
        let remaining = Constants.oversizedPrefixProbeBytes - state.currentLinePrefix.count
        guard remaining > 0 else {
            return
        }
        state.currentLinePrefix.append(
            contentsOf: segment.prefix(remaining)
        )
    }

    func markOversizedLifecycleGapIfNeeded(
        state: inout TrackedFileState
    ) {
        guard !state.isNonUserSession, !state.hasOversizedLifecycleGap else {
            return
        }
        guard Self.containsJSONStringField(
            in: state.currentLinePrefix,
            key: "type",
            value: "event_msg"
        ) else {
            return
        }
        guard let payloadType = Self.rootPayloadType(
            in: state.currentLinePrefix
        ),
            payloadType == "task_started"
                || payloadType == "task_complete"
                || payloadType == "turn_aborted" else {
            return
        }
        state.hasOversizedLifecycleGap = true
    }

    func mightContainLifecycleEvent(_ line: Data) -> Bool {
        guard line.range(of: Constants.eventMessageMarker) != nil else {
            return false
        }
        return line.range(of: Constants.taskStartedMarker) != nil
            || line.range(of: Constants.taskCompleteMarker) != nil
            || line.range(of: Constants.turnAbortedMarker) != nil
    }

    func processLifecycleLine(
        _ line: Data,
        state: inout TrackedFileState,
        fileModificationMs: UInt64,
        nowMs: UInt64
    ) {
        guard let object = try? JSONSerialization.jsonObject(with: line, options: []),
              let root = object as? [String: Any],
              root["type"] as? String == "event_msg",
              let payload = root["payload"] as? [String: Any],
              let payloadType = payload["type"] as? String,
              let rawTurnID = payload["turn_id"] as? String,
              !rawTurnID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return
        }

        let phase: LifecyclePhase
        switch payloadType {
        case "task_started":
            phase = .running
        case "task_complete":
            phase = .completed
        case "turn_aborted":
            phase = .cancelled
        default:
            return
        }

        let eventTimestampMs = eventTimestamp(
            root: root,
            fileModificationMs: fileModificationMs,
            nowMs: nowMs
        )
        let evidenceAtMs = min(max(1, eventTimestampMs), nowMs)
        let turnID = "turn:\(DomainDigest.hex32("turn|\(rawTurnID)"))"
        let taskID = "task:\(DomainDigest.hex32("task|\(state.canonicalSessionID)|\(turnID)"))"

        if var existing = state.tasks[rawTurnID] {
            if evidenceAtMs < existing.updatedAtMs {
                return
            }
            if evidenceAtMs == existing.updatedAtMs {
                guard !existing.phase.isTerminal,
                      phase.isTerminal
                else {
                    return
                }
            }
            existing.phase = phase
            existing.observedAtMs = evidenceAtMs
            existing.updatedAtMs = evidenceAtMs
            existing.lastProgressAtMs = max(existing.lastProgressAtMs, evidenceAtMs)
            state.tasks[rawTurnID] = existing
        } else {
            state.tasks[rawTurnID] = TaskState(
                turnID: turnID,
                taskID: taskID,
                projectAlias: state.projectAlias,
                sessionAlias: state.sessionAlias,
                phase: phase,
                observedAtMs: evidenceAtMs,
                updatedAtMs: evidenceAtMs,
                lastProgressAtMs: evidenceAtMs
            )
        }
    }

    func eventTimestamp(
        root: [String: Any],
        fileModificationMs: UInt64,
        nowMs: UInt64
    ) -> UInt64 {
        if let rawTimestamp = root["timestamp"] as? String {
            if let date = iso8601FractionalFormatter.date(from: rawTimestamp)
                ?? iso8601Formatter.date(from: rawTimestamp)
            {
                let parsed = Self.millisecondsSinceEpoch(date)
                if parsed > 0 {
                    return parsed
                }
            }
        }

        if fileModificationMs > 0 {
            return min(fileModificationMs, nowMs)
        }
        return nowMs
    }

    func makeProjectedRecords(nowMs: UInt64) -> [ProjectedRecord] {
        let staleThresholdMs = max(0, configuration.runningStaleInterval) * 1000
        let retentionThresholdMs = max(0, configuration.terminalRetention) * 1000
        var recordsByTaskID: [String: ProjectedRecord] = [:]

        for fileState in fileStates.values {
            guard !fileState.isNonUserSession else {
                continue
            }
            let latestRunningTurnID = fileState.tasks.values
                .filter { !$0.phase.isTerminal }
                .max { lhs, rhs in
                    if lhs.updatedAtMs != rhs.updatedAtMs {
                        return lhs.updatedAtMs < rhs.updatedAtMs
                    }
                    return lhs.turnID < rhs.turnID
                }?
                .turnID

            for task in fileState.tasks.values {
                let baseUpdatedAtMs = max(1, task.updatedAtMs)
                let baseObservedAtMs = min(max(1, task.observedAtMs), baseUpdatedAtMs)
                let baseLastProgressAtMs = min(max(1, task.lastProgressAtMs), baseUpdatedAtMs)

                let isLatestRunningTurn = !task.phase.isTerminal
                    && task.turnID == latestRunningTurnID
                let activeHeartbeatMs = isLatestRunningTurn
                    ? max(baseLastProgressAtMs, fileState.latestActivityAtMs)
                    : baseUpdatedAtMs
                let updatedAtMs: UInt64
                let observedAtMs: UInt64
                let lastProgressAtMs: UInt64

                if isLatestRunningTurn, activeHeartbeatMs > baseUpdatedAtMs {
                    let deltaMs = activeHeartbeatMs - baseUpdatedAtMs
                    if deltaMs >= Constants.activityHeartbeatIntervalMs {
                        let quantizedMs = baseUpdatedAtMs
                            + (deltaMs / Constants.activityHeartbeatIntervalMs)
                            * Constants.activityHeartbeatIntervalMs
                        updatedAtMs = quantizedMs
                        observedAtMs = quantizedMs
                        lastProgressAtMs = quantizedMs
                    } else {
                        updatedAtMs = baseUpdatedAtMs
                        observedAtMs = baseObservedAtMs
                        lastProgressAtMs = baseLastProgressAtMs
                    }
                } else {
                    updatedAtMs = baseUpdatedAtMs
                    observedAtMs = baseObservedAtMs
                    lastProgressAtMs = baseLastProgressAtMs
                }

                let staleReferenceMs = task.phase.isTerminal
                    ? updatedAtMs
                    : activeHeartbeatMs
                let elapsedMs = nowMs > staleReferenceMs ? Double(nowMs - staleReferenceMs) : 0

                let projectedPhase: String
                let stale: Bool

                if task.phase.isTerminal {
                    if elapsedMs > retentionThresholdMs {
                        continue
                    }
                    projectedPhase = task.phase.rawValue
                    stale = false
                } else if elapsedMs > staleThresholdMs {
                    projectedPhase = "stopped_unconfirmed"
                    stale = true
                } else {
                    projectedPhase = LifecyclePhase.running.rawValue
                    stale = false
                }

                let record = ProjectedRecord(
                    taskID: task.taskID,
                    canonicalSessionID: fileState.canonicalSessionID,
                    turnID: task.turnID,
                    hostAlias: safeHostAlias,
                    projectAlias: task.projectAlias,
                    sessionAlias: task.sessionAlias,
                    phase: projectedPhase,
                    observedAtMs: observedAtMs,
                    updatedAtMs: updatedAtMs,
                    lastProgressAtMs: lastProgressAtMs,
                    stale: stale,
                    projectLabel: nil,
                    taskLabel: nil
                )

                if let existing = recordsByTaskID[record.taskID] {
                    if record.updatedAtMs > existing.updatedAtMs
                        || (record.updatedAtMs == existing.updatedAtMs
                            && record.phase > existing.phase)
                    {
                        recordsByTaskID[record.taskID] = record
                    }
                } else {
                    recordsByTaskID[record.taskID] = record
                }
            }
        }

        let sorted = recordsByTaskID.values.sorted { lhs, rhs in
            let lhsRank = priorityRank(lhs)
            let rhsRank = priorityRank(rhs)
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            if lhs.updatedAtMs != rhs.updatedAtMs {
                return lhs.updatedAtMs > rhs.updatedAtMs
            }
            return lhs.taskID < rhs.taskID
        }
        return Array(sorted.prefix(Constants.maxVisibleRecords))
    }

    func applyingMetadataAndNonUserFilter(
        to records: [ProjectedRecord],
        includeMetadata: Bool,
        nowMs: UInt64
    ) -> [ProjectedRecord] {
        guard let store = configuration.metadataStore, !records.isEmpty else {
            return records
        }

        let needed = Set(records.map(\.canonicalSessionID))
        let refreshIntervalMs = UInt64(max(0, configuration.metadataRefreshInterval) * 1_000)
        let isRefreshDue: Bool
        if let lastMetadataRefreshMs {
            isRefreshDue = refreshIntervalMs == 0
                || (nowMs >= lastMetadataRefreshMs
                    && nowMs - lastMetadataRefreshMs >= refreshIntervalMs)
        } else {
            isRefreshDue = true
        }
        let hasUnknownSession = needed.contains { !metadataKnownSessionIDs.contains($0) }

        if isRefreshDue || hasUnknownSession {
            let neededList = Array(needed)
            let fetched = store.metadata(forSessionIdentifiers: neededList)
            metadataNonUserSessionIDs = store.nonUserSessionIdentifiers(
                in: neededList
            )
            metadataKnownSessionIDs.formIntersection(needed)
            metadataKnownSessionIDs.formUnion(needed)
            metadataCache = metadataCache.filter { needed.contains($0.key) }
            for identifier in needed {
                metadataCache[identifier] = fetched[identifier]
            }
            lastMetadataRefreshMs = nowMs
        }

        let filteredRecords = records.filter {
            !metadataNonUserSessionIDs.contains($0.canonicalSessionID)
        }
        guard includeMetadata else {
            return filteredRecords
        }

        return filteredRecords.map { record in
            guard let metadata = metadataCache[record.canonicalSessionID] else {
                return record
            }
            let projectLabel: String?
            if case .valid(let value) = AgentMonitorCodexMetadataStore.validateDisplayLabel(
                metadata.projectName
            ) {
                projectLabel = value
            } else {
                projectLabel = nil
            }
            let taskLabel: String?
            if case .valid(let value) = AgentMonitorCodexMetadataStore.validateDisplayLabel(
                metadata.taskName
            ) {
                taskLabel = value
            } else {
                taskLabel = nil
            }
            guard projectLabel != nil || taskLabel != nil else {
                return record
            }
            return record.applying(
                projectLabel: projectLabel,
                taskLabel: taskLabel
            )
        }
    }

    func priorityRank(_ record: ProjectedRecord) -> Int {
        switch record.phase {
        case "running":
            return 0
        case "stopped_unconfirmed":
            return 1
        default:
            return 2
        }
    }

    static func sanitizedHostAlias(_ input: String) -> String {
        let permittedPunctuation = Set(" _-.:·()[]#@".unicodeScalars)
        var output = ""
        var byteCount = 0

        for scalar in input.unicodeScalars {
            let token: String
            if CharacterSet.alphanumerics.contains(scalar)
                || permittedPunctuation.contains(scalar)
            {
                token = String(scalar)
            } else {
                token = "-"
            }

            let tokenBytes = token.utf8.count
            if byteCount + tokenBytes > Constants.maxLabelBytes {
                break
            }
            output.append(token)
            byteCount += tokenBytes
        }

        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "OpenUU Host" : trimmed
    }

    static func isASCIIDigits(_ value: String, count: Int) -> Bool {
        let bytes = Array(value.utf8)
        return bytes.count == count && bytes.allSatisfy { $0 >= 48 && $0 <= 57 }
    }

    static func isNonUserThreadSource(_ raw: String?) -> Bool {
        guard let normalized = raw?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_"),
              !normalized.isEmpty
        else {
            return false
        }
        return normalized == "guardian_review"
            || normalized == "subagent"
            || normalized == "subagent_child"
            || normalized == "review"
            || normalized == "compact"
            || normalized == "memory_consolidation"
            || normalized.contains("guardian")
            || normalized.contains("subagent")
    }

    static func isNonUserSourceString(_ raw: String?) -> Bool {
        guard let normalized = raw?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
              !normalized.isEmpty
        else {
            return false
        }
        return normalized.contains("subagent") || normalized.contains("guardian")
    }

    static func isNonUserSessionMetaData(_ data: Data) -> Bool {
        guard data.range(of: Constants.sessionMetaMarker) != nil else {
            return false
        }
        if let object = try? JSONSerialization.jsonObject(with: data, options: []),
           let root = object as? [String: Any],
           root["type"] as? String == "session_meta",
           let payload = root["payload"] as? [String: Any]
        {
            if let parentID = payload["parent_thread_id"] as? String,
               !parentID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                return true
            }
            if isNonUserThreadSource(payload["thread_source"] as? String) {
                return true
            }
            if let sourceDict = payload["source"] as? [String: Any],
               sourceDict["subagent"] != nil
            {
                return true
            }
            if isNonUserSourceString(payload["source"] as? String) {
                return true
            }
            return false
        }

        guard containsJSONStringField(in: data, key: "type", value: "session_meta") else {
            return false
        }
        return payloadPrefixIndicatesNonUserSession(in: data)
    }

    static func payloadPrefixIndicatesNonUserSession(in data: Data) -> Bool {
        let bytes = Array(data)
        guard let payloadStart = rootObjectFieldStart(in: bytes, key: "payload") else {
            return false
        }
        if let parentID = firstLevelStringField(
            in: bytes,
            objectStart: payloadStart,
            key: "parent_thread_id"
        ), !parentID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        if let threadSource = firstLevelStringField(
            in: bytes,
            objectStart: payloadStart,
            key: "thread_source"
        ), isNonUserThreadSource(threadSource) {
            return true
        }
        if let sourceStart = firstLevelFieldValueStart(
            in: bytes,
            objectStart: payloadStart,
            key: "source"
        ) {
            if bytes[sourceStart] == 0x22,
               let token = jsonStringToken(in: bytes, at: sourceStart),
               let value = String(bytes: bytes[token.contentRange], encoding: .utf8),
               isNonUserSourceString(value)
            {
                return true
            }
            if bytes[sourceStart] == 0x7B,
               firstLevelFieldValueStart(
                   in: bytes,
                   objectStart: sourceStart,
                   key: "subagent"
               ) != nil
            {
                return true
            }
        }
        return false
    }

    static func rootObjectFieldStart(in bytes: [UInt8], key: String) -> Int? {
        let start = skipJSONWhitespace(in: bytes, from: 0)
        guard start < bytes.count, bytes[start] == 0x7B,
              let valueStart = firstLevelFieldValueStart(
                  in: bytes,
                  objectStart: start,
                  key: key
              ),
              valueStart < bytes.count,
              bytes[valueStart] == 0x7B
        else {
            return nil
        }
        return valueStart
    }

    static func firstLevelFieldValueStart(
        in bytes: [UInt8],
        objectStart: Int,
        key: String
    ) -> Int? {
        let keyBytes = Array(key.utf8)
        var index = objectStart + 1

        while index < bytes.count {
            index = skipJSONWhitespace(in: bytes, from: index)
            guard index < bytes.count else {
                return nil
            }
            if bytes[index] == 0x2C {
                index += 1
                continue
            }
            if bytes[index] == 0x7D {
                return nil
            }
            guard bytes[index] == 0x22,
                  let keyToken = jsonStringToken(in: bytes, at: index)
            else {
                return nil
            }
            var cursor = skipJSONWhitespace(in: bytes, from: keyToken.nextIndex)
            guard cursor < bytes.count, bytes[cursor] == 0x3A else {
                return nil
            }
            cursor = skipJSONWhitespace(in: bytes, from: cursor + 1)
            guard cursor < bytes.count else {
                return nil
            }
            if bytes[keyToken.contentRange].elementsEqual(keyBytes) {
                return cursor
            }
            guard let next = skipJSONValue(in: bytes, from: cursor) else {
                return nil
            }
            index = next
        }
        return nil
    }

    static func containsJSONStringField(
        in data: Data,
        key: String,
        value: String
    ) -> Bool {
        let bytes = Array(data)
        let keyBytes = Array(key.utf8)
        let valueBytes = Array(value.utf8)
        var index = 0

        while index < bytes.count {
            guard bytes[index] == 0x22,
                  let keyToken = jsonStringToken(in: bytes, at: index)
            else {
                index += 1
                continue
            }

            if !bytes[keyToken.contentRange].elementsEqual(keyBytes) {
                index = keyToken.nextIndex
                continue
            }

            var cursor = skipJSONWhitespace(in: bytes, from: keyToken.nextIndex)
            guard cursor < bytes.count, bytes[cursor] == 0x3A else {
                index = keyToken.nextIndex
                continue
            }
            cursor = skipJSONWhitespace(in: bytes, from: cursor + 1)
            guard cursor < bytes.count,
                  let valueToken = jsonStringToken(in: bytes, at: cursor)
            else {
                index = keyToken.nextIndex
                continue
            }

            if bytes[valueToken.contentRange].elementsEqual(valueBytes) {
                return true
            }
            index = valueToken.nextIndex
        }

        return false
    }

    static func rootPayloadType(in data: Data) -> String? {
        let bytes = Array(data)
        var index = skipJSONWhitespace(in: bytes, from: 0)
        guard index < bytes.count, bytes[index] == 0x7B else {
            return nil
        }
        index += 1

        while index < bytes.count {
            index = skipJSONWhitespace(in: bytes, from: index)
            guard index < bytes.count else {
                return nil
            }
            if bytes[index] == 0x2C {
                index += 1
                continue
            }
            if bytes[index] == 0x7D {
                return nil
            }
            guard bytes[index] == 0x22,
                  let keyToken = jsonStringToken(in: bytes, at: index) else {
                return nil
            }
            var cursor = skipJSONWhitespace(in: bytes, from: keyToken.nextIndex)
            guard cursor < bytes.count, bytes[cursor] == 0x3A else {
                return nil
            }
            cursor = skipJSONWhitespace(in: bytes, from: cursor + 1)
            guard cursor < bytes.count else {
                return nil
            }
            if bytes[keyToken.contentRange].elementsEqual("payload".utf8) {
                guard bytes[cursor] == 0x7B else {
                    return nil
                }
                return firstLevelStringField(
                    in: bytes,
                    objectStart: cursor,
                    key: "type"
                )
            }
            guard let next = skipJSONValue(in: bytes, from: cursor) else {
                return nil
            }
            index = next
        }
        return nil
    }

    static func firstLevelStringField(
        in bytes: [UInt8],
        objectStart: Int,
        key: String
    ) -> String? {
        let keyBytes = Array(key.utf8)
        var index = objectStart + 1

        while index < bytes.count {
            index = skipJSONWhitespace(in: bytes, from: index)
            guard index < bytes.count else {
                return nil
            }
            if bytes[index] == 0x2C {
                index += 1
                continue
            }
            if bytes[index] == 0x7D {
                return nil
            }
            guard bytes[index] == 0x22,
                  let keyToken = jsonStringToken(in: bytes, at: index) else {
                return nil
            }
            var cursor = skipJSONWhitespace(in: bytes, from: keyToken.nextIndex)
            guard cursor < bytes.count, bytes[cursor] == 0x3A else {
                return nil
            }
            cursor = skipJSONWhitespace(in: bytes, from: cursor + 1)
            guard cursor < bytes.count else {
                return nil
            }
            if bytes[keyToken.contentRange].elementsEqual(keyBytes) {
                guard bytes[cursor] == 0x22,
                      let valueToken = jsonStringToken(in: bytes, at: cursor) else {
                    return nil
                }
                return String(
                    bytes: bytes[valueToken.contentRange],
                    encoding: .utf8
                )
            }
            guard let next = skipJSONValue(in: bytes, from: cursor) else {
                return nil
            }
            index = next
        }
        return nil
    }

    static func skipJSONValue(in bytes: [UInt8], from start: Int) -> Int? {
        guard start < bytes.count else {
            return nil
        }
        let first = bytes[start]
        if first == 0x22 {
            return jsonStringToken(in: bytes, at: start)?.nextIndex
        }
        if first == 0x7B || first == 0x5B {
            var depth = 0
            var cursor = start
            while cursor < bytes.count {
                let byte = bytes[cursor]
                if byte == 0x22 {
                    guard let token = jsonStringToken(in: bytes, at: cursor) else {
                        return nil
                    }
                    cursor = token.nextIndex
                    continue
                }
                if byte == 0x7B || byte == 0x5B {
                    depth += 1
                } else if byte == 0x7D || byte == 0x5D {
                    depth -= 1
                    if depth == 0 {
                        return cursor + 1
                    }
                }
                cursor += 1
            }
            return nil
        }
        var cursor = start
        while cursor < bytes.count {
            let byte = bytes[cursor]
            if byte == 0x2C || byte == 0x7D || byte == 0x5D
                || byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 {
                return cursor
            }
            cursor += 1
        }
        return nil
    }

    static func jsonStringToken(
        in bytes: [UInt8],
        at startIndex: Int
    ) -> (contentRange: Range<Int>, nextIndex: Int)? {
        guard startIndex < bytes.count, bytes[startIndex] == 0x22 else {
            return nil
        }

        var cursor = startIndex + 1
        while cursor < bytes.count {
            let byte = bytes[cursor]
            if byte == 0x5C {
                cursor += 2
                continue
            }
            if byte == 0x22 {
                return (
                    contentRange: (startIndex + 1)..<cursor,
                    nextIndex: cursor + 1
                )
            }
            cursor += 1
        }

        return nil
    }

    static func skipJSONWhitespace(
        in bytes: [UInt8],
        from startIndex: Int
    ) -> Int {
        var cursor = startIndex
        while cursor < bytes.count {
            switch bytes[cursor] {
            case 0x20, 0x09, 0x0A, 0x0D:
                cursor += 1
            default:
                return cursor
            }
        }
        return cursor
    }

    static func millisecondsSinceEpoch(_ date: Date) -> UInt64 {
        let seconds = date.timeIntervalSince1970
        guard seconds.isFinite, seconds > 0 else {
            return 1
        }
        let milliseconds = seconds * 1000
        guard milliseconds < Double(UInt64.max) else {
            return UInt64.max
        }
        return max(1, UInt64(milliseconds.rounded(.down)))
    }
}

private enum DomainDigest {
    static func hex32(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
