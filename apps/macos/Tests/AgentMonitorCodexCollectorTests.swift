import CryptoKit
import Darwin
import Foundation
import SQLite3

private let expectedCoverage = "Codex JSONL lifecycle (read-only)"
private let expectedSnapshotKeys: Set<String> = [
    "stream_id",
    "watermark",
    "earliest_replayable",
    "generated_at_ms",
    "sources",
    "records"
]
private let expectedSourceKeys: Set<String> = [
    "source",
    "status",
    "host_version",
    "coverage",
    "confidence",
    "observed_at_ms"
]
private let expectedRecordKeys: Set<String> = [
    "task_id",
    "canonical_session_id",
    "turn_id",
    "source",
    "host_alias",
    "project_alias",
    "session_alias",
    "phase",
    "wait_reason",
    "confidence",
    "coverage",
    "observed_at_ms",
    "updated_at_ms",
    "last_progress_at_ms",
    "actionable",
    "stale"
]

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

private final class MutableClock {
    var current: Date

    init(seconds: TimeInterval) {
        self.current = Date(timeIntervalSince1970: seconds)
    }

    func advance(seconds: TimeInterval) {
        current = current.addingTimeInterval(seconds)
    }
}

private struct SessionFixture {
    let baseURL: URL
    let sessionsDirectory: URL
    let fileURL: URL
    let filename: String
    let rawUUID: String
    let rawSessionStem: String
}

private func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() {
        throw TestFailure(description: message)
    }
}

private func XCTUnwrap<T>(_ value: T?, _ message: String) throws -> T {
    guard let value else {
        throw TestFailure(description: "unexpected nil: \(message)")
    }
    return value
}

private func checkEqual<T: Equatable>(
    _ actual: T,
    _ expected: T,
    _ field: String
) throws {
    if actual != expected {
        throw TestFailure(description: "\(field): expected \(expected), got \(actual)")
    }
}

private func milliseconds(_ date: Date) -> UInt64 {
    max(1, UInt64((date.timeIntervalSince1970 * 1000).rounded(.down)))
}

private func iso8601String(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
}

private func makeFixture(label: String) throws -> SessionFixture {
    let fileManager = FileManager.default
    let baseURL = URL(
        fileURLWithPath: "/private/tmp/openuu-codex-collector-\(label)-\(UUID().uuidString)",
        isDirectory: true
    )
    let sessionsDirectory = baseURL.appendingPathComponent("sessions", isDirectory: true)
    let dateDirectory = sessionsDirectory.appendingPathComponent(
        "2026/12/24",
        isDirectory: true
    )
    try fileManager.createDirectory(
        at: dateDirectory,
        withIntermediateDirectories: true
    )

    let rawUUID = UUID().uuidString.lowercased()
    let filename = "rollout-2026-12-24T03-04-05-\(rawUUID).jsonl"
    let fileURL = dateDirectory.appendingPathComponent(filename)
    try Data().write(to: fileURL)

    return SessionFixture(
        baseURL: baseURL,
        sessionsDirectory: sessionsDirectory,
        fileURL: fileURL,
        filename: filename,
        rawUUID: rawUUID,
        rawSessionStem: String(filename.dropLast(".jsonl".count))
    )
}

private func removeFixture(_ fixture: SessionFixture) {
    try? FileManager.default.removeItem(at: fixture.baseURL)
}

private func writeFile(_ data: Data, to url: URL) throws {
    try data.write(to: url, options: [])
}

private func appendData(_ data: Data, to url: URL) throws {
    let handle = try FileHandle(forWritingTo: url)
    defer {
        try? handle.close()
    }
    try handle.seekToEnd()
    try handle.write(contentsOf: data)
}

private func appendLine(_ line: String, to url: URL, newline: Bool = true) throws {
    var data = Data(line.utf8)
    if newline {
        data.append(0x0A)
    }
    try appendData(data, to: url)
}

private func truncateAndWrite(_ data: Data, to url: URL) throws {
    let handle = try FileHandle(forWritingTo: url)
    defer {
        try? handle.close()
    }
    try handle.truncate(atOffset: 0)
    try handle.seek(toOffset: 0)
    try handle.write(contentsOf: data)
}

private func jsonLine(_ object: [String: Any]) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    guard let string = String(data: data, encoding: .utf8) else {
        throw TestFailure(description: "could not encode test JSON")
    }
    return string
}

private func lifecycleLine(
    kind: String,
    turnID: String,
    at date: Date? = nil,
    extras: [String: Any] = [:]
) throws -> String {
    var payload = extras
    payload["type"] = kind
    payload["turn_id"] = turnID

    var root: [String: Any] = [
        "type": "event_msg",
        "payload": payload
    ]
    if let date {
        root["timestamp"] = iso8601String(date)
    }
    return try jsonLine(root)
}

private func snapshotObject(_ json: String?) throws -> [String: Any] {
    guard let json else {
        throw TestFailure(description: "expected a snapshot, got nil")
    }
    guard let data = json.data(using: .utf8),
          let object = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any]
    else {
        throw TestFailure(description: "snapshot is not a JSON object")
    }
    return object
}

private func uint64Value(_ value: Any?, _ field: String) throws -> UInt64 {
    guard let number = value as? NSNumber else {
        throw TestFailure(description: "\(field) is not a JSON number")
    }
    let doubleValue = number.doubleValue
    guard doubleValue.isFinite,
          doubleValue >= 0,
          doubleValue < Double(UInt64.max),
          doubleValue == doubleValue.rounded(.down)
    else {
        throw TestFailure(description: "\(field) is not an unsigned integer")
    }
    return number.uint64Value
}

private func isAllowedID(_ value: String) -> Bool {
    let allowed = Set(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.:@#|".unicodeScalars
    )
    return !value.isEmpty
        && value.utf8.count <= 128
        && value.unicodeScalars.allSatisfy { scalar in
            scalar.value < 128 && allowed.contains(scalar)
        }
}

private func validateLabel(_ value: String, field: String) throws {
    let permittedPunctuation = Set(" _-.:·()[]#@".unicodeScalars)
    try check(!value.isEmpty, "\(field) must not be empty")
    try check(value.utf8.count <= 128, "\(field) is too long")

    for scalar in value.unicodeScalars {
        try check(
            !CharacterSet.controlCharacters.contains(scalar),
            "\(field) contains a control character"
        )
        try check(
            !"/\\<>\"'`".unicodeScalars.contains(scalar),
            "\(field) contains a forbidden label character"
        )
        try check(
            CharacterSet.alphanumerics.contains(scalar)
                || permittedPunctuation.contains(scalar),
            "\(field) contains a character rejected by the FFI validator"
        )
    }
}

private func isLowercaseHex(_ value: String, count: Int) -> Bool {
    let bytes = Array(value.utf8)
    guard bytes.count == count else {
        return false
    }
    return bytes.allSatisfy { byte in
        (byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 102)
    }
}

