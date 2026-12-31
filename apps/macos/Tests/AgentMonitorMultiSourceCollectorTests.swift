import Foundation

private struct CollectorTestFailure: Error, CustomStringConvertible {
    let description: String
}

private final class CollectorTestAssertions {
    private(set) var count = 0

    func require(
        _ condition: @autoclosure () -> Bool,
        _ message: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        count += 1
        if !condition() {
            throw CollectorTestFailure(
                description: "\(file):\(line): \(message)"
            )
        }
    }

    func equal<T: Equatable>(
        _ actual: T,
        _ expected: T,
        _ message: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        count += 1
        if actual != expected {
            throw CollectorTestFailure(
                description: "\(file):\(line): \(message): expected \(expected), got \(actual)"
            )
        }
    }
}

private final class CollectorTestClock {
    var nowMs: UInt64

    init(_ nowMs: UInt64) {
        self.nowMs = nowMs
    }

    var date: Date {
        Date(timeIntervalSince1970: Double(nowMs) / 1_000)
    }
}

private struct FixtureSourceAdapter: AgentMonitorReadOnlySourceAdapter {
    let source: AgentMonitorSource
    let output: AgentMonitorAdapterOutput

    func collect(
        context: AgentMonitorAdapterContext
    ) -> AgentMonitorAdapterOutput {
        output
    }
}

private struct CollectorSnapshotDTO: Decodable {
    let sources: [CollectorSourceDTO]
    let records: [CollectorRecordDTO]
}

private struct CollectorSourceDTO: Decodable {
    let source: String
    let status: String
    let hostVersion: String
    let coverage: String
    let confidence: String

    enum CodingKeys: String, CodingKey {
        case source
        case status
        case hostVersion = "host_version"
        case coverage
        case confidence
    }
}

private struct CollectorRecordDTO: Decodable {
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

private struct CollectorRecordIdentity {
    let taskID: String
    let canonicalSessionID: String
    let turnID: String
    let projectAlias: String
    let sessionAlias: String
    let projectLabel: String?
    let taskLabel: String?