private func validateSnapshot(
    _ snapshot: [String: Any],
    expectedStatus: String,
    expectedNowMs: UInt64
) throws -> [[String: Any]] {
    try checkEqual(Set(snapshot.keys), expectedSnapshotKeys, "top-level keys")
    try checkEqual(snapshot["stream_id"] as? String, "codex-jsonl-local", "stream_id")

    let watermark = try uint64Value(snapshot["watermark"], "watermark")
    try check(watermark > 0, "watermark must be non-zero")
    try checkEqual(
        try uint64Value(snapshot["earliest_replayable"], "earliest_replayable"),
        0,
        "earliest_replayable"
    )
    try checkEqual(
        try uint64Value(snapshot["generated_at_ms"], "generated_at_ms"),
        expectedNowMs,
        "generated_at_ms"
    )

    guard let sources = snapshot["sources"] as? [[String: Any]] else {
        throw TestFailure(description: "sources is not an array of objects")
    }
    try checkEqual(sources.count, 1, "sources.count")
    let source = sources[0]
    try checkEqual(Set(source.keys), expectedSourceKeys, "source keys")
    try checkEqual(source["source"] as? String, "codex", "source.source")
    try checkEqual(source["status"] as? String, expectedStatus, "source.status")
    try checkEqual(source["host_version"] as? String, "Codex JSONL", "source.host_version")
    try checkEqual(source["coverage"] as? String, expectedCoverage, "source.coverage")
    try checkEqual(source["confidence"] as? String, "reported", "source.confidence")
    try checkEqual(
        try uint64Value(source["observed_at_ms"], "source.observed_at_ms"),
        expectedNowMs,
        "source.observed_at_ms"
    )

    guard let records = snapshot["records"] as? [[String: Any]] else {
        throw TestFailure(description: "records is not an array of objects")
    }

    var seenTaskIDs = Set<String>()
    for (index, record) in records.enumerated() {
        let prefix = "records[\(index)]"
        try checkEqual(Set(record.keys), expectedRecordKeys, "\(prefix) keys")

        guard let taskID = record["task_id"] as? String,
              let sessionID = record["canonical_session_id"] as? String,
              let turnID = record["turn_id"] as? String,
              let hostAlias = record["host_alias"] as? String,
              let projectAlias = record["project_alias"] as? String,
              let sessionAlias = record["session_alias"] as? String,
              let phase = record["phase"] as? String,
              let coverage = record["coverage"] as? String,
              let actionable = record["actionable"] as? Bool,
              let stale = record["stale"] as? Bool
        else {
            throw TestFailure(description: "\(prefix) has missing or mistyped string/bool fields")
        }

        try check(isAllowedID(taskID), "\(prefix).task_id has unsafe characters")
        try check(isAllowedID(sessionID), "\(prefix).canonical_session_id has unsafe characters")
        try check(isAllowedID(turnID), "\(prefix).turn_id has unsafe characters")
        try check(seenTaskIDs.insert(taskID).inserted, "\(prefix).task_id is duplicated")

        try check(taskID.hasPrefix("task:"), "\(prefix).task_id has the wrong prefix")
        try check(
            sessionID.hasPrefix("session:")
                && isLowercaseHex(String(sessionID.dropFirst("session:".count)), count: 32),
            "\(prefix).canonical_session_id must contain a 32-character hex digest"
        )
        try check(
            turnID.hasPrefix("turn:")
                && isLowercaseHex(String(turnID.dropFirst("turn:".count)), count: 32),
            "\(prefix).turn_id must contain a 32-character hex digest"
        )

        try checkEqual(record["source"] as? String, "codex", "\(prefix).source")
        try validateLabel(hostAlias, field: "\(prefix).host_alias")
        try validateLabel(projectAlias, field: "\(prefix).project_alias")
        try validateLabel(sessionAlias, field: "\(prefix).session_alias")
        try validateLabel(coverage, field: "\(prefix).coverage")
        try checkEqual(hostAlias, "本机 OpenUU Host", "\(prefix).host_alias")
        try check(
            projectAlias.hasPrefix("Codex 项目 #")
                && isLowercaseHex(
                    String(projectAlias.dropFirst("Codex 项目 #".count)),
                    count: 8
                ),
            "\(prefix).project_alias has the wrong hash alias shape"
        )
        try check(
            sessionAlias.hasPrefix("会话 #")
                && isLowercaseHex(String(sessionAlias.dropFirst("会话 #".count)), count: 8),
            "\(prefix).session_alias has the wrong hash alias shape"
        )

        try check(
            ["running", "completed", "cancelled", "stopped_unconfirmed"].contains(phase),
            "\(prefix).phase is invalid"
        )
        try checkEqual(record["wait_reason"] as? String, "unspecified", "\(prefix).wait_reason")
        try checkEqual(record["confidence"] as? String, "reported", "\(prefix).confidence")
        try checkEqual(coverage, expectedCoverage, "\(prefix).coverage")

        let observedAt = try uint64Value(record["observed_at_ms"], "\(prefix).observed_at_ms")
        let updatedAt = try uint64Value(record["updated_at_ms"], "\(prefix).updated_at_ms")
        let progressAt = try uint64Value(
            record["last_progress_at_ms"],
            "\(prefix).last_progress_at_ms"
        )
        try check(observedAt > 0, "\(prefix).observed_at_ms is zero")
        try check(updatedAt > 0, "\(prefix).updated_at_ms is zero")
        try check(progressAt > 0, "\(prefix).last_progress_at_ms is zero")
        try check(observedAt <= updatedAt, "\(prefix).observed_at_ms exceeds updated_at_ms")
        try check(
            progressAt <= updatedAt,
            "\(prefix).last_progress_at_ms exceeds updated_at_ms"
        )

        try check(!actionable, "\(prefix).actionable must be false")
        if stale {
            try checkEqual(
                phase,
                "stopped_unconfirmed",
                "\(prefix) stale phase"
            )
        } else {
            try check(
                phase != "stopped_unconfirmed",
                "\(prefix) stopped_unconfirmed must be stale"
            )
        }
    }

    return records
}

private func verifyPrivacy(_ json: String, tokens: [String]) throws {
    for token in tokens where !token.isEmpty {
        try check(!json.contains(token), "snapshot leaked forbidden token: \(token)")
    }
}

private func recordsByTurnID(
    _ records: [[String: Any]]
) throws -> [String: [String: Any]] {
    var result: [String: [String: Any]] = [:]
    for record in records {
        guard let turnID = record["turn_id"] as? String else {
            throw TestFailure(description: "record is missing turn_id")
        }
        result[turnID] = record
    }
    return result
}

private func record(byUpdatedAt records: [[String: Any]], updatedAt: UInt64) throws -> [String: Any] {
    let matches = try records.filter {
        try uint64Value($0["updated_at_ms"], "updated_at_ms") == updatedAt
    }
    try checkEqual(matches.count, 1, "records matching updated_at_ms \(updatedAt)")
    return matches[0]
}

private func defaultConfiguration(
    for fixture: SessionFixture,
    maxRecentFiles: Int = 24,
    terminalRetention: TimeInterval = 3600,
    runningStaleInterval: TimeInterval = 1800,
    maxLineBytes: Int = 262144,
    metadataStore: AgentMonitorCodexMetadataStore? = nil,
    metadataRefreshInterval: TimeInterval = 15
) -> AgentMonitorCodexCollectorConfiguration {
    AgentMonitorCodexCollectorConfiguration(
        sessionsDirectory: fixture.sessionsDirectory,
        hostAlias: "本机 OpenUU Host",
        maxRecentFiles: maxRecentFiles,
        terminalRetention: terminalRetention,
        runningStaleInterval: runningStaleInterval,
        maxLineBytes: maxLineBytes,
        metadataStore: metadataStore,
        metadataRefreshInterval: metadataRefreshInterval
    )
}

private func testInitialSnapshotShapePrivacyAndIdempotence() throws {
    let fixture = try makeFixture(label: "initial")
    defer { removeFixture(fixture) }

    let baseSeconds: TimeInterval = 1_800_000_000
    let clock = MutableClock(seconds: baseSeconds)
    let rawStartTurn = "raw-turn-start-\(UUID().uuidString)"

    let promptLine = try jsonLine([
        "type": "response_item",
        "payload": [
            "type": "message",
            "cwd": "SECRET_CWD",
            "content": "SECRET_PROMPT_TOKEN"
        ]
    ])
    let hugeObject: [String: Any] = [
        "type": "response_item",
        "event_msg": "event_msg",
        "task_started": "task_started",
        "payload": [
            "type": "message",
            "content": "SECRET_PROMPT_TOKEN SECRET_REPLY_TOKEN SECRET_CWD "
                + String(repeating: "X", count: 1800)
        ]
    ]
    let hugeLine = try jsonLine(hugeObject)
    try check(hugeLine.utf8.count > 512, "test oversized line was not large enough")

    let malformedLine = "{\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\","
    let otherEvent = try jsonLine([
        "type": "event_msg",
        "timestamp": iso8601String(Date(timeIntervalSince1970: baseSeconds - 3)),
        "payload": [
            "type": "agent_message",
            "message": "SECRET_REPLY_TOKEN",
            "cwd": "SECRET_CWD"
        ]
    ])
    let startLine = try lifecycleLine(
        kind: "task_started",
        turnID: rawStartTurn,
        at: Date(timeIntervalSince1970: baseSeconds - 2)
    )

    var initialData = Data()
    for line in [promptLine, hugeLine, malformedLine, otherEvent, startLine] {
        initialData.append(contentsOf: line.utf8)
        initialData.append(0x0A)
    }
    try writeFile(initialData, to: fixture.fileURL)

    let collector = AgentMonitorCodexCollector(
        configuration: defaultConfiguration(
            for: fixture,
            runningStaleInterval: 3600,
            maxLineBytes: 512
        ),
        now: { clock.current }
    )

    let firstJSON = try XCTUnwrap(collector.poll(), "first poll")
    let firstSnapshot = try snapshotObject(firstJSON)
    let firstRecords = try validateSnapshot(
        firstSnapshot,
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(firstRecords.count, 1, "initial record count")
    try checkEqual(collector.visibleTaskCount, 1, "visibleTaskCount")
    try checkEqual(collector.sourceHealthy, true, "sourceHealthy")

    let record = firstRecords[0]
    try checkEqual(record["phase"] as? String, "running", "initial phase")
    try checkEqual(record["stale"] as? Bool, false, "initial stale")
    let expectedInitialAt = UInt64((baseSeconds - 2) * 1000)
    try checkEqual(
        try uint64Value(record["observed_at_ms"], "observed_at_ms"),
        expectedInitialAt,
        "initial observed_at_ms"
    )
    try checkEqual(
        try uint64Value(record["updated_at_ms"], "updated_at_ms"),
        expectedInitialAt,
        "initial updated_at_ms"
    )
    try checkEqual(
        try uint64Value(record["last_progress_at_ms"], "last_progress_at_ms"),
        expectedInitialAt,
        "initial last_progress_at_ms"
    )
    try checkEqual(
        try uint64Value(firstSnapshot["watermark"], "watermark"),
        milliseconds(clock.current),
        "initial watermark"
    )

    try verifyPrivacy(
        firstJSON,
        tokens: [
            "SECRET_PROMPT_TOKEN",
            "SECRET_REPLY_TOKEN",
            "SECRET_CWD",
            rawStartTurn,
            fixture.rawUUID,
            fixture.filename,
            fixture.rawSessionStem,
            fixture.fileURL.path,
            fixture.sessionsDirectory.path,
            fixture.baseURL.path
        ]
    )

    try check(collector.poll() == nil, "unchanged poll should return nil")
    try checkEqual(collector.visibleTaskCount, 1, "visibleTaskCount after unchanged poll")
    try checkEqual(collector.sourceHealthy, true, "sourceHealthy after unchanged poll")
}

private func testCompletionAbortAndMultipleTurns() throws {
    let fixture = try makeFixture(label: "lifecycle")
    defer { removeFixture(fixture) }

    let baseSeconds: TimeInterval = 1_800_000_100
    let clock = MutableClock(seconds: baseSeconds)
    let rawTurnA = "raw-turn-alpha-\(UUID().uuidString)"
    let rawTurnB = "raw-turn-beta-\(UUID().uuidString)"

    try appendLine(
        try lifecycleLine(
            kind: "task_started",
            turnID: rawTurnA,
            at: Date(timeIntervalSince1970: baseSeconds - 5)
        ),
        to: fixture.fileURL
    )
    try appendLine(
        try lifecycleLine(
            kind: "task_started",
            turnID: rawTurnB,
            at: Date(timeIntervalSince1970: baseSeconds - 4)
        ),
        to: fixture.fileURL
    )

    let collector = AgentMonitorCodexCollector(
        configuration: defaultConfiguration(for: fixture),
        now: { clock.current }
    )

    let initialJSON = try XCTUnwrap(collector.poll(), "initial multi-turn poll")
    let initialSnapshot = try snapshotObject(initialJSON)
    let initialRecords = try validateSnapshot(
        initialSnapshot,
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(initialRecords.count, 2, "initial turn count")
    let initialWatermark = try uint64Value(initialSnapshot["watermark"], "initial watermark")

    let recordAInitial = try record(
        byUpdatedAt: initialRecords,
        updatedAt: UInt64((baseSeconds - 5) * 1000)
    )
    let recordBInitial = try record(
        byUpdatedAt: initialRecords,
        updatedAt: UInt64((baseSeconds - 4) * 1000)
    )
    guard let turnAID = recordAInitial["turn_id"] as? String,
          let turnBID = recordBInitial["turn_id"] as? String,
          let taskAID = recordAInitial["task_id"] as? String,
          let taskBID = recordBInitial["task_id"] as? String,
          let sessionAID = recordAInitial["canonical_session_id"] as? String,
          let sessionBID = recordBInitial["canonical_session_id"] as? String
    else {
        throw TestFailure(description: "missing identifiers in initial multi-turn records")
    }

    try check(turnAID != turnBID, "different turns must have different hashed turn IDs")
    try check(taskAID != taskBID, "different turns must have different task IDs")
    try checkEqual(sessionAID, sessionBID, "turns in one file must share the session ID")

    try appendLine(
        try lifecycleLine(
            kind: "task_complete",
            turnID: rawTurnA,
            at: Date(timeIntervalSince1970: baseSeconds - 2),
            extras: ["duration_ms": 4321, "output": "SECRET_REPLY_TOKEN"]
        ),
        to: fixture.fileURL
    )
    try appendLine(
        try lifecycleLine(
            kind: "turn_aborted",
            turnID: rawTurnB,
            at: Date(timeIntervalSince1970: baseSeconds - 1),
            extras: ["reason": "interrupted", "message": "SECRET_REPLY_TOKEN"]
        ),
        to: fixture.fileURL
    )

    let updatedJSON = try XCTUnwrap(collector.poll(), "updated lifecycle poll")
    let updatedSnapshot = try snapshotObject(updatedJSON)
    let updatedRecords = try validateSnapshot(
        updatedSnapshot,
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(updatedRecords.count, 2, "updated turn count")
    let updatedWatermark = try uint64Value(updatedSnapshot["watermark"], "updated watermark")
    try check(updatedWatermark > initialWatermark, "watermark must increase")

    let byTurn = try recordsByTurnID(updatedRecords)
    let completed = try XCTUnwrap(byTurn[turnAID], "completed turn A")
    let cancelled = try XCTUnwrap(byTurn[turnBID], "cancelled turn B")
    try checkEqual(completed["phase"] as? String, "completed", "turn A phase")
    try checkEqual(completed["stale"] as? Bool, false, "turn A stale")
    try checkEqual(cancelled["phase"] as? String, "cancelled", "turn B phase")
    try checkEqual(cancelled["stale"] as? Bool, false, "turn B stale")
    try checkEqual(
        try uint64Value(completed["updated_at_ms"], "completed updated_at_ms"),
        UInt64((baseSeconds - 2) * 1000),
        "completed updated_at_ms"
    )
    try checkEqual(
        try uint64Value(cancelled["updated_at_ms"], "cancelled updated_at_ms"),
        UInt64((baseSeconds - 1) * 1000),
        "cancelled updated_at_ms"
    )

    try appendLine(
        try lifecycleLine(
            kind: "task_started",
            turnID: rawTurnA,
            at: Date(timeIntervalSince1970: baseSeconds - 6)
        ),
        to: fixture.fileURL
    )
    try check(
        collector.poll() == nil,
        "older task_started must not regress a completed turn"
    )

    try appendLine(
        try lifecycleLine(
            kind: "task_started",
            turnID: rawTurnA,
            at: Date(timeIntervalSince1970: baseSeconds - 2)
        ),
        to: fixture.fileURL
    )
    try check(
        collector.poll() == nil,
        "same-timestamp task_started must not override a terminal turn"
    )

    try appendLine(
        try lifecycleLine(
            kind: "task_started",
            turnID: rawTurnB,
            at: Date(timeIntervalSince1970: baseSeconds - 3)
        ),
        to: fixture.fileURL
    )
    try check(
        collector.poll() == nil,
        "older task_started must not regress an aborted turn"
    )

    collector.requestForcedSnapshot()
    let forcedTerminalJSON = try XCTUnwrap(
        collector.poll(),
        "forced terminal snapshot after late starts"
    )
    let forcedTerminalRecords = try validateSnapshot(
        try snapshotObject(forcedTerminalJSON),
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    let forcedByTurn = try recordsByTurnID(forcedTerminalRecords)
    try checkEqual(
        forcedByTurn[turnAID]?["phase"] as? String,
        "completed",
        "late starts must preserve completed phase"
    )
    try checkEqual(
        forcedByTurn[turnBID]?["phase"] as? String,
        "cancelled",
        "late starts must preserve cancelled phase"
    )
    try checkEqual(
        try uint64Value(
            forcedByTurn[turnAID]?["updated_at_ms"],
            "completed updated_at_ms after late starts"
        ),
        UInt64((baseSeconds - 2) * 1000),
        "late starts must preserve completed evidence time"
    )

    try verifyPrivacy(
        updatedJSON,
        tokens: [
            rawTurnA,
            rawTurnB,
            fixture.rawUUID,
            fixture.filename,
            "SECRET_REPLY_TOKEN",
            "duration_ms",
            "interrupted"
        ]
    )
    try check(collector.poll() == nil, "unchanged terminal snapshot should return nil")
}

private func testPartialOversizedAndTruncatedLines() throws {
    let fixture = try makeFixture(label: "streaming")
    defer { removeFixture(fixture) }

    let baseSeconds: TimeInterval = 1_800_000_200
    let clock = MutableClock(seconds: baseSeconds)
    let rawTurnA = "raw-turn-partial-a-\(UUID().uuidString)"
    let rawTurnB = "raw-turn-partial-b-\(UUID().uuidString)"
    let rawTurnC = "raw-turn-partial-c-\(UUID().uuidString)"

    let lineA = try lifecycleLine(
        kind: "task_started",
        turnID: rawTurnA,
        at: Date(timeIntervalSince1970: baseSeconds - 5)
    )
    let lineAData = Data(lineA.utf8)
    let splitIndex = lineAData.count / 2
    try appendData(Data(lineAData.prefix(splitIndex)), to: fixture.fileURL)

    let collector = AgentMonitorCodexCollector(
        configuration: defaultConfiguration(
            for: fixture,
            runningStaleInterval: 3600,
            maxLineBytes: 256
        ),
        now: { clock.current }
    )

    let emptyJSON = try XCTUnwrap(collector.poll(), "initial empty snapshot")
    let emptySnapshot = try snapshotObject(emptyJSON)
    let emptyRecords = try validateSnapshot(
        emptySnapshot,
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(emptyRecords.count, 0, "incomplete line must not create a task")
    let firstWatermark = try uint64Value(emptySnapshot["watermark"], "empty watermark")
    try check(collector.poll() == nil, "unchanged partial file should return nil")

    var remainder = Data(lineAData.suffix(from: splitIndex))
    remainder.append(0x0A)
    try appendData(remainder, to: fixture.fileURL)

    let partialCompletedJSON = try XCTUnwrap(collector.poll(), "completed partial line poll")
    let partialCompletedSnapshot = try snapshotObject(partialCompletedJSON)
    let partialRecords = try validateSnapshot(
        partialCompletedSnapshot,
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(partialRecords.count, 1, "completed partial line record count")
    try checkEqual(partialRecords[0]["phase"] as? String, "running", "partial line phase")
    let secondWatermark = try uint64Value(
        partialCompletedSnapshot["watermark"],
        "partial completed watermark"
    )
    try check(secondWatermark > firstWatermark, "watermark must increase after partial completes")

    let hugeLine = try jsonLine([
        "type": "response_item",
        "event_msg": "event_msg",
        "task_started": "task_started",
        "payload": [
            "type": "message",
            "content": "SECRET_PROMPT_TOKEN SECRET_REPLY_TOKEN SECRET_CWD "
                + String(repeating: "Y", count: 700)
        ]
    ])
    let hugeData = Data(hugeLine.utf8)
    try check(hugeData.count > 256, "oversized line must exceed configured limit")
    try appendData(Data(hugeData.prefix(200)), to: fixture.fileURL)
    try check(collector.poll() == nil, "incomplete oversized line should not change snapshot")

    var hugeRemainder = Data(hugeData.dropFirst(200))
    hugeRemainder.append(0x0A)
    hugeRemainder.append(contentsOf: try lifecycleLine(
        kind: "task_started",
        turnID: rawTurnB,
        at: Date(timeIntervalSince1970: baseSeconds - 2)
    ).utf8)
    hugeRemainder.append(0x0A)
    try appendData(hugeRemainder, to: fixture.fileURL)

    let afterHugeJSON = try XCTUnwrap(collector.poll(), "poll after oversized line")
    let afterHugeSnapshot = try snapshotObject(afterHugeJSON)
    let afterHugeRecords = try validateSnapshot(
        afterHugeSnapshot,
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(afterHugeRecords.count, 2, "record count after oversized line")
    let thirdWatermark = try uint64Value(afterHugeSnapshot["watermark"], "after huge watermark")
    try check(thirdWatermark > secondWatermark, "watermark must increase after turn B")
    try verifyPrivacy(
        afterHugeJSON,
        tokens: ["SECRET_PROMPT_TOKEN", "SECRET_REPLY_TOKEN", "SECRET_CWD"]
    )

    let replacement = try lifecycleLine(
        kind: "task_started",
        turnID: rawTurnC,
        at: Date(timeIntervalSince1970: baseSeconds - 1)
    ) + "\n"
    try truncateAndWrite(Data(replacement.utf8), to: fixture.fileURL)

    let rebuiltJSON = try XCTUnwrap(collector.poll(), "poll after truncation")
    let rebuiltSnapshot = try snapshotObject(rebuiltJSON)
    let rebuiltRecords = try validateSnapshot(
        rebuiltSnapshot,
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(rebuiltRecords.count, 1, "truncation must rebuild file state")
    try checkEqual(rebuiltRecords[0]["phase"] as? String, "running", "rebuilt phase")
    let fourthWatermark = try uint64Value(rebuiltSnapshot["watermark"], "rebuilt watermark")
    try check(fourthWatermark > thirdWatermark, "watermark must increase after rebuild")
    try verifyPrivacy(
        rebuiltJSON,
        tokens: [rawTurnA, rawTurnB, rawTurnC]
    )
}

private func testOversizedLifecycleLineDegradesSource() throws {
    let fixture = try makeFixture(label: "oversized-lifecycle")
    defer { removeFixture(fixture) }

    let baseSeconds: TimeInterval = 1_800_000_250
    let clock = MutableClock(seconds: baseSeconds)
    let rawTurn = "raw-turn-oversized-lifecycle-\(UUID().uuidString)"
    let secretPayload = "SECRET_OVERSIZED_LIFECYCLE_PAYLOAD"

    try appendLine(
        try lifecycleLine(
            kind: "task_started",
            turnID: rawTurn,
            at: Date(timeIntervalSince1970: baseSeconds - 10)
        ),
        to: fixture.fileURL
    )

    let collector = AgentMonitorCodexCollector(
        configuration: defaultConfiguration(
            for: fixture,
            maxLineBytes: 256
        ),
        now: { clock.current }
    )

    let runningJSON = try XCTUnwrap(collector.poll(), "running before oversized lifecycle")
    let runningRecords = try validateSnapshot(
        try snapshotObject(runningJSON),
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(runningRecords.count, 1, "running record before gap")
    try checkEqual(collector.sourceHealthy, true, "healthy before gap")

    let oversizedCompletion = try lifecycleLine(
        kind: "task_complete",
        turnID: rawTurn,
        at: Date(timeIntervalSince1970: baseSeconds - 1),
        extras: [
            "padding": secretPayload + String(repeating: "Z", count: 700)
        ]
    )
    let oversizedData = Data(oversizedCompletion.utf8)
    try check(
        oversizedData.count > 256,
        "lifecycle line must exceed configured maxLineBytes"
    )
    try appendData(oversizedData + Data([0x0A]), to: fixture.fileURL)

    let degradedJSON = try XCTUnwrap(
        collector.poll(),
        "oversized lifecycle line must produce a degraded snapshot"
    )
    let degradedSnapshot = try snapshotObject(degradedJSON)
    let degradedRecords = try validateSnapshot(
        degradedSnapshot,
        expectedStatus: "degraded",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(collector.sourceHealthy, false, "oversized lifecycle sourceHealthy")
    try checkEqual(collector.visibleTaskCount, 1, "oversized lifecycle visibleTaskCount")
    try checkEqual(degradedRecords.count, 1, "last known record survives coverage gap")
    try checkEqual(
        degradedRecords[0]["phase"] as? String,
        "running",
        "dropped completion must not fabricate completed state"
    )
    try check(collector.poll() == nil, "unchanged degraded snapshot should return nil")
    try verifyPrivacy(degradedJSON, tokens: [secretPayload, rawTurn, fixture.rawUUID])

    let recoveryTurn = "raw-turn-oversized-recovery-\(UUID().uuidString)"
    let replacement = try lifecycleLine(
        kind: "task_started",
        turnID: recoveryTurn,
        at: Date(timeIntervalSince1970: baseSeconds)
    ) + "\n"
    try truncateAndWrite(Data(replacement.utf8), to: fixture.fileURL)

    let rebuiltJSON = try XCTUnwrap(
        collector.poll(),
        "file rebuild must clear oversized lifecycle gap"
    )
    let rebuiltRecords = try validateSnapshot(
        try snapshotObject(rebuiltJSON),
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(rebuiltRecords.count, 1, "rebuilt clean record count")
    try checkEqual(collector.sourceHealthy, true, "rebuilt oversized sourceHealthy")
    try verifyPrivacy(rebuiltJSON, tokens: [secretPayload, rawTurn, recoveryTurn])
}

private func testOversizedNonLifecycleEventMessageRemainsHealthy() throws {
    let fixture = try makeFixture(label: "oversized-non-lifecycle")
    defer { removeFixture(fixture) }

    let baseSeconds: TimeInterval = 1_800_000_270
    let clock = MutableClock(seconds: baseSeconds)
    let rawTurn = "raw-turn-oversized-non-lifecycle-\(UUID().uuidString)"
    let secretPayload = "SECRET_NORMAL_EVENT_MESSAGE"

    try appendLine(
        try lifecycleLine(
            kind: "task_started",
            turnID: rawTurn,
            at: Date(timeIntervalSince1970: baseSeconds - 10)
        ),
        to: fixture.fileURL
    )

    let collector = AgentMonitorCodexCollector(
        configuration: defaultConfiguration(
            for: fixture,
            maxLineBytes: 256
        ),
        now: { clock.current }
    )
    _ = try XCTUnwrap(collector.poll(), "initial running snapshot")

    let oversizedNormalEvent = try jsonLine([
        "type": "event_msg",
        "timestamp": iso8601String(Date(timeIntervalSince1970: baseSeconds - 5)),
        "payload": [
            "type": "item_completed",
            "event": "task_complete",
            "content": secretPayload + String(repeating: "N", count: 900)
        ]
    ])
    let oversizedData = Data(oversizedNormalEvent.utf8)
    try check(
        oversizedData.count > 256,
        "non-lifecycle event_msg must exceed configured maxLineBytes"
    )
    try appendData(oversizedData + Data([0x0A]), to: fixture.fileURL)
    try check(
        collector.poll() == nil,
        "oversized non-lifecycle event_msg must not fabricate or degrade state"
    )
    try checkEqual(collector.sourceHealthy, true, "non-lifecycle event sourceHealthy")
    try checkEqual(collector.visibleTaskCount, 1, "non-lifecycle event task count")

    try appendLine(
        try lifecycleLine(
            kind: "task_complete",
            turnID: rawTurn,
            at: Date(timeIntervalSince1970: baseSeconds - 1)
        ),
        to: fixture.fileURL
    )
    let completedJSON = try XCTUnwrap(collector.poll(), "completion after normal oversized line")
    let completedRecords = try validateSnapshot(
        try snapshotObject(completedJSON),
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(completedRecords.count, 1, "completed record count")
    try checkEqual(completedRecords[0]["phase"] as? String, "completed", "completed phase")
    try verifyPrivacy(completedJSON, tokens: [secretPayload, rawTurn, fixture.rawUUID])
}

private func testStaleTransitionForcedSnapshotAndLateCompletion() throws {
    let fixture = try makeFixture(label: "stale")
    defer { removeFixture(fixture) }

    let baseSeconds: TimeInterval = 1_800_000_300
    let clock = MutableClock(seconds: baseSeconds)
    let rawTurn = "raw-turn-stale-\(UUID().uuidString)"

    try appendLine(
        try lifecycleLine(
            kind: "task_started",
            turnID: rawTurn,
            at: Date(timeIntervalSince1970: baseSeconds)
        ),
        to: fixture.fileURL
    )

    let collector = AgentMonitorCodexCollector(
        configuration: defaultConfiguration(
            for: fixture,
            terminalRetention: 3600,
            runningStaleInterval: 30
        ),
        now: { clock.current }
    )

    let runningJSON = try XCTUnwrap(collector.poll(), "running snapshot")
    let runningSnapshot = try snapshotObject(runningJSON)
    let runningRecords = try validateSnapshot(
        runningSnapshot,
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(runningRecords[0]["phase"] as? String, "running", "running phase")
    try checkEqual(runningRecords[0]["stale"] as? Bool, false, "running stale")
    let firstWatermark = try uint64Value(runningSnapshot["watermark"], "running watermark")
    try check(collector.poll() == nil, "stable running poll should return nil")

    clock.advance(seconds: 31)
    let staleJSON = try XCTUnwrap(collector.poll(), "stale transition snapshot")
    let staleSnapshot = try snapshotObject(staleJSON)
    let staleRecords = try validateSnapshot(
        staleSnapshot,
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(staleRecords.count, 1, "stale record count")
    try checkEqual(
        staleRecords[0]["phase"] as? String,
        "stopped_unconfirmed",
        "stale phase"
    )
    try checkEqual(staleRecords[0]["stale"] as? Bool, true, "stale flag")
    try checkEqual(
        try uint64Value(staleRecords[0]["updated_at_ms"], "stale updated_at_ms"),
        UInt64(baseSeconds * 1000),
        "stale evidence timestamp"
    )
    let secondWatermark = try uint64Value(staleSnapshot["watermark"], "stale watermark")
    try check(secondWatermark > firstWatermark, "watermark must increase on stale transition")
    try check(collector.poll() == nil, "stable stale poll should return nil")

    collector.requestForcedSnapshot()
    let forcedJSON = try XCTUnwrap(collector.poll(), "forced snapshot")
    let forcedSnapshot = try snapshotObject(forcedJSON)
    let forcedRecords = try validateSnapshot(
        forcedSnapshot,
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(forcedRecords[0]["phase"] as? String, "stopped_unconfirmed", "forced phase")
    try checkEqual(forcedRecords[0]["stale"] as? Bool, true, "forced stale")
    let thirdWatermark = try uint64Value(forcedSnapshot["watermark"], "forced watermark")
    try check(thirdWatermark > secondWatermark, "forced watermark must increase")
    try check(collector.poll() == nil, "poll after forced snapshot should return nil")

    try appendLine(
        try lifecycleLine(
            kind: "task_complete",
            turnID: rawTurn,
            at: Date(timeIntervalSince1970: baseSeconds + 30)
        ),
        to: fixture.fileURL
    )
    let completedJSON = try XCTUnwrap(collector.poll(), "late completion snapshot")
    let completedSnapshot = try snapshotObject(completedJSON)
    let completedRecords = try validateSnapshot(
        completedSnapshot,
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(completedRecords[0]["phase"] as? String, "completed", "late completion phase")
    try checkEqual(completedRecords[0]["stale"] as? Bool, false, "late completion stale")
    let fourthWatermark = try uint64Value(completedSnapshot["watermark"], "completion watermark")
    try check(fourthWatermark > thirdWatermark, "watermark must increase on completion")
    try verifyPrivacy(completedJSON, tokens: [rawTurn, fixture.rawUUID, fixture.filename])
}

private func testDegradedMissingDirectoryAndRecovery() throws {
    let fileManager = FileManager.default
    let baseURL = URL(
        fileURLWithPath: "/private/tmp/openuu-codex-collector-missing-\(UUID().uuidString)",
        isDirectory: true
    )
    let sessionsDirectory = baseURL.appendingPathComponent("sessions", isDirectory: true)
    let dateDirectory = sessionsDirectory.appendingPathComponent("2026/12/24", isDirectory: true)
    defer {
        try? fileManager.removeItem(at: baseURL)
    }

    let baseSeconds: TimeInterval = 1_800_000_400
    let clock = MutableClock(seconds: baseSeconds)
    let configuration = AgentMonitorCodexCollectorConfiguration(
        sessionsDirectory: sessionsDirectory,
        hostAlias: "本机 OpenUU Host",
        maxRecentFiles: 24,
        terminalRetention: 3600,
        runningStaleInterval: 3600,
        maxLineBytes: 262144
    )
    let collector = AgentMonitorCodexCollector(
        configuration: configuration,
        now: { clock.current }
    )

    let degradedJSON = try XCTUnwrap(collector.poll(), "initial degraded snapshot")
    let degradedSnapshot = try snapshotObject(degradedJSON)
    let degradedRecords = try validateSnapshot(
        degradedSnapshot,
        expectedStatus: "degraded",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(degradedRecords.count, 0, "degraded records count")
    try checkEqual(collector.visibleTaskCount, 0, "degraded visibleTaskCount")
    try checkEqual(collector.sourceHealthy, false, "degraded sourceHealthy")
    let firstWatermark = try uint64Value(degradedSnapshot["watermark"], "degraded watermark")
    try check(collector.poll() == nil, "unchanged degraded poll should return nil")

    try fileManager.createDirectory(at: dateDirectory, withIntermediateDirectories: true)
    let rawTurnA = "raw-turn-recovered-a-\(UUID().uuidString)"
    let filename = "rollout-2026-12-24T04-05-06-\(UUID().uuidString.lowercased()).jsonl"
    let fileURL = dateDirectory.appendingPathComponent(filename)
    try writeFile(
        Data(
            (try lifecycleLine(
                kind: "task_started",
                turnID: rawTurnA,
                at: Date(timeIntervalSince1970: baseSeconds)
            ) + "\n").utf8
        ),
        to: fileURL
    )

    let recoveredJSON = try XCTUnwrap(collector.poll(), "recovered snapshot")
    let recoveredSnapshot = try snapshotObject(recoveredJSON)
    let recoveredRecords = try validateSnapshot(
        recoveredSnapshot,
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(recoveredRecords.count, 1, "recovered record count")
    try checkEqual(collector.visibleTaskCount, 1, "recovered visibleTaskCount")
    try checkEqual(collector.sourceHealthy, true, "recovered sourceHealthy")
    let recoveredTurnID = recoveredRecords[0]["turn_id"]
    let secondWatermark = try uint64Value(recoveredSnapshot["watermark"], "recovered watermark")
    try check(secondWatermark > firstWatermark, "watermark must increase after recovery")
    try check(collector.poll() == nil, "unchanged recovered poll should return nil")
    try verifyPrivacy(
        recoveredJSON,
        tokens: [rawTurnA, filename, fileURL.path, sessionsDirectory.path, baseURL.path]
    )

    try fileManager.removeItem(at: baseURL)
    let degradedAgainJSON = try XCTUnwrap(collector.poll(), "second degraded snapshot")
    let degradedAgainSnapshot = try snapshotObject(degradedAgainJSON)
    let degradedAgainRecords = try validateSnapshot(
        degradedAgainSnapshot,
        expectedStatus: "degraded",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(degradedAgainRecords.count, 0, "second degraded records count")
    try checkEqual(collector.visibleTaskCount, 0, "second degraded visibleTaskCount")
    try checkEqual(collector.sourceHealthy, false, "second degraded sourceHealthy")
    let thirdWatermark = try uint64Value(
        degradedAgainSnapshot["watermark"],
        "second degraded watermark"
    )
    try check(thirdWatermark > secondWatermark, "watermark must increase on degradation")
    try check(collector.poll() == nil, "unchanged second degraded poll should return nil")

    try fileManager.createDirectory(at: dateDirectory, withIntermediateDirectories: true)
    let rawTurnB = "raw-turn-recovered-b-\(UUID().uuidString)"
    try writeFile(
        Data(
            (try lifecycleLine(
                kind: "task_started",
                turnID: rawTurnB,
                at: Date(timeIntervalSince1970: baseSeconds + 1)
            ) + "\n").utf8
        ),
        to: fileURL
    )
    clock.advance(seconds: 1)

    let recoveredAgainJSON = try XCTUnwrap(collector.poll(), "second recovered snapshot")
    let recoveredAgainSnapshot = try snapshotObject(recoveredAgainJSON)
    let recoveredAgainRecords = try validateSnapshot(
        recoveredAgainSnapshot,
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(recoveredAgainRecords.count, 1, "second recovered record count")
    try checkEqual(collector.sourceHealthy, true, "second recovered sourceHealthy")
    try check(
        recoveredAgainRecords[0]["turn_id"] as? String != recoveredTurnID as? String,
        "new file content should rebuild state after recreation"
    )
}

private func testTerminalRetentionAndRecordCap() throws {
    let retentionFixture = try makeFixture(label: "retention")
    defer { removeFixture(retentionFixture) }

    let baseSeconds: TimeInterval = 1_800_000_500
    let clock = MutableClock(seconds: baseSeconds)
    let rawTurnA = "raw-turn-retention-a-\(UUID().uuidString)"
    let rawTurnB = "raw-turn-retention-b-\(UUID().uuidString)"

    try appendLine(
        try lifecycleLine(
            kind: "task_started",
            turnID: rawTurnA,
            at: Date(timeIntervalSince1970: baseSeconds)
        ),
        to: retentionFixture.fileURL
    )
    try appendLine(
        try lifecycleLine(
            kind: "task_started",
            turnID: rawTurnB,
            at: Date(timeIntervalSince1970: baseSeconds)
        ),
        to: retentionFixture.fileURL
    )
    try appendLine(
        try lifecycleLine(
            kind: "task_complete",
            turnID: rawTurnA,
            at: Date(timeIntervalSince1970: baseSeconds)
        ),
        to: retentionFixture.fileURL
    )

    let collector = AgentMonitorCodexCollector(
        configuration: defaultConfiguration(
            for: retentionFixture,
            terminalRetention: 10,
            runningStaleInterval: 3600
        ),
        now: { clock.current }
    )

    let initialJSON = try XCTUnwrap(collector.poll(), "retention initial snapshot")
    let initialSnapshot = try snapshotObject(initialJSON)
    let initialRecords = try validateSnapshot(
        initialSnapshot,
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(initialRecords.count, 2, "initial retention count")
    let initialWatermark = try uint64Value(initialSnapshot["watermark"], "retention watermark")

    clock.advance(seconds: 11)
    let retainedJSON = try XCTUnwrap(collector.poll(), "retention expiry snapshot")
    let retainedSnapshot = try snapshotObject(retainedJSON)
    let retainedRecords = try validateSnapshot(
        retainedSnapshot,
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(retainedRecords.count, 1, "expired terminal task must be removed")
    try checkEqual(retainedRecords[0]["phase"] as? String, "running", "remaining phase")
    let retainedWatermark = try uint64Value(retainedSnapshot["watermark"], "retained watermark")
    try check(retainedWatermark > initialWatermark, "watermark must increase on expiry")
    try check(collector.poll() == nil, "stable retained snapshot should return nil")

    let capFixture = try makeFixture(label: "cap")
    defer { removeFixture(capFixture) }
    let capBaseSeconds: TimeInterval = 1_800_000_600
    let capClock = MutableClock(seconds: capBaseSeconds)
    let rawRunningTurn = "raw-turn-cap-running-\(UUID().uuidString)"

    var bulkLines = try lifecycleLine(
        kind: "task_started",
        turnID: rawRunningTurn,
        at: Date(timeIntervalSince1970: capBaseSeconds - 500)
    ) + "\n"
    for index in 0..<205 {
        let eventDate = Date(timeIntervalSince1970: capBaseSeconds - 300 + Double(index))
        bulkLines += try lifecycleLine(
            kind: "task_complete",
            turnID: "raw-turn-cap-terminal-\(index)-\(UUID().uuidString)",
            at: eventDate
        ) + "\n"
    }
    try writeFile(Data(bulkLines.utf8), to: capFixture.fileURL)

    let capCollector = AgentMonitorCodexCollector(
        configuration: defaultConfiguration(
            for: capFixture,
            terminalRetention: 3600,
            runningStaleInterval: 3600
        ),
        now: { capClock.current }
    )
    let cappedJSON = try XCTUnwrap(capCollector.poll(), "capped snapshot")
    let cappedSnapshot = try snapshotObject(cappedJSON)
    let cappedRecords = try validateSnapshot(
        cappedSnapshot,
        expectedStatus: "ok",
        expectedNowMs: milliseconds(capClock.current)
    )
    try checkEqual(cappedRecords.count, 64, "record cap")
    try checkEqual(capCollector.visibleTaskCount, 64, "capped visibleTaskCount")
    try checkEqual(
        cappedRecords.filter { $0["phase"] as? String == "running" }.count,
        1,
        "active task count under cap"
    )
    try checkEqual(
        cappedRecords.filter { $0["phase"] as? String == "completed" }.count,
        63,
        "recent terminal task count under cap"
    )
    try check(capCollector.poll() == nil, "stable capped snapshot should return nil")
}

private func testRecentFileSelectionAndPathShape() throws {
    let fixture = try makeFixture(label: "selection")
    defer { removeFixture(fixture) }

    let baseSeconds: TimeInterval = 1_800_000_700
    let clock = MutableClock(seconds: baseSeconds)
    let dateDirectory = fixture.fileURL.deletingLastPathComponent()
    let fileManager = FileManager.default

    let newerURL = fixture.fileURL
    let olderURL = dateDirectory.appendingPathComponent(
        "rollout-2026-12-24T01-00-00-\(UUID().uuidString.lowercased()).jsonl"
    )
    let wrongExtensionURL = dateDirectory.appendingPathComponent(
        "rollout-2026-12-24T01-00-00-\(UUID().uuidString.lowercased()).txt"
    )
    let wrongPrefixURL = dateDirectory.appendingPathComponent(
        "session-2026-12-24T01-00-00-\(UUID().uuidString.lowercased()).jsonl"
    )
    let wrongMonthDirectory = fixture.sessionsDirectory.appendingPathComponent(
        "2026/13/24",
        isDirectory: true
    )
    let wrongMonthURL = wrongMonthDirectory.appendingPathComponent(
        "rollout-2026-13-24T01-00-00-\(UUID().uuidString.lowercased()).jsonl"
    )
    let nestedDirectory = dateDirectory.appendingPathComponent("nested", isDirectory: true)
    let nestedURL = nestedDirectory.appendingPathComponent(
        "rollout-2026-12-24T01-00-00-\(UUID().uuidString.lowercased()).jsonl"
    )
    try fileManager.createDirectory(at: wrongMonthDirectory, withIntermediateDirectories: true)
    try fileManager.createDirectory(at: nestedDirectory, withIntermediateDirectories: true)

    let rawNewerTurn = "raw-turn-newer-\(UUID().uuidString)"
    let rawOlderTurn = "raw-turn-older-\(UUID().uuidString)"
    let rawIgnoredTurn = "raw-turn-ignored-\(UUID().uuidString)"
    let event = try lifecycleLine(
        kind: "task_started",
        turnID: rawNewerTurn,
        at: Date(timeIntervalSince1970: baseSeconds - 2)
    ) + "\n"
    try writeFile(Data(event.utf8), to: newerURL)
    try writeFile(
        Data(
            (try lifecycleLine(
                kind: "task_started",
                turnID: rawOlderTurn,
                at: Date(timeIntervalSince1970: baseSeconds - 1)
            ) + "\n").utf8
        ),
        to: olderURL
    )
    for ignoredURL in [wrongExtensionURL, wrongPrefixURL, wrongMonthURL, nestedURL] {
        try writeFile(
            Data(
                (try lifecycleLine(
                    kind: "task_started",
                    turnID: rawIgnoredTurn,
                    at: Date(timeIntervalSince1970: baseSeconds)
                ) + "\n").utf8
            ),
            to: ignoredURL
        )
    }

    try fileManager.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: baseSeconds - 100)],
        ofItemAtPath: olderURL.path
    )
    try fileManager.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: baseSeconds - 10)],
        ofItemAtPath: newerURL.path
    )

    let collector = AgentMonitorCodexCollector(
        configuration: defaultConfiguration(
            for: fixture,
            maxRecentFiles: 1,
            runningStaleInterval: 3600
        ),
        now: { clock.current }
    )

    let newerJSON = try XCTUnwrap(collector.poll(), "newest file snapshot")
    let newerSnapshot = try snapshotObject(newerJSON)
    let newerRecords = try validateSnapshot(
        newerSnapshot,
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(newerRecords.count, 1, "recent-file-limited record count")
    try checkEqual(
        try uint64Value(newerRecords[0]["updated_at_ms"], "newer updated_at_ms"),
        UInt64((baseSeconds - 2) * 1000),
        "newest file should be selected"
    )
    let firstWatermark = try uint64Value(newerSnapshot["watermark"], "selection watermark")
    try verifyPrivacy(
        newerJSON,
        tokens: [
            rawNewerTurn,
            rawOlderTurn,
            rawIgnoredTurn,
            newerURL.lastPathComponent,
            olderURL.lastPathComponent,
            nestedURL.path
        ]
    )

    try fileManager.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: baseSeconds + 10)],
        ofItemAtPath: olderURL.path
    )
    let olderJSON = try XCTUnwrap(collector.poll(), "changed recent file snapshot")
    let olderSnapshot = try snapshotObject(olderJSON)
    let olderRecords = try validateSnapshot(
        olderSnapshot,
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(olderRecords.count, 1, "selection change record count")
    try checkEqual(
        try uint64Value(olderRecords[0]["updated_at_ms"], "older updated_at_ms"),
        UInt64((baseSeconds - 1) * 1000),
        "newly modified older file should become selected"
    )
    let secondWatermark = try uint64Value(olderSnapshot["watermark"], "changed selection watermark")
    try check(secondWatermark > firstWatermark, "watermark must increase on selection change")
    try verifyPrivacy(olderJSON, tokens: [rawNewerTurn, rawOlderTurn, rawIgnoredTurn])
}

private func executeMetadataSQL(_ statements: [String], at url: URL) throws {
    var database: OpaquePointer?
    guard sqlite3_open_v2(
        url.path,
        &database,
        SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
        nil
    ) == SQLITE_OK, let database else {
        if let database {
            sqlite3_close(database)
        }
        throw TestFailure(description: "could not open metadata fixture database")
    }
    defer {
        sqlite3_close(database)
    }
    for sql in statements {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
            throw TestFailure(description: "metadata fixture SQL failed")
        }
    }
}

private func sqlQuoted(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
}

private func testSafeMetadataEnrichmentGatingAndFallback() throws {
    let fixture = try makeFixture(label: "metadata")
    defer { removeFixture(fixture) }

    let baseSeconds: TimeInterval = 1_800_000_000
    let clock = MutableClock(seconds: baseSeconds)
    let rawTurn = "raw-metadata-turn-\(UUID().uuidString)"
    let startLine = try lifecycleLine(
        kind: "task_started",
        turnID: rawTurn,
        at: Date(timeIntervalSince1970: baseSeconds - 2)
    )
    try writeFile(Data((startLine + "\n").utf8), to: fixture.fileURL)

    let databaseURL = fixture.baseURL.appendingPathComponent("state_5.sqlite")
    try executeMetadataSQL(
        [
            "CREATE TABLE projects (id TEXT PRIMARY KEY, name TEXT NOT NULL)",
            "CREATE TABLE project_roots (project_id TEXT NOT NULL, path TEXT NOT NULL)",
            "CREATE TABLE threads (id TEXT, name TEXT, title TEXT, cwd TEXT, rollout_path TEXT)",
            "INSERT INTO projects VALUES ('project-1', 'OpenUU')",
            "INSERT INTO project_roots VALUES ('project-1', '/Users/example/projects/openuu')",
            """
            INSERT INTO threads VALUES (
                'thread-1',
                '修复审批面板',
                '不应优先的标题',
                '/Users/example/projects/openuu/apps/macos',
                \(sqlQuoted(fixture.fileURL.path))
            )
            """,
        ],
        at: databaseURL
    )
    let metadataStore = AgentMonitorCodexMetadataStore(databaseURL: databaseURL)
    let collector = AgentMonitorCodexCollector(
        configuration: defaultConfiguration(
            for: fixture,
            metadataStore: metadataStore,
            metadataRefreshInterval: 0
        ),
        now: { clock.current }
    )

    let legacyJSON = try XCTUnwrap(collector.poll(), "legacy snapshot without metadata")
    let legacySnapshot = try snapshotObject(legacyJSON)
    let legacyRecords = try validateSnapshot(
        legacySnapshot,
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(legacyRecords.count, 1, "legacy record count")
    try check(legacyRecords[0]["project_label"] == nil, "metadata labels must be omitted by default")
    try check(legacyRecords[0]["task_label"] == nil, "metadata labels must be omitted by default")

    let metadataJSON = try XCTUnwrap(
        collector.poll(includeMetadata: true),
        "metadata snapshot when explicitly enabled"
    )
    let metadataSnapshot = try snapshotObject(metadataJSON)
    guard let metadataRecords = metadataSnapshot["records"] as? [[String: Any]] else {
        throw TestFailure(description: "metadata snapshot records are missing")
    }
    try checkEqual(metadataRecords.count, 1, "metadata record count")
    try checkEqual(
        Set(metadataRecords[0].keys),
        expectedRecordKeys.union(["project_label", "task_label"]),
        "metadata record keys"
    )
    try checkEqual(metadataRecords[0]["project_label"] as? String, "OpenUU", "project label")
    try checkEqual(metadataRecords[0]["task_label"] as? String, "修复审批面板", "task label")
    try verifyPrivacy(
        metadataJSON,
        tokens: [
            "/Users/example",
            "不应优先的标题",
            fixture.rawUUID,
            rawTurn,
        ]
    )
    try check(collector.poll(includeMetadata: true) == nil, "stable metadata snapshot is idempotent")

    try executeMetadataSQL(
        ["UPDATE threads SET name = '新任务名' WHERE id = 'thread-1'"],
        at: databaseURL
    )
    let updatedJSON = try XCTUnwrap(
        collector.poll(includeMetadata: true),
        "updated metadata snapshot"
    )
    let updatedSnapshot = try snapshotObject(updatedJSON)
    guard let updatedRecords = updatedSnapshot["records"] as? [[String: Any]] else {
        throw TestFailure(description: "updated metadata snapshot records are missing")
    }
    try checkEqual(updatedRecords[0]["task_label"] as? String, "新任务名", "refreshed task label")

    let gatedJSON = try XCTUnwrap(
        collector.poll(includeMetadata: false),
        "turning metadata off must publish alias-only snapshot"
    )
    let gatedSnapshot = try snapshotObject(gatedJSON)
    guard let gatedRecords = gatedSnapshot["records"] as? [[String: Any]] else {
        throw TestFailure(description: "gated snapshot records are missing")
    }
    try checkEqual(Set(gatedRecords[0].keys), expectedRecordKeys, "gated record keys")
    try check(gatedRecords[0]["project_label"] == nil, "project label must be removed when gated off")
    try check(gatedRecords[0]["task_label"] == nil, "task label must be removed when gated off")
}

private func testExcludesGuardianReviewAndSubagentSessionsWithoutStarvingUserQuota() throws {
    let fixture = try makeFixture(label: "guardian-filter")
    defer { removeFixture(fixture) }

    let baseSeconds: TimeInterval = 1_800_000_900
    let clock = MutableClock(seconds: baseSeconds)
    let dateDirectory = fixture.fileURL.deletingLastPathComponent()
    let fileManager = FileManager.default

    let userURL = fixture.fileURL
    let guardianURL = dateDirectory.appendingPathComponent(
        "rollout-2026-12-28T01-10-41-\(UUID().uuidString.lowercased()).jsonl"
    )
    let subagentURL = dateDirectory.appendingPathComponent(
        "rollout-2026-12-28T01-10-42-\(UUID().uuidString.lowercased()).jsonl"
    )
    let oversizedGuardianURL = dateDirectory.appendingPathComponent(
        "rollout-2026-12-28T01-10-43-\(UUID().uuidString.lowercased()).jsonl"
    )

    let padding = String(repeating: "x", count: 12_000)
    let userMeta = """
    {"timestamp":"2026-12-28T01:10:10.000Z","type":"session_meta","payload":{"id":"user-1","source":"vscode","thread_source":"user","base_instructions":"\(padding)"}}
    """
    let guardianMeta = """
    {"timestamp":"2026-12-28T01:10:41.000Z","type":"session_meta","payload":{"id":"guardian-1","parent_thread_id":"user-1","source":{"subagent":{"other":"guardian"}},"thread_source":"guardian_review","base_instructions":"\(padding)"}}
    """
    let subagentMeta = """
    {"timestamp":"2026-12-28T01:10:42.000Z","type":"session_meta","payload":{"id":"sub-1","parent_thread_id":"user-1","source":{"subagent":{"thread_spawn":{"parent_thread_id":"user-1","depth":1}}},"thread_source":"subagent","base_instructions":"\(padding)"}}
    """
    let oversizedGuardianMeta = """
    {"timestamp":"2026-12-28T01:10:43.000Z","type":"session_meta","payload":{"id":"guardian-big","parent_thread_id":"user-1","source":{"subagent":{"other":"guardian"}},"thread_source":"guardian_review","base_instructions":"\(String(repeating: "z", count: 6000))"}}
    """

    let userTurn = try lifecycleLine(
        kind: "task_started",
        turnID: "user-turn-1",
        at: Date(timeIntervalSince1970: baseSeconds - 30)
    )
    let guardianStart = try lifecycleLine(
        kind: "task_started",
        turnID: "guardian-turn-1",
        at: Date(timeIntervalSince1970: baseSeconds - 4)
    )
    let guardianComplete = try lifecycleLine(
        kind: "task_complete",
        turnID: "guardian-turn-1",
        at: Date(timeIntervalSince1970: baseSeconds - 2)
    )
    let subagentComplete = try lifecycleLine(
        kind: "task_complete",
        turnID: "sub-turn-1",
        at: Date(timeIntervalSince1970: baseSeconds - 1)
    )

    try writeFile(Data((userMeta + "\n" + userTurn + "\n").utf8), to: userURL)
    try writeFile(Data((guardianMeta + "\n" + guardianStart + "\n" + guardianComplete + "\n").utf8), to: guardianURL)
    try writeFile(Data((subagentMeta + "\n" + subagentComplete + "\n").utf8), to: subagentURL)
    try writeFile(Data((oversizedGuardianMeta + "\n" + guardianComplete + "\n").utf8), to: oversizedGuardianURL)

    // Make all three internal/subagent files NEWER than the user file.
    try fileManager.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: baseSeconds - 60)],
        ofItemAtPath: userURL.path
    )
    try fileManager.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: baseSeconds - 3)],
        ofItemAtPath: guardianURL.path
    )
    try fileManager.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: baseSeconds - 2)],
        ofItemAtPath: subagentURL.path
    )
    try fileManager.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: baseSeconds - 1)],
        ofItemAtPath: oversizedGuardianURL.path
    )

    // maxRecentFiles=1 verifies newer guardian/subagent files do NOT starve user sessions.
    let collector = AgentMonitorCodexCollector(
        configuration: defaultConfiguration(
            for: fixture,
            maxRecentFiles: 1,
            runningStaleInterval: 3600,
            maxLineBytes: 4096
        ),
        now: { clock.current }
    )

    let json = try XCTUnwrap(collector.poll(), "filtered snapshot")
    let snapshot = try snapshotObject(json)
    let records = try validateSnapshot(
        snapshot,
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(records.count, 1, "only the user session must be projected")
    try checkEqual(records[0]["phase"] as? String, "running", "user session phase preserved")
    try checkEqual(
        try uint64Value(records[0]["updated_at_ms"], "user updated_at_ms"),
        UInt64((baseSeconds - 30) * 1000),
        "projected record must belong to the user session, not guardian/subagent"
    )

    // Defense-in-depth: even a rollout file without session_meta must be excluded if state_5.sqlite marks it guardian_review.
    let noMetaGuardianURL = dateDirectory.appendingPathComponent(
        "rollout-2026-12-28T01-10-44-\(UUID().uuidString.lowercased()).jsonl"
    )
    try writeFile(Data((guardianComplete + "\n").utf8), to: noMetaGuardianURL)
    try fileManager.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: baseSeconds)],
        ofItemAtPath: noMetaGuardianURL.path
    )
    let databaseURL = fixture.baseURL.appendingPathComponent("state_5.sqlite")
    try executeMetadataSQL(
        [
            "CREATE TABLE projects (id TEXT PRIMARY KEY, name TEXT NOT NULL)",
            "CREATE TABLE project_roots (project_id TEXT NOT NULL, path TEXT NOT NULL)",
            "CREATE TABLE threads (id TEXT, name TEXT, title TEXT, cwd TEXT, rollout_path TEXT, thread_source TEXT, source TEXT)",
            """
            INSERT INTO threads VALUES (
                'guardian-no-meta',
                'Guardian review',
                'Guardian review',
                '/Users/example/projects/auto-camera',
                \(sqlQuoted(noMetaGuardianURL.path)),
                'guardian_review',
                '{"subagent":{"other":"guardian"}}'
            )
            """,
        ],
        at: databaseURL
    )
    let metadataStore = AgentMonitorCodexMetadataStore(databaseURL: databaseURL)
    let fallbackCollector = AgentMonitorCodexCollector(
        configuration: defaultConfiguration(
            for: fixture,
            maxRecentFiles: 2,
            runningStaleInterval: 3600,
            metadataStore: metadataStore,
            metadataRefreshInterval: 0
        ),
        now: { clock.current }
    )
    let fallbackJSON = try XCTUnwrap(fallbackCollector.poll(includeMetadata: true), "fallback filtered snapshot")
    let fallbackSnapshot = try snapshotObject(fallbackJSON)
    guard let fallbackRecords = fallbackSnapshot["records"] as? [[String: Any]] else {
        throw TestFailure(description: "fallback records missing")
    }
    try checkEqual(fallbackRecords.count, 1, "metadata store guardian_review fallback must filter out no-meta file")
    try checkEqual(fallbackRecords[0]["phase"] as? String, "running", "only user session remains")
}

private func testLongRunningTurnProgressPreventsFalseStale() throws {
    let fixture = try makeFixture(label: "long-running-progress")
    defer { removeFixture(fixture) }

    let baseSeconds: TimeInterval = 1_800_001_000
    let clock = MutableClock(seconds: baseSeconds)
    let rawTurn = "raw-turn-long-\(UUID().uuidString)"

    try appendLine(
        try lifecycleLine(
            kind: "task_started",
            turnID: rawTurn,
            at: Date(timeIntervalSince1970: baseSeconds)
        ),
        to: fixture.fileURL
    )

    let collector = AgentMonitorCodexCollector(
        configuration: defaultConfiguration(
            for: fixture,
            terminalRetention: 3600,
            runningStaleInterval: 1800
        ),
        now: { clock.current }
    )

    let initialJSON = try XCTUnwrap(collector.poll(), "initial running snapshot")
    let initialRecords = try validateSnapshot(
        try snapshotObject(initialJSON),
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(initialRecords[0]["phase"] as? String, "running", "initial phase")

    // Advance 58 minutes (> 30 min runningStaleInterval) while non-lifecycle token_count events keep arriving.
    clock.advance(seconds: 58 * 60)
    let tokenCountLine = try jsonLine([
        "timestamp": iso8601String(Date(timeIntervalSince1970: baseSeconds + 58 * 60 - 6)),
        "type": "event_msg",
        "payload": [
            "type": "token_count",
            "info": ["total_tokens": 12345]
        ]
    ])
    try appendLine(tokenCountLine, to: fixture.fileURL)

    let activeJSON = try XCTUnwrap(collector.poll(), "active progress heartbeat snapshot")
    let activeRecords = try validateSnapshot(
        try snapshotObject(activeJSON),
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(activeRecords.count, 1, "active record count")
    try checkEqual(activeRecords[0]["phase"] as? String, "running", "long-running turn with activity must stay running")
    try checkEqual(activeRecords[0]["stale"] as? Bool, false, "long-running turn with activity must not be stale")
    let progressedAt = try uint64Value(activeRecords[0]["last_progress_at_ms"], "progressed last_progress_at_ms")
    try check(
        progressedAt >= UInt64((baseSeconds + 57 * 60) * 1000),
        "last_progress_at_ms must advance beyond original task_started time"
    )

    // Now stop writing any events for > 30 minutes: task must genuinely transition to stopped_unconfirmed.
    clock.advance(seconds: 31 * 60)
    let staleJSON = try XCTUnwrap(collector.poll(), "stale transition after silence")
    let staleRecords = try validateSnapshot(
        try snapshotObject(staleJSON),
        expectedStatus: "ok",
        expectedNowMs: milliseconds(clock.current)
    )
    try checkEqual(staleRecords[0]["phase"] as? String, "stopped_unconfirmed", "truly silent turn must become stopped_unconfirmed")
    try checkEqual(staleRecords[0]["stale"] as? Bool, true, "truly silent turn must be stale")
}

@main
private struct AgentMonitorCodexCollectorTestMain {
    static func main() {
        let tests: [(String, () throws -> Void)] = [
            ("initial snapshot shape, privacy, and idempotence", testInitialSnapshotShapePrivacyAndIdempotence),
            ("completion, abort, and multi-turn isolation", testCompletionAbortAndMultipleTurns),
            ("partial, oversized, and truncated lines", testPartialOversizedAndTruncatedLines),
            ("oversized lifecycle line degrades source", testOversizedLifecycleLineDegradesSource),
            ("oversized non-lifecycle event_msg stays healthy", testOversizedNonLifecycleEventMessageRemainsHealthy),
            ("stale transition, forced snapshot, and late completion", testStaleTransitionForcedSnapshotAndLateCompletion),
            ("degraded directory and recovery", testDegradedMissingDirectoryAndRecovery),
            ("terminal retention and 64-record cap", testTerminalRetentionAndRecordCap),
            ("recent-file selection and path shape", testRecentFileSelectionAndPathShape),
            ("safe metadata enrichment gating and refresh", testSafeMetadataEnrichmentGatingAndFallback),
            ("excludes guardian_review and subagent sessions without starving user quota", testExcludesGuardianReviewAndSubagentSessionsWithoutStarvingUserQuota),
            ("long-running turn progress prevents false stale", testLongRunningTurnProgressPreventsFalseStale),
        ]

        var passed = 0
        var failed = 0

        for (name, test) in tests {
            do {
                try test()
                passed += 1
                print("PASS: \(name)")
            } catch {
                failed += 1
                print("FAIL: \(name): \(error)")
            }
        }

        print("SUMMARY: \(passed) passed, \(failed) failed")
        if failed > 0 {
            exit(1)
        }
    }
}