    init(_ record: CollectorRecordDTO) {
        self.taskID = record.taskID
        self.canonicalSessionID = record.canonicalSessionID
        self.turnID = record.turnID
        self.projectAlias = record.projectAlias
        self.sessionAlias = record.sessionAlias
        self.projectLabel = record.projectLabel
        self.taskLabel = record.taskLabel
    }
}

private func withCollectorTemporaryDirectory(
    _ label: String,
    _ body: (URL) throws -> Void
) throws {
    let root = URL(
        fileURLWithPath: "/private/tmp/openuu-r11-multisource-\(label)-\(UUID().uuidString)",
        isDirectory: true
    )
    try FileManager.default.createDirectory(
        at: root,
        withIntermediateDirectories: true
    )
    defer {
        try? FileManager.default.removeItem(at: root)
    }
    try body(root)
}

private func makeFixtureCollector(
    root: URL,
    clock: CollectorTestClock,
    adapter: any AgentMonitorReadOnlySourceAdapter
) throws -> AgentMonitorMultiSourceCollector {
    let sessionsDirectory = root.appendingPathComponent(
        "empty-codex-sessions",
        isDirectory: true
    )
    try FileManager.default.createDirectory(
        at: sessionsDirectory,
        withIntermediateDirectories: true
    )
    let streamID = "collector-fixture-\(UUID().uuidString.lowercased())"
    return AgentMonitorMultiSourceCollector(
        streamID: streamID,
        hostAlias: "Collector Fixture Host",
        codexConfiguration: AgentMonitorCodexCollectorConfiguration(
            sessionsDirectory: sessionsDirectory,
            hostAlias: "Collector Fixture Host",
            streamID: streamID
        ),
        adapters: [adapter],
        now: { clock.date }
    )
}

@discardableResult
private func pollFixtureSnapshot(
    collector: AgentMonitorMultiSourceCollector,
    hookEvents: [AgentMonitorHookEvent]
) throws -> CollectorSnapshotDTO {
    collector.requestForcedSnapshot()
    guard let json = collector.poll(
        includeMetadata: true,
        allowToolDisplayTitles: false,
        hideSessionTitles: false,
        hookEvents: hookEvents
    ) else {
        throw CollectorTestFailure(
            description: "forced collector poll returned no snapshot"
        )
    }
    guard let data = json.data(using: .utf8) else {
        throw CollectorTestFailure(
            description: "snapshot JSON could not be UTF-8 encoded"
        )
    }
    do {
        return try JSONDecoder().decode(
            CollectorSnapshotDTO.self,
            from: data
        )
    } catch {
        throw CollectorTestFailure(
            description: "snapshot JSON decode failed: \(error)"
        )
    }
}

private func fixtureRecord(
    _ snapshot: CollectorSnapshotDTO,
    source: AgentMonitorSource,
    canonicalSessionID: String,
    assertions: CollectorTestAssertions
) throws -> CollectorRecordDTO {
    let matches = snapshot.records.filter {
        $0.source == source.rawValue
            && $0.canonicalSessionID == canonicalSessionID
    }
    try assertions.equal(
        matches.count,
        1,
        "\(source.rawValue) \(canonicalSessionID) record count"
    )
    guard let record = matches.first else {
        throw CollectorTestFailure(
            description: "missing record for \(source.rawValue) / \(canonicalSessionID)"
        )
    }
    return record
}

private func fixtureSource(
    _ snapshot: CollectorSnapshotDTO,
    source: AgentMonitorSource,
    assertions: CollectorTestAssertions
) throws -> CollectorSourceDTO {
    let matches = snapshot.sources.filter {
        $0.source == source.rawValue
    }
    try assertions.equal(
        matches.count,
        1,
        "\(source.rawValue) source health count"
    )
    guard let health = matches.first else {
        throw CollectorTestFailure(
            description: "missing source health for \(source.rawValue)"
        )
    }
    return health
}

private func assertIdentity(
    _ record: CollectorRecordDTO,
    equals expected: CollectorRecordIdentity,
    scope: String,
    assertions: CollectorTestAssertions
) throws {
    try assertions.equal(
        record.taskID,
        expected.taskID,
        "\(scope): taskID"
    )
    try assertions.equal(
        record.canonicalSessionID,
        expected.canonicalSessionID,
        "\(scope): canonicalSessionID"
    )
    try assertions.equal(
        record.turnID,
        expected.turnID,
        "\(scope): turnID"
    )
    try assertions.equal(
        record.projectAlias,
        expected.projectAlias,
        "\(scope): projectAlias"
    )
    try assertions.equal(
        record.sessionAlias,
        expected.sessionAlias,
        "\(scope): sessionAlias"
    )
    try assertions.equal(
        record.projectLabel,
        expected.projectLabel,
        "\(scope): projectLabel"
    )
    try assertions.equal(
        record.taskLabel,
        expected.taskLabel,
        "\(scope): taskLabel"
    )
}

private func fixtureHookEvent(
    source: AgentMonitorSource,
    event: String,
    canonicalSessionID: String,
    turnKey: String,
    projectLabel: String?,
    observedAtMs: UInt64
) -> AgentMonitorHookEvent {
    AgentMonitorHookEvent(
        source: source.rawValue,
        event: event,
        canonicalSessionID: canonicalSessionID,
        turnKey: turnKey,
        projectLabel: projectLabel,
        status: nil,
        reason: nil,
        notificationType: nil,
        taskKind: nil,
        observedAtMs: observedAtMs
    )
}

private func testHookOverrideStalenessClearAndExpiryKeepIdentity(
    assertions: CollectorTestAssertions
) throws {
    try withCollectorTemporaryDirectory("override") { root in
        let startMs: UInt64 = 1_800_000_000_000
        let clock = CollectorTestClock(startMs)
        let source = AgentMonitorSource.zcode
        let localRecord = AgentMonitorAdapterRecord(
            source: source,
            hostAlias: "Local Fixture Host",
            sessionRawID: "local-session-alpha",
            turnRawID: "local-turn-alpha",
            projectIdentity: "/private/tmp/stable-project",
            projectLabel: "Stable Project",
            taskLabel: "Stable Task",
            phase: "loaded",
            confidence: "reported",
            coverage: "Local fixture metadata (read-only)",
            updatedAtMs: startMs - 5_000,
            lastProgressAtMs: startMs - 5_000,
            nowMs: startMs
        )
        let adapter = FixtureSourceAdapter(
            source: source,
            output: AgentMonitorAdapterOutput(
                health: AgentMonitorAdapterHealth(
                    source: source,
                    status: "ok",
                    hostVersion: "Fixture Local 1.0",
                    coverage: "Local fixture metadata (read-only)",
                    confidence: "reported",
                    observedAtMs: startMs,
                    detail: "static fake adapter"
                ),
                records: [localRecord]
            )
        )
        let collector = try makeFixtureCollector(
            root: root,
            clock: clock,
            adapter: adapter
        )

        let localSnapshot = try pollFixtureSnapshot(
            collector: collector,
            hookEvents: []
        )
        try assertions.equal(
            localSnapshot.records.count,
            1,
            "local snapshot record count"
        )
        let initial = try fixtureRecord(
            localSnapshot,
            source: source,
            canonicalSessionID: localRecord.canonicalSessionID,
            assertions: assertions
        )
        let identity = CollectorRecordIdentity(initial)
        try assertions.equal(
            identity.taskID,
            localRecord.taskID,
            "baseline taskID comes from local adapter"
        )
        try assertions.equal(
            identity.turnID,
            localRecord.turnID,
            "baseline turnID comes from local adapter"
        )
        try assertions.equal(
            identity.projectAlias,
            localRecord.projectAlias,
            "baseline projectAlias comes from local adapter"
        )
        try assertions.equal(
            initial.phase,
            "loaded",
            "baseline local phase"
        )
        try assertions.equal(
            initial.coverage,
            "Local fixture metadata (read-only)",
            "baseline local coverage"
        )
        try assertions.equal(
            initial.projectLabel,
            "Stable Project",
            "baseline project label"
        )
        try assertions.equal(
            initial.taskLabel,
            "Stable Task",
            "baseline task label"
        )
        let localHealth = try fixtureSource(
            localSnapshot,
            source: source,
            assertions: assertions
        )
        try assertions.equal(
            localHealth.coverage,
            "Local fixture metadata (read-only)",
            "baseline local source coverage"
        )

        let userPrompt = fixtureHookEvent(
            source: source,
            event: "UserPromptSubmit",
            canonicalSessionID: localRecord.canonicalSessionID,
            turnKey: localRecord.turnID,
            projectLabel: "Hook Label Must Not Replace Metadata",
            observedAtMs: startMs - 1_000
        )
        clock.nowMs = startMs + 2_000
        let promptSnapshot = try pollFixtureSnapshot(
            collector: collector,
            hookEvents: [userPrompt]
        )
        try assertions.equal(
            promptSnapshot.records.count,
            1,
            "UserPromptSubmit replaces rather than duplicates local record"
        )
        let promptRecord = try fixtureRecord(
            promptSnapshot,
            source: source,
            canonicalSessionID: localRecord.canonicalSessionID,
            assertions: assertions
        )
        try assertIdentity(
            promptRecord,
            equals: identity,
            scope: "UserPromptSubmit override",
            assertions: assertions
        )
        try assertions.equal(
            promptRecord.phase,
            "running",
            "UserPromptSubmit phase"
        )
        try assertions.equal(
            promptRecord.waitReason,
            "unspecified",
            "UserPromptSubmit wait reason"
        )
        try assertions.equal(
            promptRecord.coverage,
            "Hook events (read-only)",
            "UserPromptSubmit hook coverage"
        )
        let promptHealth = try fixtureSource(
            promptSnapshot,
            source: source,
            assertions: assertions
        )
        try assertions.equal(
            promptHealth.coverage,
            "Hook events and local metadata (read-only)",
            "UserPromptSubmit source coverage"
        )
        try assertions.equal(
            promptHealth.status,
            "ok",
            "UserPromptSubmit source status"
        )

        let permissionRequest = fixtureHookEvent(
            source: source,
            event: "PermissionRequest",
            canonicalSessionID: localRecord.canonicalSessionID,
            turnKey: localRecord.turnID,
            projectLabel: "Another Hook Label",
            observedAtMs: startMs + 3_000
        )
        clock.nowMs = startMs + 4_000
        let permissionSnapshot = try pollFixtureSnapshot(
            collector: collector,
            hookEvents: [userPrompt, permissionRequest]
        )
        try assertions.equal(
            permissionSnapshot.records.count,
            1,
            "PermissionRequest replaces rather than duplicates record"
        )
        let permissionRecord = try fixtureRecord(
            permissionSnapshot,
            source: source,
            canonicalSessionID: localRecord.canonicalSessionID,
            assertions: assertions
        )
        try assertIdentity(
            permissionRecord,
            equals: identity,
            scope: "PermissionRequest override",
            assertions: assertions
        )
        try assertions.equal(
            permissionRecord.phase,
            "waiting_approval",
            "PermissionRequest phase"
        )
        try assertions.equal(
            permissionRecord.waitReason,
            "approval",
            "PermissionRequest wait reason"
        )
        try assertions.equal(
            permissionRecord.actionable,
            false,
            "hook record remains non-actionable"
        )
        try assertions.equal(
            permissionRecord.stale,
            false,
            "fresh PermissionRequest not stale"
        )

        clock.nowMs = permissionRequest.observedAtMs + 600_001
        let staleSnapshot = try pollFixtureSnapshot(
            collector: collector,
            hookEvents: [userPrompt, permissionRequest]
        )
        let staleRecord = try fixtureRecord(
            staleSnapshot,
            source: source,
            canonicalSessionID: localRecord.canonicalSessionID,
            assertions: assertions
        )
        try assertIdentity(
            staleRecord,
            equals: identity,
            scope: "stale hook override",
            assertions: assertions
        )
        try assertions.equal(
            staleRecord.phase,
            "stopped_unconfirmed",
            "stale hook degrades conservatively"
        )
        try assertions.equal(
            staleRecord.stale,
            true,
            "stale hook flag"
        )
        try assertions.equal(
            staleRecord.confidence,
            "inferred",
            "stale hook confidence"
        )

        let clearedSnapshot = try pollFixtureSnapshot(
            collector: collector,
            hookEvents: []
        )
        try assertions.equal(
            clearedSnapshot.records.count,
            1,
            "cleared hook exposes local record"
        )
        let clearedRecord = try fixtureRecord(
            clearedSnapshot,
            source: source,
            canonicalSessionID: localRecord.canonicalSessionID,
            assertions: assertions
        )
        try assertIdentity(
            clearedRecord,
            equals: identity,
            scope: "cleared hook fallback",
            assertions: assertions
        )
        try assertions.equal(
            clearedRecord.phase,
            "loaded",
            "cleared hook returns to local phase"
        )
        try assertions.equal(
            clearedRecord.coverage,
            "Local fixture metadata (read-only)",
            "cleared hook returns to local coverage"
        )
        try assertions.equal(
            clearedRecord.stale,
            false,
            "cleared hook returns to local stale flag"
        )
        let clearedHealth = try fixtureSource(
            clearedSnapshot,
            source: source,
            assertions: assertions
        )
        try assertions.equal(
            clearedHealth.coverage,
            "Local fixture metadata (read-only)",
            "cleared hook returns to local source coverage"
        )

        clock.nowMs = permissionRequest.observedAtMs + 3_600_001
        let expiredSnapshot = try pollFixtureSnapshot(
            collector: collector,
            hookEvents: [userPrompt, permissionRequest]
        )
        try assertions.equal(
            expiredSnapshot.records.count,
            1,
            "expired hook exposes local record"
        )
        let expiredRecord = try fixtureRecord(
            expiredSnapshot,
            source: source,
            canonicalSessionID: localRecord.canonicalSessionID,
            assertions: assertions
        )
        try assertIdentity(
            expiredRecord,
            equals: identity,
            scope: "expired hook fallback",
            assertions: assertions
        )
        try assertions.equal(
            expiredRecord.phase,
            "loaded",
            "expired hook returns to local phase"
        )
        try assertions.equal(
            expiredRecord.coverage,
            "Local fixture metadata (read-only)",
            "expired hook returns to local coverage"
        )
    }
}

private func testHookWithoutMetadataProjectLabelPresentAndMissing(
    assertions: CollectorTestAssertions
) throws {
    try withCollectorTemporaryDirectory("no-metadata") { root in
        let startMs: UInt64 = 1_800_100_000_000
        let clock = CollectorTestClock(startMs)
        let source = AgentMonitorSource.zcode
        let adapter = FixtureSourceAdapter(
            source: source,
            output: AgentMonitorAdapterOutput(
                health: AgentMonitorAdapterHealth(
                    source: source,
                    status: "degraded",
                    hostVersion: "Fixture Empty 1.0",
                    coverage: "No metadata fixture (read-only)",
                    confidence: "reported",
                    observedAtMs: startMs,
                    detail: "intentionally empty metadata"
                ),
                records: []
            )
        )
        let collector = try makeFixtureCollector(
            root: root,
            clock: clock,
            adapter: adapter
        )

        let presentSessionID = "session:"
            + AgentMonitorAdapterSanitizer.hexDigest(
                "\(source.rawValue)|present-raw-session",
                prefix: 24
            )
        let missingSessionID = "session:"
            + AgentMonitorAdapterSanitizer.hexDigest(
                "\(source.rawValue)|missing-raw-session",
                prefix: 24
            )
        let presentTurnID = "turn:"
            + AgentMonitorAdapterSanitizer.hexDigest(
                "\(source.rawValue)|present-raw-session|present-raw-turn",
                prefix: 24
            )
        let missingTurnID = "turn:"
            + AgentMonitorAdapterSanitizer.hexDigest(
                "\(source.rawValue)|missing-raw-session|missing-raw-turn",
                prefix: 24
            )
        let presentLabel = "Present Hook Project"
        let presentAlias = "\(source.displayName) 项目 #"
            + AgentMonitorAdapterSanitizer.shortDigest(
                presentLabel,
                prefix: 8
            )
        let missingAlias = "\(source.displayName) 项目 #"
            + AgentMonitorAdapterSanitizer.shortDigest(
                missingSessionID,
                prefix: 8
            )
        let presentTaskID = "task:"
            + AgentMonitorAdapterSanitizer.hexDigest(
                "\(source.rawValue)|\(presentSessionID)|\(presentTurnID)",
                prefix: 32
            )
        let missingTaskID = "task:"
            + AgentMonitorAdapterSanitizer.hexDigest(
                "\(source.rawValue)|\(missingSessionID)|\(missingTurnID)",
                prefix: 32
            )

        let presentPrompt = fixtureHookEvent(
            source: source,
            event: "UserPromptSubmit",
            canonicalSessionID: presentSessionID,
            turnKey: presentTurnID,
            projectLabel: presentLabel,
            observedAtMs: startMs - 1_000
        )
        let missingPrompt = fixtureHookEvent(
            source: source,
            event: "UserPromptSubmit",
            canonicalSessionID: missingSessionID,
            turnKey: missingTurnID,
            projectLabel: nil,
            observedAtMs: startMs - 1_000
        )
        let promptSnapshot = try pollFixtureSnapshot(
            collector: collector,
            hookEvents: [presentPrompt, missingPrompt]
        )
        try assertions.equal(
            promptSnapshot.records.count,
            2,
            "metadata-free prompt snapshot record count"
        )
        let presentPromptRecord = try fixtureRecord(
            promptSnapshot,
            source: source,
            canonicalSessionID: presentSessionID,
            assertions: assertions
        )
        let missingPromptRecord = try fixtureRecord(
            promptSnapshot,
            source: source,
            canonicalSessionID: missingSessionID,
            assertions: assertions
        )

        try assertions.equal(
            presentPromptRecord.projectLabel,
            presentLabel,
            "present projectLabel reaches wire"
        )
        try assertions.equal(
            presentPromptRecord.taskLabel,
            nil,
            "metadata-free taskLabel absent with projectLabel"
        )
        try assertions.equal(
            presentPromptRecord.projectAlias,
            presentAlias,
            "present projectLabel drives projectAlias fallback"
        )
        try assertions.equal(
            presentPromptRecord.taskID,
            presentTaskID,
            "metadata-free present taskID"
        )
        try assertions.equal(
            presentPromptRecord.turnID,
            presentTurnID,
            "metadata-free present turnID"
        )
        try assertions.equal(
            presentPromptRecord.canonicalSessionID,
            presentSessionID,
            "metadata-free present canonical session"
        )
        try assertions.equal(
            presentPromptRecord.phase,
            "running",
            "metadata-free present phase"
        )

        try assertions.equal(
            missingPromptRecord.projectLabel,
            nil,
            "missing projectLabel stays nil"
        )
        try assertions.equal(
            missingPromptRecord.taskLabel,
            nil,
            "metadata-free taskLabel absent without projectLabel"
        )
        try assertions.equal(
            missingPromptRecord.projectAlias,
            missingAlias,
            "missing projectLabel hashes canonical session for projectAlias"
        )
        try assertions.equal(
            missingPromptRecord.taskID,
            missingTaskID,
            "metadata-free missing taskID"
        )
        try assertions.equal(
            missingPromptRecord.turnID,
            missingTurnID,
            "metadata-free missing turnID"
        )
        try assertions.equal(
            missingPromptRecord.canonicalSessionID,
            missingSessionID,
            "metadata-free missing canonical session"
        )
        try assertions.equal(
            missingPromptRecord.phase,
            "running",
            "metadata-free missing phase"
        )
        try assertions.require(
            presentPromptRecord.projectAlias != missingPromptRecord.projectAlias,
            "present and missing labels use distinct projectAlias bases"
        )

        let presentIdentity = CollectorRecordIdentity(presentPromptRecord)
        let missingIdentity = CollectorRecordIdentity(missingPromptRecord)
        let presentPermission = fixtureHookEvent(
            source: source,
            event: "PermissionRequest",
            canonicalSessionID: presentSessionID,
            turnKey: presentTurnID,
            projectLabel: presentLabel,
            observedAtMs: startMs + 2_000
        )
        let missingPermission = fixtureHookEvent(
            source: source,
            event: "PermissionRequest",
            canonicalSessionID: missingSessionID,
            turnKey: missingTurnID,
            projectLabel: nil,
            observedAtMs: startMs + 2_000
        )
        clock.nowMs = startMs + 3_000
        let permissionSnapshot = try pollFixtureSnapshot(
            collector: collector,
            hookEvents: [
                presentPrompt,
                missingPrompt,
                presentPermission,
                missingPermission,
            ]
        )
        try assertions.equal(
            permissionSnapshot.records.count,
            2,
            "metadata-free permission snapshot record count"
        )
        let presentPermissionRecord = try fixtureRecord(
            permissionSnapshot,
            source: source,
            canonicalSessionID: presentSessionID,
            assertions: assertions
        )
        let missingPermissionRecord = try fixtureRecord(
            permissionSnapshot,
            source: source,
            canonicalSessionID: missingSessionID,
            assertions: assertions
        )
        try assertIdentity(
            presentPermissionRecord,
            equals: presentIdentity,
            scope: "no-metadata present PermissionRequest",
            assertions: assertions
        )
        try assertIdentity(
            missingPermissionRecord,
            equals: missingIdentity,
            scope: "no-metadata missing PermissionRequest",
            assertions: assertions
        )
        try assertions.equal(
            presentPermissionRecord.phase,
            "waiting_approval",
            "metadata-free present PermissionRequest phase"
        )
        try assertions.equal(
            presentPermissionRecord.waitReason,
            "approval",
            "metadata-free present PermissionRequest wait reason"
        )
        try assertions.equal(
            missingPermissionRecord.phase,
            "waiting_approval",
            "metadata-free missing PermissionRequest phase"
        )
        try assertions.equal(
            missingPermissionRecord.waitReason,
            "approval",
            "metadata-free missing PermissionRequest wait reason"
        )
        try assertions.equal(
            presentPermissionRecord.projectLabel,
            presentLabel,
            "metadata-free present label remains"
        )
        try assertions.equal(
            missingPermissionRecord.projectLabel,
            nil,
            "metadata-free missing label remains nil"
        )
    }
}

private func assertRustWireLabelValid(
    _ value: String,
    maxBytes: Int,
    field: String,
    assertions: CollectorTestAssertions
) throws {
    let permitted = Set(" _-.:·()[]#@".unicodeScalars)
    try assertions.require(!value.isEmpty, "\(field) must not be empty")
    try assertions.require(
        value.utf8.count <= maxBytes,
        "\(field) must be <= \(maxBytes) UTF-8 bytes, got \(value.utf8.count)"
    )
    for scalar in value.unicodeScalars {
        let isControl = scalar.properties.generalCategory == .control
        let isAllowed = !isControl && (
            scalar.properties.isAlphabetic
                || scalar.properties.numericType != nil
                || permitted.contains(scalar)
        )
        try assertions.require(
            isAllowed,
            "\(field) contains unsupported Rust wire scalar U+\(String(scalar.value, radix: 16)) in '\(value)'"
        )
    }
}

private func testWireLabelsStripUnsupportedCharactersAndStayWithinRustBounds(
    assertions: CollectorTestAssertions
) throws {
    try withCollectorTemporaryDirectory("wire-labels") { root in
        let clock = CollectorTestClock(1_760_000_000_000)
        let badCoverage = "Gemini.app SQLite + diagnostic log & status, extra! (read-only)"
        let longVersion = "Gemini.app+2026.12.31-build-abcdefghijklmnopqrstuvwxyz-0123456789-overflow"
        let record = AgentMonitorAdapterRecord(
            source: .gemini,
            hostAlias: "Mac mini + Host",
            sessionRawID: "wire_label_01",
            turnRawID: "turn_1",
            projectIdentity: "Gemini & Friends",
            projectLabel: "Gemini",
            taskLabel: "测试",
            phase: "running",
            confidence: "reported",
            coverage: badCoverage,
            updatedAtMs: clock.nowMs,
            lastProgressAtMs: clock.nowMs,
            nowMs: clock.nowMs
        )
        let adapter = FixtureSourceAdapter(
            source: .gemini,
            output: AgentMonitorAdapterOutput(
                health: AgentMonitorAdapterHealth(
                    source: .gemini,
                    status: "ok",
                    hostVersion: longVersion,
                    coverage: badCoverage,
                    confidence: "reported",
                    observedAtMs: clock.nowMs,
                    detail: "fixture"
                ),
                records: [record]
            )
        )
        let collector = try makeFixtureCollector(
            root: root,
            clock: clock,
            adapter: adapter
        )
        let snapshot = try pollFixtureSnapshot(
            collector: collector,
            hookEvents: []
        )
        try assertions.require(!snapshot.sources.isEmpty, "snapshot must contain sources")
        for source in snapshot.sources {
            try assertRustWireLabelValid(
                source.hostVersion,
                maxBytes: 64,
                field: "\(source.source).host_version",
                assertions: assertions
            )
            try assertRustWireLabelValid(
                source.coverage,
                maxBytes: 128,
                field: "\(source.source).coverage",
                assertions: assertions
            )
        }
        try assertions.equal(snapshot.records.count, 1, "expected 1 Gemini fixture record")
        let emitted = snapshot.records[0]
        try assertRustWireLabelValid(emitted.hostAlias, maxBytes: 128, field: "host_alias", assertions: assertions)
        try assertRustWireLabelValid(emitted.projectAlias, maxBytes: 128, field: "project_alias", assertions: assertions)
        try assertRustWireLabelValid(emitted.sessionAlias, maxBytes: 128, field: "session_alias", assertions: assertions)
        try assertRustWireLabelValid(emitted.coverage, maxBytes: 128, field: "record.coverage", assertions: assertions)
        try assertions.require(!emitted.coverage.contains("+"), "unsupported '+' must be stripped from record.coverage")
    }
}

@main
private struct AgentMonitorMultiSourceCollectorTestsMain {
    static func main() {
        let tests: [
            (
                String,
                (CollectorTestAssertions) throws -> Void
            )
        ] = [
            (
                "local override, stale, clear, and expiry keep identity",
                testHookOverrideStalenessClearAndExpiryKeepIdentity
            ),
            (
                "metadata-free projectLabel present vs missing",
                testHookWithoutMetadataProjectLabelPresentAndMissing
            ),
            (
                "wire labels strip unsupported characters and stay within Rust bounds",
                testWireLabelsStripUnsupportedCharactersAndStayWithinRustBounds
            ),
        ]
        var passed = 0
        var failed = 0
        var assertionTotal = 0
        for (name, test) in tests {
            let assertions = CollectorTestAssertions()
            do {
                try test(assertions)
                passed += 1
                assertionTotal += assertions.count
                print(
                    "PASS: \(name) (\(assertions.count) assertions)"
                )
            } catch {
                failed += 1
                print("FAIL: \(name): \(error)")
            }
        }
        print(
            "AgentMonitorMultiSourceCollectorTests: \(passed) passed / \(failed) failed (\(assertionTotal) assertions)"
        )
        exit(failed == 0 ? 0 : 1)
    }
}
