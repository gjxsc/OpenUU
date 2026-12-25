import CryptoKit
import Darwin
import Foundation
import SQLite3

private let fixedNowMs: UInt64 = 1_800_000_000_000

private struct LocalAdapterTestFailure: Error, CustomStringConvertible {
    let description: String
}

private final class LocalAdapterTestHarness: @unchecked Sendable {
    var passed = 0
    var failed = 0
    var failures: [String] = []

    func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if condition() {
            passed += 1
        } else {
            failed += 1
            failures.append(message)
        }
    }

    func equal<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
        if actual == expected {
            passed += 1
        } else {
            failed += 1
            failures.append("\(message): expected \(expected), got \(actual)")
        }
    }

    func finish() -> Never {
        if !failures.isEmpty {
            for failure in failures {
                print("FAIL: \(failure)")
            }
        }
        print("AgentMonitorLocalAdaptersTests: \(passed) passed / \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}

private let localTestHarness = LocalAdapterTestHarness()

private struct LocalAdapterTempFixture {
    let root: URL

    init(label: String) throws {
        let url = URL(
            fileURLWithPath: "/private/tmp/openuu-r11-local-adapters-\(label)-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true
        )
        self.root = url
    }

    func url(_ relativePath: String) -> URL {
        root.appendingPathComponent(relativePath)
    }

    func makeDirectory(_ relativePath: String) throws -> URL {
        let directory = url(relativePath)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        return directory
    }

    func writeFile(_ relativePath: String, content: String) throws -> URL {
        let fileURL = url(relativePath)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(content.utf8).write(to: fileURL)
        return fileURL
    }

    func makeDatabase(_ relativePath: String, statements: [String]) throws -> URL {
        let databaseURL = url(relativePath)
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var database: OpaquePointer?
        guard sqlite3_open(databaseURL.path, &database) == SQLITE_OK,
              let database
        else {
            if let database {
                sqlite3_close(database)
            }
            throw LocalAdapterTestFailure(
                description: "could not create fixture database at \(databaseURL.path)"
            )
        }
        defer {
            sqlite3_close(database)
        }
        for statement in statements {
            try execute(statement, in: database)
        }
        return databaseURL
    }

    func execute(at databaseURL: URL, sql: String) throws {
        var database: OpaquePointer?
        guard sqlite3_open(databaseURL.path, &database) == SQLITE_OK,
              let database
        else {
            if let database {
                sqlite3_close(database)
            }
            throw LocalAdapterTestFailure(
                description: "could not open fixture database at \(databaseURL.path)"
            )
        }
        defer {
            sqlite3_close(database)
        }
        try execute(sql, in: database)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }

    private func execute(_ sql: String, in database: OpaquePointer) throws {
        var errorPointer: UnsafeMutablePointer<CChar>?
        let code = sqlite3_exec(database, sql, nil, nil, &errorPointer)
        if code != SQLITE_OK {
            let message = errorPointer.map { String(cString: $0) } ?? "sqlite error \(code)"
            if let errorPointer {
                sqlite3_free(errorPointer)
            }
            throw LocalAdapterTestFailure(
                description: "fixture sqlite error: \(message) for \(sql)"
            )
        }
    }
}

private func sqlValue(_ value: String?) -> String {
    guard let value else {
        return "NULL"
    }
    return "'\(value.replacingOccurrences(of: "'", with: "''"))'"
}

private func sqlInteger(_ value: Int64?) -> String {
    value.map(String.init) ?? "NULL"
}

private func testDate(ms: UInt64) -> Date {
    Date(timeIntervalSince1970: Double(ms) / 1_000)
}

private func testContext(
    home: URL,
    allowToolDisplayTitles: Bool = false,
    hideSessionTitles: Bool = false,
    nowMs: UInt64 = fixedNowMs,
    environment: [String: String] = [:]
) -> AgentMonitorAdapterContext {
    AgentMonitorAdapterContext(
        now: testDate(ms: nowMs),
        allowToolDisplayTitles: allowToolDisplayTitles,
        hideSessionTitles: hideSessionTitles,
        homeDirectory: home,
        environment: environment,
        hostAlias: "测试主机 Host"
    )
}

private func iso8601String(ms: UInt64) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.string(from: testDate(ms: ms))
}

private func hexPrefix(_ value: String, count: Int) -> String {
    let digest = SHA256.hash(data: Data(value.utf8))
    let hex = digest.map { String(format: "%02x", $0) }.joined()
    return String(hex.prefix(count))
}

private func findRecord(
    _ output: AgentMonitorAdapterOutput,
    source: AgentMonitorSource,
    rawSessionID: String
) -> AgentMonitorAdapterRecord? {
    let canonical = "session:\(hexPrefix("\(source.rawValue)|\(rawSessionID)", count: 24))"
    return output.records.first { $0.canonicalSessionID == canonical }
}

private func requireRecord(
    _ output: AgentMonitorAdapterOutput,
    source: AgentMonitorSource,
    rawSessionID: String,
    file: StaticString = #file,
    line: UInt = #line
) -> AgentMonitorAdapterRecord? {
    guard let record = findRecord(
        output,
        source: source,
        rawSessionID: rawSessionID
    ) else {
        localTestHarness.expect(
            false,
            "missing record \(source.rawValue)/\(rawSessionID) at \(file):\(line)"
        )
        return nil
    }
    localTestHarness.expect(true, "found record")
    return record
}

private func isValidWireLabel(_ value: String, allowEmpty: Bool = false) -> Bool {
    if value.isEmpty {
        return allowEmpty
    }
    guard value.utf8.count <= 128 else {
        return false
    }
    let allowedPunctuation: Set<Character> = [
        " ", "_", "-", ".", ":", "·", "(", ")", "[", "]", "#", "@"
    ]
    return value.allSatisfy { character in
        character.isLetter
            || character.isNumber
            || allowedPunctuation.contains(character)
    }
}

private func expectValidWireLabels(
    _ output: AgentMonitorAdapterOutput,
    _ scope: String
) {
    let health = output.health
    localTestHarness.expect(
        isValidWireLabel(health.hostVersion),
        "\(scope): invalid hostVersion charset \(health.hostVersion)"
    )
    localTestHarness.expect(
        isValidWireLabel(health.coverage),
        "\(scope): invalid health coverage charset \(health.coverage)"
    )
    for record in output.records {
        localTestHarness.expect(
            isValidWireLabel(record.hostAlias),
            "\(scope): invalid hostAlias charset \(record.hostAlias)"
        )
        localTestHarness.expect(
            isValidWireLabel(record.projectAlias),
            "\(scope): invalid projectAlias charset \(record.projectAlias)"
        )
        localTestHarness.expect(
            isValidWireLabel(record.sessionAlias),
            "\(scope): invalid sessionAlias charset \(record.sessionAlias)"
        )
        localTestHarness.expect(
            isValidWireLabel(record.coverage),
            "\(scope): invalid record coverage charset \(record.coverage)"
        )
        if let label = record.projectLabel {
            localTestHarness.expect(
                isValidWireLabel(label),
                "\(scope): invalid projectLabel \(label)"
            )
        }
        if let label = record.taskLabel {
            localTestHarness.expect(
                isValidWireLabel(label),
                "\(scope): invalid taskLabel \(label)"
            )
        }
        localTestHarness.expect(
            record.lastProgressAtMs <= record.updatedAtMs,
            "\(scope): lastProgressAt must not exceed updatedAt"
        )
        localTestHarness.expect(
            record.updatedAtMs <= fixedNowMs || record.updatedAtMs == output.health.observedAtMs,
            "\(scope): updatedAt must be clamped to context now"
        )
    }
}

private func outputText(_ output: AgentMonitorAdapterOutput) -> String {
    var parts = [
        output.health.source.rawValue,
        output.health.status,
        output.health.hostVersion,
        output.health.coverage,
        output.health.confidence,
        output.health.detail
    ]
    for record in output.records {
        parts.append(contentsOf: [
            record.source.rawValue,
            record.taskID,
            record.canonicalSessionID,
            record.turnID,
            record.hostAlias,
            record.projectAlias,
            record.sessionAlias,
            record.projectLabel ?? "",
            record.taskLabel ?? "",
            record.phase,
            record.waitReason,
            record.confidence,
            record.coverage
        ])
    }
    return parts.joined(separator: "\n")
}

private func expectNoSecrets(
    _ output: AgentMonitorAdapterOutput,
    sentinels: [String],
    scope: String
) {
    let text = outputText(output)
    for sentinel in sentinels {
        localTestHarness.expect(
            !text.contains(sentinel),
            "\(scope): sentinel leaked into output: \(sentinel)"
        )
    }
}

private let poisonedTitleColumnDefinition =
    "TEXT GENERATED ALWAYS AS (abs(-9223372036854775808)) VIRTUAL"

private func addPoisonedTitleColumn(
    _ column: String,
    to table: String,
    in fixture: LocalAdapterTempFixture,
    databasePath: String
) throws {
    try fixture.execute(
        at: fixture.url(databasePath),
        sql: "ALTER TABLE \(table) ADD COLUMN \(column) \(poisonedTitleColumnDefinition);"
    )
}

private final class SQLiteOpenPathProbeState: @unchecked Sendable {
    static let shared = SQLiteOpenPathProbeState()

    var underlying: UnsafeMutablePointer<sqlite3_vfs>?
    var openedPaths: [String] = []
}

private let sqliteOpenPathProbeCallback:
    @convention(c) (
        UnsafeMutablePointer<sqlite3_vfs>?,
        UnsafePointer<CChar>?,
        UnsafeMutablePointer<sqlite3_file>?,
        Int32,
        UnsafeMutablePointer<Int32>?
    ) -> Int32 = { _, path, file, flags, outFlags in
        if let path {
            SQLiteOpenPathProbeState.shared.openedPaths.append(
                String(cString: path)
            )
        }
        guard let underlying = SQLiteOpenPathProbeState.shared.underlying,
              let open = underlying.pointee.xOpen else {
            return SQLITE_CANTOPEN
        }
        return open(underlying, path, file, flags, outFlags)
    }

private enum SQLiteOpenPathProbe {
    static func observe<T>(
        _ body: () -> T
    ) -> (value: T, openedPaths: [String]) {
        let state = SQLiteOpenPathProbeState.shared
        precondition(state.underlying == nil, "nested SQLite open probes are unsupported")
        guard let underlying = sqlite3_vfs_find(nil) else {
            fatalError("SQLite default VFS is unavailable")
        }
        state.underlying = underlying
        state.openedPaths = []

        var wrapper = underlying.pointee
        let uniqueName = strdup("openuu-local-adapter-open-probe-\(UUID().uuidString)")!
        wrapper.zName = UnsafePointer(uniqueName)
        wrapper.pNext = nil
        wrapper.xOpen = sqliteOpenPathProbeCallback

        let wrapperPointer = UnsafeMutablePointer<sqlite3_vfs>.allocate(capacity: 1)
        wrapperPointer.initialize(to: wrapper)
        let registered = sqlite3_vfs_register(wrapperPointer, 1)
        precondition(registered == SQLITE_OK, "failed to register SQLite open probe VFS")
        defer {
            _ = sqlite3_vfs_unregister(wrapperPointer)
            wrapperPointer.deinitialize(count: 1)
            wrapperPointer.deallocate()
            free(uniqueName)
            state.underlying = nil
        }

        let value = body()
        return (value, state.openedPaths)
    }

    static func wasOpened(
        _ path: String,
        in openedPaths: [String]
    ) -> Bool {
        let expected = URL(fileURLWithPath: path).standardizedFileURL.path
        return openedPaths.contains {
            URL(fileURLWithPath: $0).standardizedFileURL.path == expected
        }
    }
}

private func testWorkBuddy() throws {
    let fixture = try LocalAdapterTempFixture(label: "workbuddy")
    defer {
        fixture.cleanup()
    }
    let databaseURL = try fixture.makeDatabase(
        ".workbuddy/workbuddy.db",
        statements: [
            """
            CREATE TABLE sessions (
                id TEXT, cwd TEXT, title TEXT, custom_title TEXT, status TEXT,
                created_at INTEGER, updated_at INTEGER, last_activity_at INTEGER,
                deleted_at INTEGER, project_id TEXT, space_id TEXT,
                is_background_automation INTEGER, prompt_body TEXT, record_json TEXT
            );
            """,
            """
            CREATE TABLE spaces (
                id TEXT, name TEXT, primary_folder_path TEXT, secret_note TEXT
            );
            """,
            """
            CREATE TABLE workspaces (
                path TEXT, last_opened_at INTEGER, secret_token TEXT
            );
            """,
            "CREATE TABLE private_payloads (id TEXT, secret TEXT);",
            """
            INSERT INTO spaces VALUES (
                'space-alpha', 'Alpha Space', '/Users/fixture/Projects/Alpha',
                'WB_SPACE_SECRET'
            );
            """,
            """
            INSERT INTO workspaces VALUES (
                '/Users/fixture/Projects/Alpha', \(fixedNowMs),
                'WB_WORKSPACE_SECRET'
            );
            """,
            "INSERT INTO private_payloads VALUES ('p1', 'WB_TABLE_SECRET');",
            """
            INSERT INTO sessions VALUES (
                'wb-active', '/Users/fixture/Projects/Alpha',
                'WB Tool Title Active', 'WB Explicit Active', 'active',
                \(fixedNowMs - 120_000), \(fixedNowMs - 90_000),
                \(fixedNowMs - 30_000), NULL, 'project-alpha', 'space-alpha', 0,
                'WB_PROMPT_SECRET', 'WB_RECORD_SECRET'
            );
            """,
            """
            INSERT INTO sessions VALUES (
                'wb-stale', '/Users/fixture/Projects/Beta',
                'WB Tool Title Beta', NULL, 'active',
                \(fixedNowMs - 900_000), \(fixedNowMs - 800_000),
                \(fixedNowMs - 700_000), NULL, NULL, NULL, 0,
                'WB_PROMPT_SECRET_BETA', 'WB_RECORD_SECRET_BETA'
            );
            """,
            """
            INSERT INTO sessions VALUES (
                'wb-completed', '/Users/fixture/Projects/Gamma',
                'WB Tool Gamma', 'WB Explicit Gamma', 'completed',
                \(fixedNowMs - 260_000), \(fixedNowMs - 250_000),
                \(fixedNowMs - 200_000), NULL, NULL, NULL, 0, NULL, NULL
            );
            """,
            """
            INSERT INTO sessions VALUES (
                'wb-failed', '/Users/fixture/Projects/Delta',
                'WB Tool Fail', NULL, 'failed',
                \(fixedNowMs - 310_000), \(fixedNowMs - 305_000),
                \(fixedNowMs - 300_000), NULL, NULL, NULL, 0, NULL, NULL
            );
            """,
            """
            INSERT INTO sessions VALUES (
                'wb-cancelled', '/Users/fixture/Projects/Epsilon',
                'WB Tool Cancel', NULL, 'canceled',
                \(fixedNowMs - 410_000), \(fixedNowMs - 405_000),
                \(fixedNowMs - 400_000), NULL, NULL, NULL, 0, NULL, NULL
            );
            """,
            """
            INSERT INTO sessions VALUES (
                'wb-unknown', '/Users/fixture/Projects/Mystery',
                'WB Tool Mystery', NULL, 'mystery',
                \(fixedNowMs - 510_000), \(fixedNowMs - 505_000),
                \(fixedNowMs - 500_000), NULL, NULL, NULL, 0, NULL, NULL
            );
            """,
            """
            INSERT INTO sessions VALUES (
                'wb-deleted', '/Users/fixture/Projects/Deleted',
                'WB Tool Deleted', 'WB Explicit Deleted', 'completed',
                \(fixedNowMs - 20_000), \(fixedNowMs - 19_000),
                \(fixedNowMs - 10_000), \(fixedNowMs - 1_000),
                NULL, NULL, 0, NULL, NULL
            );
            """,
            """
            INSERT INTO sessions VALUES (
                'wb-automation', '/Users/fixture/Projects/Automation',
                'WB Tool Automation', 'WB Explicit Automation', 'active',
                \(fixedNowMs - 20_000), \(fixedNowMs - 19_000),
                \(fixedNowMs - 10_000), NULL, NULL, NULL, 1, NULL, NULL
            );
            """,
            """
            INSERT INTO sessions VALUES (
                'wb-old', '/Users/fixture/Projects/Old',
                'WB Tool Old', 'WB Explicit Old', 'completed',
                \(fixedNowMs - 3_710_000), \(fixedNowMs - 3_705_000),
                \(fixedNowMs - 3_700_000), NULL, NULL, NULL, 0, NULL, NULL
            );
            """,
            """
            INSERT INTO sessions VALUES (
                'wb-future', '/Users/fixture/Projects/Future',
                'WB Tool Future', NULL, 'active',
                \(fixedNowMs - 1_000), \(fixedNowMs + 60_000),
                \(fixedNowMs + 60_000), NULL, NULL, NULL, 0, NULL, NULL
            );
            """
        ]
    )
    let adapter = AgentMonitorWorkBuddyAdapter(homeOverride: fixture.root)
    let defaultOutput = adapter.collect(
        context: testContext(home: fixture.root)
    )
    expectValidWireLabels(defaultOutput, "WorkBuddy default")
    expectNoSecrets(
        defaultOutput,
        sentinels: [
            "WB_SPACE_SECRET", "WB_WORKSPACE_SECRET", "WB_TABLE_SECRET",
            "WB_PROMPT_SECRET", "WB_RECORD_SECRET", "WB_PROMPT_SECRET_BETA",
            "WB_RECORD_SECRET_BETA"
        ],
        scope: "WorkBuddy"
    )
    localTestHarness.equal(defaultOutput.health.status, "ok", "WorkBuddy health")
    localTestHarness.equal(
        defaultOutput.health.hostVersion,
        "WorkBuddy",
        "WorkBuddy hostVersion"
    )
    localTestHarness.equal(
        defaultOutput.health.coverage,
        "SQLite metadata (read-only)",
        "WorkBuddy coverage"
    )
    localTestHarness.equal(defaultOutput.records.count, 7, "WorkBuddy filtered count")

    guard let active = requireRecord(
        defaultOutput,
        source: .workbuddy,
        rawSessionID: "wb-active"
    ),
    let stale = requireRecord(
        defaultOutput,
        source: .workbuddy,
        rawSessionID: "wb-stale"
    ),
    let completed = requireRecord(
        defaultOutput,
        source: .workbuddy,
        rawSessionID: "wb-completed"
    ),
    let failed = requireRecord(
        defaultOutput,
        source: .workbuddy,
        rawSessionID: "wb-failed"
    ),
    let cancelled = requireRecord(
        defaultOutput,
        source: .workbuddy,
        rawSessionID: "wb-cancelled"
    ),
    let unknown = requireRecord(
        defaultOutput,
        source: .workbuddy,
        rawSessionID: "wb-unknown"
    ),
    let future = requireRecord(
        defaultOutput,
        source: .workbuddy,
        rawSessionID: "wb-future"
    ) else {
        return
    }

    localTestHarness.equal(active.phase, "running", "WorkBuddy active phase")
    localTestHarness.equal(active.confidence, "reported", "WorkBuddy active confidence")
    localTestHarness.expect(!active.stale, "WorkBuddy active freshness")
    localTestHarness.equal(
        active.projectLabel,
        "Alpha Space",
        "WorkBuddy explicit space label"
    )
    localTestHarness.equal(
        active.taskLabel,
        "WB Explicit Active",
        "WorkBuddy explicit title by default"
    )
    localTestHarness.equal(stale.phase, "stopped_unconfirmed", "WorkBuddy stale phase")
    localTestHarness.expect(stale.stale, "WorkBuddy stale flag")
    localTestHarness.equal(stale.projectLabel, "Beta", "WorkBuddy cwd fallback label")
    localTestHarness.expect(stale.taskLabel == nil, "WorkBuddy tool title hidden by default")
    localTestHarness.equal(completed.phase, "completed", "WorkBuddy completed")
    localTestHarness.equal(failed.phase, "failed", "WorkBuddy failed")
    localTestHarness.equal(cancelled.phase, "cancelled", "WorkBuddy cancelled")
    localTestHarness.equal(unknown.phase, "unknown", "WorkBuddy unknown phase")
    localTestHarness.equal(unknown.confidence, "unknown", "WorkBuddy unknown confidence")
    localTestHarness.equal(future.phase, "running", "WorkBuddy future active phase")
    localTestHarness.equal(future.updatedAtMs, fixedNowMs, "WorkBuddy timestamp clamped")
    localTestHarness.equal(future.projectLabel, "Future", "WorkBuddy future project label")
    localTestHarness.expect(
        findRecord(defaultOutput, source: .workbuddy, rawSessionID: "wb-deleted") == nil,
        "WorkBuddy deleted row filtered"
    )
    localTestHarness.expect(
        findRecord(defaultOutput, source: .workbuddy, rawSessionID: "wb-automation") == nil,
        "WorkBuddy automation row filtered"
    )
    localTestHarness.expect(
        findRecord(defaultOutput, source: .workbuddy, rawSessionID: "wb-old") == nil,
        "WorkBuddy old terminal row dropped"
    )

    let allowOutput = adapter.collect(
        context: testContext(
            home: fixture.root,
            allowToolDisplayTitles: true
        )
    )
    expectValidWireLabels(allowOutput, "WorkBuddy allow tool titles")
    localTestHarness.equal(
        requireRecord(allowOutput, source: .workbuddy, rawSessionID: "wb-stale")?.taskLabel,
        "WB Tool Title Beta",
        "WorkBuddy tool title after opt-in"
    )
    localTestHarness.equal(
        requireRecord(allowOutput, source: .workbuddy, rawSessionID: "wb-active")?.taskLabel,
        "WB Explicit Active",
        "WorkBuddy explicit title still wins"
    )
    localTestHarness.equal(
        requireRecord(allowOutput, source: .workbuddy, rawSessionID: "wb-failed")?.taskLabel,
        "WB Tool Fail",
        "WorkBuddy secondary tool title"
    )

    let hideOutput = adapter.collect(
        context: testContext(
            home: fixture.root,
            allowToolDisplayTitles: true,
            hideSessionTitles: true
        )
    )
    expectValidWireLabels(hideOutput, "WorkBuddy hide titles")
    localTestHarness.expect(
        hideOutput.records.allSatisfy { $0.taskLabel == nil },
        "WorkBuddy hide switch removes all titles"
    )
    localTestHarness.expect(
        hideOutput.records.contains { $0.projectLabel == "Alpha Space" },
        "WorkBuddy hide switch keeps explicit project label"
    )

    let taskIDBefore = active.taskID
    try fixture.execute(
        at: databaseURL,
        sql: "UPDATE sessions SET status = 'completed' WHERE id = 'wb-active';"
    )
    let transitioned = adapter.collect(
        context: testContext(home: fixture.root)
    )
    guard let transitionedActive = requireRecord(
        transitioned,
        source: .workbuddy,
        rawSessionID: "wb-active"
    ) else {
        return
    }
    localTestHarness.equal(
        transitionedActive.taskID,
        taskIDBefore,
        "WorkBuddy taskID stable across state transition"
    )
    localTestHarness.equal(
        transitionedActive.phase,
        "completed",
        "WorkBuddy transition phase"
    )

    let missingHome = try LocalAdapterTempFixture(label: "workbuddy-missing")
    defer {
        missingHome.cleanup()
    }
    let missingOutput = AgentMonitorWorkBuddyAdapter(
        homeOverride: missingHome.root
    ).collect(context: testContext(home: missingHome.root))
    expectValidWireLabels(missingOutput, "WorkBuddy missing")
    localTestHarness.equal(missingOutput.health.status, "offline", "WorkBuddy offline")
    localTestHarness.equal(
        missingOutput.health.detail,
        "WorkBuddy 数据库不可读或未安装",
        "WorkBuddy offline detail"
    )
    localTestHarness.expect(missingOutput.records.isEmpty, "WorkBuddy offline no records")

    let malformedHome = try LocalAdapterTempFixture(label: "workbuddy-malformed")
    defer {
        malformedHome.cleanup()
    }
    _ = try malformedHome.makeDatabase(
        ".workbuddy/workbuddy.db",
        statements: ["CREATE TABLE sessions (status TEXT, cwd TEXT);"]
    )
    let malformedOutput = AgentMonitorWorkBuddyAdapter(
        homeOverride: malformedHome.root
    ).collect(context: testContext(home: malformedHome.root))
    expectValidWireLabels(malformedOutput, "WorkBuddy malformed")
    localTestHarness.equal(
        malformedOutput.health.status,
        "degraded",
        "WorkBuddy malformed schema degraded"
    )
    localTestHarness.expect(malformedOutput.records.isEmpty, "WorkBuddy malformed no records")

    let limitHome = try LocalAdapterTempFixture(label: "workbuddy-limit")
    defer {
        limitHome.cleanup()
    }
    var limitStatements = [
        """
        CREATE TABLE sessions (
            id TEXT, cwd TEXT, status TEXT, created_at INTEGER,
            updated_at INTEGER, last_activity_at INTEGER
        );
        """
    ]
    for index in 0..<70 {
        let timestamp = Int64(fixedNowMs) - 10_000 - Int64(index * 1_000)
        limitStatements.append(
            """
            INSERT INTO sessions VALUES (
                'wb-limit-\(index)', '/Users/fixture/Limit', 'completed',
                \(timestamp - 1_000), \(timestamp), \(timestamp)
            );
            """
        )
    }
    _ = try limitHome.makeDatabase(
        ".workbuddy/workbuddy.db",
        statements: limitStatements
    )
    let limitOutput = AgentMonitorWorkBuddyAdapter(
        homeOverride: limitHome.root,
        maxSessions: 64
    ).collect(context: testContext(home: limitHome.root))
    expectValidWireLabels(limitOutput, "WorkBuddy limit")
    localTestHarness.equal(limitOutput.records.count, 64, "WorkBuddy caps to 64 records")
}

private func testZCode() throws {
    let fixture = try LocalAdapterTempFixture(label: "zcode")
    defer {
        fixture.cleanup()
    }
    let sessionDB = try fixture.makeDatabase(
        ".zcode/cli/db/db.sqlite",
        statements: [
            """
            CREATE TABLE session (
                id TEXT, project_id TEXT, parent_id TEXT, directory TEXT,
                path TEXT, title TEXT, title_source TEXT, time_created INTEGER,
                time_updated INTEGER, time_archived INTEGER, task_type TEXT,
                last_outcome TEXT, slug TEXT, owner_project_path TEXT,
                summary_diffs TEXT, secret_content TEXT
            );
            """,
            "CREATE TABLE private_zcode (id TEXT, secret TEXT);",
            """
            INSERT INTO session VALUES (
                'z-running-user', 'p-z', NULL, '/workspace/z/project-a',
                '/workspace/z/project-a', 'User Z Title', 'user',
                \(fixedNowMs - 200_000), \(fixedNowMs - 30_000), 0, 'main',
                NULL, 'z-user', '/workspace/z/project-a',
                'ZCODE_SESSION_SUMMARY_SECRET', 'ZCODE_CONTENT_SECRET'
            );
            """,
            """
            INSERT INTO session VALUES (
                'z-tool-longest', NULL, NULL, '/workspace/roots/deep/sub',
                '/workspace/roots/deep/sub', 'Tool Summary Longest', 'auto',
                \(fixedNowMs - 100_000), \(fixedNowMs - 40_000), 0, 'main',
                NULL, 'z-longest', NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO session VALUES (
                'z-task-override', 'p-real', NULL, '/workspace/real',
                '/workspace/real', 'Session Tool Title', 'auto',
                \(fixedNowMs - 150_000), \(fixedNowMs - 50_000), 0, 'main',
                NULL, 'z-real', NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO session VALUES (
                'z-task-error', NULL, NULL, '/workspace/plain-error',
                '/workspace/plain-error', 'Tool Error', 'auto',
                \(fixedNowMs - 160_000), \(fixedNowMs - 60_000), 0, 'main',
                NULL, NULL, NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO session VALUES (
                'z-task-interrupted', NULL, NULL, '/workspace/plain-cancel',
                '/workspace/plain-cancel', 'Tool Cancel', 'auto',
                \(fixedNowMs - 170_000), \(fixedNowMs - 70_000), 0, 'main',
                NULL, NULL, NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO session VALUES (
                'z-outcome-completed', NULL, NULL, '/workspace/plain-done',
                '/workspace/plain-done', 'Tool Done', 'auto',
                \(fixedNowMs - 180_000), \(fixedNowMs - 80_000), 0, 'main',
                'completed', NULL, NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO session VALUES (
                'z-stale-running', NULL, NULL, '/workspace/plain-stale',
                '/workspace/plain-stale', 'Tool Stale', 'auto',
                \(fixedNowMs - 900_000), \(fixedNowMs - 700_000), 0, 'main',
                NULL, NULL, NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO session VALUES (
                'z-old-completed', NULL, NULL, '/workspace/plain-old',
                '/workspace/plain-old', 'Tool Old', 'auto',
                \(fixedNowMs - 3_800_000), \(fixedNowMs - 3_700_000), 0, 'main',
                'completed', NULL, NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO session VALUES (
                'z-child-parent', NULL, 'z-running-user', '/workspace/child',
                '/workspace/child', 'Child Tool', 'auto',
                \(fixedNowMs - 10_000), \(fixedNowMs - 5_000), 0, 'main',
                NULL, NULL, NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO session VALUES (
                'z-subagent-child', NULL, NULL, '/workspace/subchild',
                '/workspace/subchild', 'Subagent Child Tool', 'auto',
                \(fixedNowMs - 10_000), \(fixedNowMs - 5_000), 0, 'subagent_child',
                NULL, NULL, NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO session VALUES (
                'z-subagent', NULL, NULL, '/workspace/subagent',
                '/workspace/subagent', 'Subagent Tool', 'auto',
                \(fixedNowMs - 10_000), \(fixedNowMs - 5_000), 0, 'subagent',
                NULL, NULL, NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO session VALUES (
                'z-archived', NULL, NULL, '/workspace/archived',
                '/workspace/archived', 'Archived Tool', 'auto',
                \(fixedNowMs - 10_000), \(fixedNowMs - 5_000),
                \(fixedNowMs - 1_000), 'main', 'completed', NULL, NULL, NULL, NULL
            );
            """,
            "INSERT INTO private_zcode VALUES ('p', 'ZCODE_TABLE_SECRET');"
        ]
    )
    _ = try fixture.makeDatabase(
        ".zcode/v2/tasks-index.sqlite",
        statements: [
            """
            CREATE TABLE projects (
                id TEXT, project_id TEXT, name TEXT, secret_column TEXT
            );
            """,
            """
            CREATE TABLE project_roots (
                project_id TEXT, root_path TEXT, secret_root TEXT
            );
            """,
            """
            CREATE TABLE tasks (
                task_id TEXT, title TEXT, task_status TEXT, updated_at INTEGER,
                root_path TEXT, project_id TEXT, title_overridden INTEGER,
                cli_title TEXT, cli_last_outcome TEXT, worktree_root TEXT,
                searchable_text TEXT, meta_json TEXT
            );
            """,
            "CREATE TABLE private_index (id TEXT, secret TEXT);",
            """
            INSERT INTO projects VALUES ('p-z', NULL, 'Zeta Project', 'ZCODE_PROJECT_SECRET');
            """,
            """
            INSERT INTO projects VALUES ('p-broad', NULL, 'Broad Project', NULL);
            """,
            """
            INSERT INTO projects VALUES ('p-deep', NULL, 'Deep Project', NULL);
            """,
            """
            INSERT INTO projects VALUES (NULL, 'p-real', 'Real Project', NULL);
            """,
            "INSERT INTO project_roots VALUES ('p-broad', '/workspace/roots', 'ROOT_SECRET');",
            "INSERT INTO project_roots VALUES ('p-deep', '/workspace/roots/deep', NULL);",
            """
            INSERT INTO tasks VALUES (
                'z-task-override', 'Fallback Task Title', 'completed',
                \(fixedNowMs - 45_000), '/workspace/real', 'p-real', 1,
                'Task Override Explicit', NULL, '/workspace/real/tree',
                'ZCODE_SEARCH_SECRET', 'ZCODE_META_SECRET'
            );
            """,
            """
            INSERT INTO tasks VALUES (
                'z-task-error', 'Task Error Title', 'error',
                \(fixedNowMs - 55_000), '/workspace/plain-error', NULL, 0,
                NULL, NULL, NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO tasks VALUES (
                'z-task-interrupted', 'Task Cancel Title', 'interrupted',
                \(fixedNowMs - 65_000), '/workspace/plain-cancel', NULL, 0,
                NULL, NULL, NULL, NULL, NULL
            );
            """,
            "INSERT INTO private_index VALUES ('i', 'ZCODE_INDEX_TABLE_SECRET');"
        ]
    )

    let adapter = AgentMonitorZCodeAdapter(homeOverride: fixture.root)
    let defaultOutput = adapter.collect(context: testContext(home: fixture.root))
    expectValidWireLabels(defaultOutput, "ZCode default")
    expectNoSecrets(
        defaultOutput,
        sentinels: [
            "ZCODE_SESSION_SUMMARY_SECRET", "ZCODE_CONTENT_SECRET",
            "ZCODE_TABLE_SECRET", "ZCODE_PROJECT_SECRET", "ROOT_SECRET",
            "ZCODE_SEARCH_SECRET", "ZCODE_META_SECRET",
            "ZCODE_INDEX_TABLE_SECRET"
        ],
        scope: "ZCode"
    )
    localTestHarness.equal(defaultOutput.health.status, "ok", "ZCode health")
    localTestHarness.equal(defaultOutput.records.count, 7, "ZCode filtered count")

    guard let user = requireRecord(
        defaultOutput,
        source: .zcode,
        rawSessionID: "z-running-user"
    ),
    let longest = requireRecord(
        defaultOutput,
        source: .zcode,
        rawSessionID: "z-tool-longest"
    ),
    let override = requireRecord(
        defaultOutput,
        source: .zcode,
        rawSessionID: "z-task-override"
    ),
    let error = requireRecord(
        defaultOutput,
        source: .zcode,
        rawSessionID: "z-task-error"
    ),
    let interrupted = requireRecord(
        defaultOutput,
        source: .zcode,
        rawSessionID: "z-task-interrupted"
    ),
    let outcomeCompleted = requireRecord(
        defaultOutput,
        source: .zcode,
        rawSessionID: "z-outcome-completed"
    ),
    let stale = requireRecord(
        defaultOutput,
        source: .zcode,
        rawSessionID: "z-stale-running"
    ) else {
        return
    }

    localTestHarness.equal(user.phase, "running", "ZCode inferred running")
    localTestHarness.equal(user.confidence, "inferred", "ZCode inferred confidence")
    localTestHarness.equal(
        user.coverage,
        "SQLite metadata (read-only - status inferred from activity)",
        "ZCode inferred coverage"
    )
    localTestHarness.equal(user.projectLabel, "Zeta Project", "ZCode project_id mapping")
    localTestHarness.equal(user.taskLabel, "User Z Title", "ZCode explicit source title")
    localTestHarness.equal(
        longest.projectLabel,
        "Deep Project",
        "ZCode longest root prefix mapping"
    )
    localTestHarness.expect(longest.taskLabel == nil, "ZCode tool title hidden by default")
    localTestHarness.equal(
        override.projectLabel,
        "Real Project",
        "ZCode project_id column mapping"
    )
    localTestHarness.equal(
        override.taskLabel,
        "Task Override Explicit",
        "ZCode task override explicit title"
    )
    localTestHarness.equal(override.phase, "completed", "ZCode task completed")
    localTestHarness.equal(override.confidence, "reported", "ZCode terminal confidence")
    localTestHarness.equal(
        override.coverage,
        "SQLite metadata (read-only)",
        "ZCode terminal coverage"
    )
    localTestHarness.equal(error.phase, "failed", "ZCode task error")
    localTestHarness.equal(error.projectLabel, "plain-error", "ZCode basename fallback")
    localTestHarness.equal(interrupted.phase, "cancelled", "ZCode task interrupted")
    localTestHarness.equal(outcomeCompleted.phase, "completed", "ZCode session outcome")
    localTestHarness.equal(stale.phase, "stopped_unconfirmed", "ZCode stale phase")
    localTestHarness.expect(stale.stale, "ZCode stale flag")
    localTestHarness.equal(stale.confidence, "inferred", "ZCode stale confidence")
    for filteredID in [
        "z-child-parent", "z-subagent-child", "z-subagent", "z-archived",
        "z-old-completed"
    ] {
        localTestHarness.expect(
            findRecord(defaultOutput, source: .zcode, rawSessionID: filteredID) == nil,
            "ZCode filtered \(filteredID)"
        )
    }

    let allowOutput = adapter.collect(
        context: testContext(
            home: fixture.root,
            allowToolDisplayTitles: true
        )
    )
    expectValidWireLabels(allowOutput, "ZCode allow")
    localTestHarness.equal(
        requireRecord(allowOutput, source: .zcode, rawSessionID: "z-tool-longest")?.taskLabel,
        "Tool Summary Longest",
        "ZCode tool title after opt-in"
    )
    localTestHarness.equal(
        requireRecord(allowOutput, source: .zcode, rawSessionID: "z-task-override")?.taskLabel,
        "Task Override Explicit",
        "ZCode explicit override wins with opt-in"
    )

    let hideOutput = adapter.collect(
        context: testContext(
            home: fixture.root,
            allowToolDisplayTitles: true,
            hideSessionTitles: true
        )
    )
    expectValidWireLabels(hideOutput, "ZCode hide")
    localTestHarness.expect(
        hideOutput.records.allSatisfy { $0.taskLabel == nil },
        "ZCode hide switch removes all titles"
    )

    let missingHome = try LocalAdapterTempFixture(label: "zcode-missing")
    defer {
        missingHome.cleanup()
    }
    let missingOutput = AgentMonitorZCodeAdapter(
        homeOverride: missingHome.root
    ).collect(context: testContext(home: missingHome.root))
    expectValidWireLabels(missingOutput, "ZCode missing")
    localTestHarness.equal(missingOutput.health.status, "offline", "ZCode offline")
    localTestHarness.expect(missingOutput.records.isEmpty, "ZCode offline no records")

    let malformedHome = try LocalAdapterTempFixture(label: "zcode-malformed")
    defer {
        malformedHome.cleanup()
    }
    _ = try malformedHome.makeDatabase(
        ".zcode/cli/db/db.sqlite",
        statements: ["CREATE TABLE session (title TEXT, directory TEXT);"]
    )
    let malformedOutput = AgentMonitorZCodeAdapter(
        homeOverride: malformedHome.root
    ).collect(context: testContext(home: malformedHome.root))
    expectValidWireLabels(malformedOutput, "ZCode malformed")
    localTestHarness.equal(
        malformedOutput.health.status,
        "degraded",
        "ZCode malformed degraded"
    )
    localTestHarness.expect(malformedOutput.records.isEmpty, "ZCode malformed no records")

    let missingIndexOutput = AgentMonitorZCodeAdapter(
        sessionDatabaseURL: sessionDB,
        tasksIndexURL: fixture.url(".zcode/v2/missing-index.sqlite")
    ).collect(context: testContext(home: fixture.root))
    expectValidWireLabels(missingIndexOutput, "ZCode missing index")
    localTestHarness.expect(
        missingIndexOutput.records.contains { $0.projectLabel == "sub" },
        "ZCode works without optional tasks index"
    )
}

private func testMiniMax() throws {
    let fixture = try LocalAdapterTempFixture(label: "minimax")
    defer {
        fixture.cleanup()
    }
    _ = try fixture.makeDatabase(
        ".minimax/v2/sqlite/runtime-state.sqlite",
        statements: [
            """
            CREATE TABLE local_runtime_sessions (
                session_id TEXT, project_id INTEGER, parent_session_id TEXT,
                status TEXT, title TEXT, created_at_ms INTEGER,
                updated_at_ms INTEGER, archived INTEGER, session_kind TEXT,
                session_type TEXT, visibility TEXT, workspace_dir TEXT,
                project_workspace_dir TEXT, record_json TEXT,
                error_message TEXT, extra_data_json TEXT
            );
            """,
            """
            CREATE TABLE local_runtime_projects (
                project_id INTEGER, display_name TEXT, workspace_dir TEXT,
                latest_activity_at_ms INTEGER, extra_data_json TEXT
            );
            """,
            """
            CREATE TABLE local_runtime_session_agent_state (
                session_id TEXT, terminal_outcome TEXT, updated_at_ms INTEGER,
                hidden_secret TEXT
            );
            """,
            """
            CREATE TABLE local_runtime_turn_ingress (
                session_id TEXT, input_json TEXT
            );
            """,
            """
            CREATE TABLE local_runtime_queue_items (
                session_id TEXT, data_json TEXT
            );
            """,
            """
            INSERT INTO local_runtime_projects VALUES (
                42, 'MM Explicit Project', '/Users/fixture/mm/RunProj',
                \(fixedNowMs - 20_000), 'MM_PROJECT_EXTRA_SECRET'
            );
            """,
            """
            INSERT INTO local_runtime_projects VALUES (
                888, 'Path Matched Project', '/Users/fixture/mm/path',
                \(fixedNowMs - 25_000), NULL
            );
            """,
            """
            INSERT INTO local_runtime_projects VALUES (
                55, NULL, '/Users/fixture/mm/OtherProject',
                \(fixedNowMs - 30_000), NULL
            );
            """,
            """
            INSERT INTO local_runtime_sessions VALUES (
                'mm-run', 42, NULL, 'started', 'MM Tool Title',
                \(fixedNowMs - 50_000), \(fixedNowMs - 30_000), 0, 'main',
                'agent', 'visible', '/Users/fixture/mm/RunProj',
                '/Users/fixture/mm/RunProj', 'MM_RECORD_SECRET',
                'MM_ERROR_SECRET', 'MM_EXTRA_SECRET'
            );
            """,
            """
            INSERT INTO local_runtime_sessions VALUES (
                'mm-stale', 99, NULL, 'running', 'MM Stale Tool',
                \(fixedNowMs - 800_000), \(fixedNowMs - 700_000), 0, 'main',
                'agent', 'visible', '/Users/fixture/mm/StaleBase', NULL,
                NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO local_runtime_sessions VALUES (
                'mm-error', 99, NULL, 'error', 'MM Error Tool',
                \(fixedNowMs - 50_000), \(fixedNowMs - 40_000), 0, 'main',
                'agent', 'visible', '/Users/fixture/mm/ErrBase', NULL,
                NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO local_runtime_sessions VALUES (
                'mm-aborted', 99, NULL, 'aborted', 'MM Aborted Tool',
                \(fixedNowMs - 60_000), \(fixedNowMs - 50_000), 0, 'main',
                'agent', 'visible', '/Users/fixture/mm/CancelBase', NULL,
                NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO local_runtime_sessions VALUES (
                'mm-idle-done', 99, NULL, 'idle', 'MM Idle Done',
                \(fixedNowMs - 70_000), \(fixedNowMs - 60_000), 0, 'main',
                'agent', 'visible', '/Users/fixture/mm/IdleDone', NULL,
                NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO local_runtime_sessions VALUES (
                'mm-idle-failed', 99, NULL, 'idle', 'MM Idle Failed',
                \(fixedNowMs - 75_000), \(fixedNowMs - 65_000), 0, 'main',
                'agent', 'visible', '/Users/fixture/mm/IdleFailed', NULL,
                NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO local_runtime_sessions VALUES (
                'mm-idle-plain', 99, NULL, 'idle', 'MM Idle Plain',
                \(fixedNowMs - 80_000), \(fixedNowMs - 70_000), 0, 'main',
                'agent', 'visible', '/Users/fixture/mm/IdlePlain', NULL,
                NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO local_runtime_sessions VALUES (
                'mm-other-cancelled', 99, NULL, 'paused', 'MM Paused',
                \(fixedNowMs - 85_000), \(fixedNowMs - 75_000), 0, 'main',
                'agent', 'visible', '/Users/fixture/mm/PausedBase', NULL,
                NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO local_runtime_sessions VALUES (
                'mm-path-match', 777, NULL, 'idle', 'MM Path Match',
                \(fixedNowMs - 90_000), \(fixedNowMs - 80_000), 0, 'main',
                'agent', 'visible', '/Users/fixture/mm/path/deep/sub', NULL,
                NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO local_runtime_sessions VALUES (
                'mm-fallback', 55, NULL, 'idle', 'MM Fallback',
                \(fixedNowMs - 95_000), \(fixedNowMs - 85_000), 0, 'main',
                'agent', 'visible', '/Users/fixture/mm/FallbackBase', NULL,
                NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO local_runtime_sessions VALUES (
                'mm-child', 99, 'mm-run', 'started', 'MM Child',
                \(fixedNowMs - 10_000), \(fixedNowMs - 5_000), 0, 'main',
                'agent', 'visible', '/Users/fixture/mm/Child', NULL,
                NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO local_runtime_sessions VALUES (
                'mm-archived', 99, NULL, 'started', 'MM Archived',
                \(fixedNowMs - 10_000), \(fixedNowMs - 5_000), 1, 'main',
                'agent', 'visible', '/Users/fixture/mm/Archived', NULL,
                NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO local_runtime_sessions VALUES (
                'mm-hidden', 99, NULL, 'started', 'MM Hidden',
                \(fixedNowMs - 10_000), \(fixedNowMs - 5_000), 0, 'main',
                'agent', 'hidden', '/Users/fixture/mm/Hidden', NULL,
                NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO local_runtime_sessions VALUES (
                'mm-subagent-kind', 99, NULL, 'started', 'MM Subagent',
                \(fixedNowMs - 10_000), \(fixedNowMs - 5_000), 0,
                'subagent_child', 'agent', 'visible',
                '/Users/fixture/mm/Subagent', NULL, NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO local_runtime_sessions VALUES (
                'mm-old-completed', 99, NULL, 'error', 'MM Old',
                \(fixedNowMs - 3_800_000), \(fixedNowMs - 3_700_000), 0,
                'main', 'agent', 'visible', '/Users/fixture/mm/Old', NULL,
                NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO local_runtime_session_agent_state VALUES (
                'mm-idle-done', 'completed', \(fixedNowMs - 61_000),
                'MM_STATE_TABLE_SECRET'
            );
            """,
            """
            INSERT INTO local_runtime_session_agent_state VALUES (
                'mm-idle-failed', 'failed', \(fixedNowMs - 66_000), NULL
            );
            """,
            """
            INSERT INTO local_runtime_session_agent_state VALUES (
                'mm-other-cancelled', 'cancelled', \(fixedNowMs - 76_000), NULL
            );
            """,
            """
            INSERT INTO local_runtime_turn_ingress VALUES (
                'mm-run', 'MM_INPUT_JSON_SECRET'
            );
            """,
            """
            INSERT INTO local_runtime_queue_items VALUES (
                'mm-run', 'MM_DATA_JSON_SECRET'
            );
            """
        ]
    )
    let databaseURL = fixture.url(".minimax/v2/sqlite/runtime-state.sqlite")
    let adapter = AgentMonitorMiniMaxCodeAdapter(homeOverride: fixture.root)
    let defaultOutput = adapter.collect(context: testContext(home: fixture.root))
    expectValidWireLabels(defaultOutput, "MiniMax default")
    expectNoSecrets(
        defaultOutput,
        sentinels: [
            "MM_RECORD_SECRET", "MM_ERROR_SECRET", "MM_EXTRA_SECRET",
            "MM_PROJECT_EXTRA_SECRET", "MM_STATE_TABLE_SECRET",
            "MM_INPUT_JSON_SECRET", "MM_DATA_JSON_SECRET"
        ],
        scope: "MiniMax"
    )
    localTestHarness.equal(defaultOutput.health.status, "ok", "MiniMax health")
    localTestHarness.equal(defaultOutput.records.count, 10, "MiniMax filtered count")

    guard let running = requireRecord(
        defaultOutput,
        source: .minimaxCode,
        rawSessionID: "mm-run"
    ),
    let stale = requireRecord(
        defaultOutput,
        source: .minimaxCode,
        rawSessionID: "mm-stale"
    ),
    let error = requireRecord(
        defaultOutput,
        source: .minimaxCode,
        rawSessionID: "mm-error"
    ),
    let aborted = requireRecord(
        defaultOutput,
        source: .minimaxCode,
        rawSessionID: "mm-aborted"
    ),
    let idleDone = requireRecord(
        defaultOutput,
        source: .minimaxCode,
        rawSessionID: "mm-idle-done"
    ),
    let idleFailed = requireRecord(
        defaultOutput,
        source: .minimaxCode,
        rawSessionID: "mm-idle-failed"
    ),
    let idlePlain = requireRecord(
        defaultOutput,
        source: .minimaxCode,
        rawSessionID: "mm-idle-plain"
    ),
    let otherCancelled = requireRecord(
        defaultOutput,
        source: .minimaxCode,
        rawSessionID: "mm-other-cancelled"
    ),
    let pathMatch = requireRecord(
        defaultOutput,
        source: .minimaxCode,
        rawSessionID: "mm-path-match"
    ),
    let fallback = requireRecord(
        defaultOutput,
        source: .minimaxCode,
        rawSessionID: "mm-fallback"
    ) else {
        return
    }

    localTestHarness.equal(running.phase, "running", "MiniMax running")
    localTestHarness.equal(running.confidence, "reported", "MiniMax running confidence")
    localTestHarness.equal(running.projectLabel, "MM Explicit Project", "MiniMax project id")
    localTestHarness.expect(running.taskLabel == nil, "MiniMax title hidden by default")
    localTestHarness.equal(stale.phase, "stopped_unconfirmed", "MiniMax stale phase")
    localTestHarness.expect(stale.stale, "MiniMax stale flag")
    localTestHarness.equal(stale.projectLabel, "StaleBase", "MiniMax workspace basename")
    localTestHarness.equal(error.phase, "failed", "MiniMax error phase")
    localTestHarness.equal(aborted.phase, "cancelled", "MiniMax aborted phase")
    localTestHarness.equal(idleDone.phase, "completed", "MiniMax idle completed outcome")
    localTestHarness.equal(idleFailed.phase, "failed", "MiniMax idle failed outcome")
    localTestHarness.equal(idlePlain.phase, "loaded", "MiniMax idle loaded")
    localTestHarness.equal(
        otherCancelled.phase,
        "cancelled",
        "MiniMax other terminal outcome"
    )
    localTestHarness.equal(
        pathMatch.projectLabel,
        "Path Matched Project",
        "MiniMax project path mapping"
    )
    localTestHarness.equal(
        fallback.projectLabel,
        "FallbackBase",
        "MiniMax nil display name falls back to basename"
    )
    for filteredID in [
        "mm-child", "mm-archived", "mm-hidden", "mm-subagent-kind",
        "mm-old-completed"
    ] {
        localTestHarness.expect(
            findRecord(defaultOutput, source: .minimaxCode, rawSessionID: filteredID) == nil,
            "MiniMax filtered \(filteredID)"
        )
    }

    let allowOutput = adapter.collect(
        context: testContext(
            home: fixture.root,
            allowToolDisplayTitles: true
        )
    )
    expectValidWireLabels(allowOutput, "MiniMax allow")
    localTestHarness.equal(
        requireRecord(allowOutput, source: .minimaxCode, rawSessionID: "mm-run")?.taskLabel,
        "MM Tool Title",
        "MiniMax tool title after opt-in"
    )
    let hideOutput = adapter.collect(
        context: testContext(
            home: fixture.root,
            allowToolDisplayTitles: true,
            hideSessionTitles: true
        )
    )
    expectValidWireLabels(hideOutput, "MiniMax hide")
    localTestHarness.expect(
        hideOutput.records.allSatisfy { $0.taskLabel == nil },
        "MiniMax hide switch removes titles"
    )

    let directAdapter = AgentMonitorMiniMaxCodeAdapter(databaseURL: databaseURL)
    let directOutput = directAdapter.collect(context: testContext(home: fixture.root))
    localTestHarness.equal(
        directOutput.records.count,
        defaultOutput.records.count,
        "MiniMax explicit databaseURL override"
    )

    let missingHome = try LocalAdapterTempFixture(label: "minimax-missing")
    defer {
        missingHome.cleanup()
    }
    let missingOutput = AgentMonitorMiniMaxCodeAdapter(
        homeOverride: missingHome.root
    ).collect(context: testContext(home: missingHome.root))
    expectValidWireLabels(missingOutput, "MiniMax missing")
    localTestHarness.equal(missingOutput.health.status, "offline", "MiniMax offline")
    localTestHarness.expect(missingOutput.records.isEmpty, "MiniMax offline no records")

    let malformedHome = try LocalAdapterTempFixture(label: "minimax-malformed")
    defer {
        malformedHome.cleanup()
    }
    _ = try malformedHome.makeDatabase(
        ".minimax/v2/sqlite/runtime-state.sqlite",
        statements: ["CREATE TABLE local_runtime_sessions (status TEXT, title TEXT);"]
    )
    let malformedOutput = AgentMonitorMiniMaxCodeAdapter(
        homeOverride: malformedHome.root
    ).collect(context: testContext(home: malformedHome.root))
    expectValidWireLabels(malformedOutput, "MiniMax malformed")
    localTestHarness.equal(
        malformedOutput.health.status,
        "degraded",
        "MiniMax malformed degraded"
    )
    localTestHarness.expect(malformedOutput.records.isEmpty, "MiniMax malformed no records")
}

private func testCursor() throws {
    let fixture = try LocalAdapterTempFixture(label: "cursor")
    defer {
        fixture.cleanup()
    }
    _ = try fixture.makeDatabase(
        "Library/Application Support/Cursor/User/globalStorage/state.vscdb",
        statements: [
            """
            CREATE TABLE composerHeaders (
                composerId TEXT, workspaceId TEXT, createdAt INTEGER,
                lastUpdatedAt INTEGER, isArchived INTEGER, isSubagent INTEGER,
                value TEXT, secret_blob TEXT
            );
            """,
            "CREATE TABLE ItemTable (key TEXT, value TEXT);",
            """
            INSERT INTO ItemTable VALUES (
                'composerData:cur-iso', 'CURSOR_ITEM_SECRET'
            );
            """,
            """
            INSERT INTO composerHeaders VALUES (
                'cur-iso', 'ws-shared', \(fixedNowMs - 300_000),
                \(sqlValue(iso8601String(ms: fixedNowMs - 60_000))),
                0, 0, 'CURSOR_VALUE_SECRET', 'CURSOR_BLOB_SECRET'
            );
            """,
            """
            INSERT INTO composerHeaders VALUES (
                'cur-ms', 'ws-shared', \(fixedNowMs - 200_000),
                \(fixedNowMs - 120_000), 0, 0, 'CURSOR_VALUE_SECRET', NULL
            );
            """,
            """
            INSERT INTO composerHeaders VALUES (
                'cur-edge', 'ws-edge', \(fixedNowMs - 900_000),
                \(fixedNowMs - 86_400_000), 0, 0, NULL, NULL
            );
            """,
            """
            INSERT INTO composerHeaders VALUES (
                'cur-old', 'ws-old', \(fixedNowMs - 900_000),
                \(fixedNowMs - 86_401_000), 0, 0, NULL, NULL
            );
            """,
            """
            INSERT INTO composerHeaders VALUES (
                'cur-archived', 'ws-a', \(fixedNowMs - 50_000),
                \(fixedNowMs - 10_000), 1, 0, NULL, NULL
            );
            """,
            """
            INSERT INTO composerHeaders VALUES (
                'cur-subagent', 'ws-s', \(fixedNowMs - 50_000),
                \(fixedNowMs - 10_000), 0, 1, NULL, NULL
            );
            """
        ]
    )
    _ = try fixture.makeDatabase(
        "Library/Application Support/Cursor/User/globalStorage/conversation-search.db",
        statements: [
            """
            CREATE TABLE conversations (
                id TEXT, title TEXT, updated_at INTEGER, is_archived INTEGER,
                content TEXT
            );
            """,
            """
            INSERT INTO conversations VALUES (
                'cur-iso', 'Cursor ISO Tool Title', \(fixedNowMs - 50_000),
                0, 'CURSOR_CONVERSATION_SECRET'
            );
            """,
            """
            INSERT INTO conversations VALUES (
                'cur-ms', 'Cursor Numeric Tool Title', \(fixedNowMs - 110_000),
                0, NULL
            );
            """,
            """
            INSERT INTO conversations VALUES (
                'cur-archived', 'Archived Cursor Title', \(fixedNowMs - 1_000),
                1, NULL
            );
            """
        ]
    )

    let adapter = AgentMonitorCursorAdapter(homeOverride: fixture.root)
    let defaultOutput = adapter.collect(context: testContext(home: fixture.root))
    expectValidWireLabels(defaultOutput, "Cursor default")
    expectNoSecrets(
        defaultOutput,
        sentinels: [
            "CURSOR_ITEM_SECRET", "CURSOR_VALUE_SECRET", "CURSOR_BLOB_SECRET",
            "CURSOR_CONVERSATION_SECRET"
        ],
        scope: "Cursor"
    )
    localTestHarness.equal(
        defaultOutput.health.status,
        "degraded",
        "Cursor health degraded"
    )
    localTestHarness.equal(
        defaultOutput.health.detail,
        "Cursor 活动状态需启用只读 Hook；当前仅投影会话元数据",
        "Cursor degraded detail"
    )
    localTestHarness.equal(
        defaultOutput.health.hostVersion,
        "Cursor",
        "Cursor hostVersion"
    )
    localTestHarness.equal(
        defaultOutput.health.coverage,
        "SQLite metadata (read-only - status needs Hook)",
        "Cursor coverage"
    )
    localTestHarness.equal(defaultOutput.records.count, 3, "Cursor retention/filter count")

    guard let iso = requireRecord(
        defaultOutput,
        source: .cursor,
        rawSessionID: "cur-iso"
    ),
    let numeric = requireRecord(
        defaultOutput,
        source: .cursor,
        rawSessionID: "cur-ms"
    ),
    let edge = requireRecord(
        defaultOutput,
        source: .cursor,
        rawSessionID: "cur-edge"
    ) else {
        return
    }

    localTestHarness.equal(iso.phase, "loaded", "Cursor phase")
    localTestHarness.equal(iso.confidence, "unknown", "Cursor confidence")
    localTestHarness.expect(!iso.stale, "Cursor stale false")
    localTestHarness.equal(
        iso.updatedAtMs,
        fixedNowMs - 60_000,
        "Cursor ISO timestamp parsed"
    )
    localTestHarness.equal(
        numeric.updatedAtMs,
        fixedNowMs - 120_000,
        "Cursor numeric ms timestamp parsed"
    )
    localTestHarness.equal(
        edge.updatedAtMs,
        fixedNowMs - 86_400_000,
        "Cursor 24h boundary retained"
    )
    localTestHarness.expect(
        defaultOutput.records.allSatisfy { $0.projectLabel == nil },
        "Cursor project label stays nil"
    )
    localTestHarness.expect(
        defaultOutput.records.allSatisfy { $0.coverage == "SQLite metadata (read-only - status needs Hook)" },
        "Cursor record coverage safe"
    )
    localTestHarness.expect(iso.taskLabel == nil, "Cursor title hidden by default")
    localTestHarness.expect(
        findRecord(defaultOutput, source: .cursor, rawSessionID: "cur-old") == nil,
        "Cursor row older than 24h dropped"
    )
    localTestHarness.expect(
        findRecord(defaultOutput, source: .cursor, rawSessionID: "cur-archived") == nil,
        "Cursor archived row filtered"
    )
    localTestHarness.expect(
        findRecord(defaultOutput, source: .cursor, rawSessionID: "cur-subagent") == nil,
        "Cursor subagent row filtered"
    )

    let allowOutput = adapter.collect(
        context: testContext(
            home: fixture.root,
            allowToolDisplayTitles: true
        )
    )
    expectValidWireLabels(allowOutput, "Cursor allow")
    localTestHarness.equal(
        requireRecord(allowOutput, source: .cursor, rawSessionID: "cur-iso")?.taskLabel,
        "Cursor ISO Tool Title",
        "Cursor joined ISO title"
    )
    localTestHarness.equal(
        requireRecord(allowOutput, source: .cursor, rawSessionID: "cur-ms")?.taskLabel,
        "Cursor Numeric Tool Title",
        "Cursor joined numeric title"
    )
    let hideOutput = adapter.collect(
        context: testContext(
            home: fixture.root,
            allowToolDisplayTitles: true,
            hideSessionTitles: true
        )
    )
    expectValidWireLabels(hideOutput, "Cursor hide")
    localTestHarness.expect(
        hideOutput.records.allSatisfy { $0.taskLabel == nil },
        "Cursor hide switch removes titles"
    )

    let corruptSearchHome = try LocalAdapterTempFixture(label: "cursor-bad-search")
    defer {
        corruptSearchHome.cleanup()
    }
    _ = try corruptSearchHome.makeDatabase(
        "Library/Application Support/Cursor/User/globalStorage/state.vscdb",
        statements: [
            """
            CREATE TABLE composerHeaders (
                composerId TEXT, workspaceId TEXT, createdAt INTEGER,
                lastUpdatedAt INTEGER, isArchived INTEGER, isSubagent INTEGER
            );
            """,
            """
            INSERT INTO composerHeaders VALUES (
                'cur-ok', 'ws-ok', \(fixedNowMs - 10_000),
                \(fixedNowMs - 5_000), 0, 0
            );
            """
        ]
    )
    _ = try corruptSearchHome.writeFile(
        "Library/Application Support/Cursor/User/globalStorage/conversation-search.db",
        content: "not a sqlite database CURSOR_BAD_DB_SENTINEL"
    )
    let corruptSearchOutput = AgentMonitorCursorAdapter(
        homeOverride: corruptSearchHome.root
    ).collect(
        context: testContext(
            home: corruptSearchHome.root,
            allowToolDisplayTitles: true
        )
    )
    expectValidWireLabels(corruptSearchOutput, "Cursor corrupt search")
    expectNoSecrets(
        corruptSearchOutput,
        sentinels: ["CURSOR_BAD_DB_SENTINEL"],
        scope: "Cursor corrupt search"
    )
    localTestHarness.equal(
        corruptSearchOutput.records.count,
        1,
        "Cursor tolerates corrupt conversation-search DB"
    )
    localTestHarness.equal(
        corruptSearchOutput.records.first?.taskLabel,
        nil,
        "Cursor corrupt title DB yields no title"
    )

    let missingHome = try LocalAdapterTempFixture(label: "cursor-missing")
    defer {
        missingHome.cleanup()
    }
    let missingOutput = AgentMonitorCursorAdapter(
        homeOverride: missingHome.root
    ).collect(context: testContext(home: missingHome.root))
    expectValidWireLabels(missingOutput, "Cursor missing")
    localTestHarness.equal(missingOutput.health.status, "offline", "Cursor offline")
    localTestHarness.expect(missingOutput.records.isEmpty, "Cursor offline no records")

    let malformedHome = try LocalAdapterTempFixture(label: "cursor-malformed")
    defer {
        malformedHome.cleanup()
    }
    _ = try malformedHome.makeDatabase(
        "Library/Application Support/Cursor/User/globalStorage/state.vscdb",
        statements: ["CREATE TABLE composerHeaders (workspaceId TEXT, lastUpdatedAt INTEGER);"]
    )
    let malformedOutput = AgentMonitorCursorAdapter(
        homeOverride: malformedHome.root
    ).collect(context: testContext(home: malformedHome.root))
    expectValidWireLabels(malformedOutput, "Cursor malformed")
    localTestHarness.equal(
        malformedOutput.health.status,
        "degraded",
        "Cursor malformed degraded"
    )
    localTestHarness.expect(malformedOutput.records.isEmpty, "Cursor malformed no records")
}

private func testTrae() throws {
    let offlineHome = try LocalAdapterTempFixture(label: "trae-offline")
    defer {
        offlineHome.cleanup()
    }
    let offlineAdapter = AgentMonitorTraeAdapter(
        homeOverride: offlineHome.root,
        applicationDirectoriesOverride: [],
        hookFilesOverride: nil
    )
    let offlineOutput = offlineAdapter.collect(
        context: testContext(home: offlineHome.root)
    )
    expectValidWireLabels(offlineOutput, "TRAE offline")
    localTestHarness.expect(offlineOutput.records.isEmpty, "TRAE never fabricates records")
    localTestHarness.equal(
        offlineOutput.health.status,
        "offline",
        "TRAE offline status"
    )
    localTestHarness.equal(
        offlineOutput.health.detail,
        "未检测到 TRAE 或只读 Hook",
        "TRAE offline detail"
    )

    let hookHome = try LocalAdapterTempFixture(label: "trae-hooks")
    defer {
        hookHome.cleanup()
    }
    _ = try hookHome.writeFile(".trae-cn/hooks.json", content: "{}")
    _ = try hookHome.writeFile(".trae-cn/work/private.txt", content: "TRAE_WORK_SECRET")
    let appDirectory = try hookHome.makeDirectory("Applications/TRAE.app")
    localTestHarness.expect(
        FileManager.default.fileExists(atPath: appDirectory.path),
        "TRAE fixture app exists"
    )
    let hookOutput = AgentMonitorTraeAdapter(
        homeOverride: hookHome.root,
        applicationDirectoriesOverride: [hookHome.url("Applications")],
        hookFilesOverride: nil
    ).collect(context: testContext(home: hookHome.root))
    expectValidWireLabels(hookOutput, "TRAE hooks")
    expectNoSecrets(
        hookOutput,
        sentinels: ["TRAE_WORK_SECRET"],
        scope: "TRAE hooks"
    )
    localTestHarness.expect(hookOutput.records.isEmpty, "TRAE hook records empty")
    localTestHarness.equal(hookOutput.health.status, "degraded", "TRAE hook status")
    localTestHarness.equal(
        hookOutput.health.hostVersion,
        "TRAE Hooks",
        "TRAE hook hostVersion"
    )
    localTestHarness.equal(
        hookOutput.health.coverage,
        "Hook events (read-only)",
        "TRAE hook coverage"
    )
    localTestHarness.equal(
        hookOutput.health.detail,
        "TRAE 会话列表需只读 Hook 事件；主库不可明文读取",
        "TRAE hook detail"
    )

    let internationalHome = try LocalAdapterTempFixture(label: "trae-intl")
    defer {
        internationalHome.cleanup()
    }
    _ = try internationalHome.writeFile(".trae/hooks.json", content: "{}")
    let internationalOutput = AgentMonitorTraeAdapter(
        homeOverride: internationalHome.root,
        applicationDirectoriesOverride: [],
        hookFilesOverride: nil
    ).collect(context: testContext(home: internationalHome.root))
    localTestHarness.equal(
        internationalOutput.health.hostVersion,
        "TRAE Hooks",
        "TRAE international hooks detected"
    )
    localTestHarness.expect(
        internationalOutput.records.isEmpty,
        "TRAE international records empty"
    )

    let appHome = try LocalAdapterTempFixture(label: "trae-app")
    defer {
        appHome.cleanup()
    }
    let appsDirectory = try appHome.makeDirectory("Applications")
    _ = try appHome.makeDirectory("Applications/TRAE CN.app")
    let appOnlyOutput = AgentMonitorTraeAdapter(
        homeOverride: appHome.root,
        applicationDirectoriesOverride: [appsDirectory],
        hookFilesOverride: []
    ).collect(context: testContext(home: appHome.root))
    expectValidWireLabels(appOnlyOutput, "TRAE app")
    localTestHarness.expect(appOnlyOutput.records.isEmpty, "TRAE app records empty")
    localTestHarness.equal(appOnlyOutput.health.status, "degraded", "TRAE app status")
    localTestHarness.equal(
        appOnlyOutput.health.detail,
        "TRAE 已安装但未启用只读 Hook",
        "TRAE app detail"
    )
}

private func testWorkBuddyTitleReadBoundary() throws {
    let unauthorized = try LocalAdapterTempFixture(
        label: "workbuddy-title-unauthorized"
    )
    defer {
        unauthorized.cleanup()
    }
    _ = try unauthorized.makeDatabase(
        ".workbuddy/workbuddy.db",
        statements: [
            """
            CREATE TABLE sessions (
                id TEXT, cwd TEXT, custom_title TEXT, status TEXT,
                created_at INTEGER, updated_at INTEGER, last_activity_at INTEGER
            );
            """,
            """
            INSERT INTO sessions VALUES (
                'wb-boundary-unauth', '/Users/fixture/Boundary',
                'WB Explicit Boundary Title', 'completed',
                \(fixedNowMs - 60_000), \(fixedNowMs - 50_000),
                \(fixedNowMs - 40_000)
            );
            """
        ]
    )
    try addPoisonedTitleColumn(
        "title",
        to: "sessions",
        in: unauthorized,
        databasePath: ".workbuddy/workbuddy.db"
    )
    let unauthorizedOutput = AgentMonitorWorkBuddyAdapter(
        homeOverride: unauthorized.root
    ).collect(context: testContext(home: unauthorized.root))
    localTestHarness.equal(
        unauthorizedOutput.health.status,
        "ok",
        "WorkBuddy unauthorized title read boundary health"
    )
    localTestHarness.equal(
        unauthorizedOutput.records.count,
        1,
        "WorkBuddy unauthorized keeps explicit-title record"
    )
    localTestHarness.equal(
        unauthorizedOutput.records.first?.taskLabel,
        "WB Explicit Boundary Title",
        "WorkBuddy unauthorized reads explicit title only"
    )
    localTestHarness.equal(
        unauthorizedOutput.records.first?.phase,
        "completed",
        "WorkBuddy unauthorized row phase"
    )

    let hidden = try LocalAdapterTempFixture(
        label: "workbuddy-title-hidden"
    )
    defer {
        hidden.cleanup()
    }
    _ = try hidden.makeDatabase(
        ".workbuddy/workbuddy.db",
        statements: [
            """
            CREATE TABLE sessions (
                id TEXT, cwd TEXT, status TEXT, created_at INTEGER,
                updated_at INTEGER, last_activity_at INTEGER
            );
            """,
            """
            INSERT INTO sessions VALUES (
                'wb-boundary-hidden', '/Users/fixture/Hidden', 'completed',
                \(fixedNowMs - 60_000), \(fixedNowMs - 50_000),
                \(fixedNowMs - 40_000)
            );
            """
        ]
    )
    try addPoisonedTitleColumn(
        "custom_title",
        to: "sessions",
        in: hidden,
        databasePath: ".workbuddy/workbuddy.db"
    )
    try addPoisonedTitleColumn(
        "title",
        to: "sessions",
        in: hidden,
        databasePath: ".workbuddy/workbuddy.db"
    )
    let hiddenOutput = AgentMonitorWorkBuddyAdapter(
        homeOverride: hidden.root
    ).collect(
        context: testContext(
            home: hidden.root,
            allowToolDisplayTitles: true,
            hideSessionTitles: true
        )
    )
    localTestHarness.equal(
        hiddenOutput.health.status,
        "ok",
        "WorkBuddy hidden title read boundary health"
    )
    localTestHarness.equal(
        hiddenOutput.records.count,
        1,
        "WorkBuddy hidden keeps record without reading title columns"
    )
    localTestHarness.expect(
        hiddenOutput.records.first?.taskLabel == nil,
        "WorkBuddy hidden emits no title"
    )

    let authorized = try LocalAdapterTempFixture(
        label: "workbuddy-title-authorized"
    )
    defer {
        authorized.cleanup()
    }
    _ = try authorized.makeDatabase(
        ".workbuddy/workbuddy.db",
        statements: [
            """
            CREATE TABLE sessions (
                id TEXT, cwd TEXT, title TEXT, custom_title TEXT, status TEXT,
                created_at INTEGER, updated_at INTEGER, last_activity_at INTEGER
            );
            """,
            """
            INSERT INTO sessions VALUES (
                'wb-boundary-auth', '/Users/fixture/Authorized',
                'WB Authorized Tool Title', NULL, 'completed',
                \(fixedNowMs - 60_000), \(fixedNowMs - 50_000),
                \(fixedNowMs - 40_000)
            );
            """
        ]
    )
    let authorizedOutput = AgentMonitorWorkBuddyAdapter(
        homeOverride: authorized.root
    ).collect(
        context: testContext(
            home: authorized.root,
            allowToolDisplayTitles: true
        )
    )
    localTestHarness.equal(
        authorizedOutput.records.count,
        1,
        "WorkBuddy authorized record count"
    )
    localTestHarness.equal(
        authorizedOutput.records.first?.taskLabel,
        "WB Authorized Tool Title",
        "WorkBuddy authorized reads title"
    )
}

private func testZCodeTitleReadBoundary() throws {
    let unauthorized = try LocalAdapterTempFixture(
        label: "zcode-title-unauthorized"
    )
    defer {
        unauthorized.cleanup()
    }
    _ = try unauthorized.makeDatabase(
        ".zcode/cli/db/db.sqlite",
        statements: [
            """
            CREATE TABLE session (
                id TEXT, project_id TEXT, parent_id TEXT, directory TEXT,
                path TEXT, title_source TEXT, time_created INTEGER,
                time_updated INTEGER, time_archived INTEGER, task_type TEXT,
                last_outcome TEXT, slug TEXT, owner_project_path TEXT
            );
            """,
            """
            INSERT INTO session VALUES (
                'z-boundary-unauth', NULL, NULL, '/workspace/boundary',
                '/workspace/boundary', 'auto',
                \(fixedNowMs - 120_000), \(fixedNowMs - 30_000), 0, 'main',
                NULL, 'z-boundary', NULL
            );
            """
        ]
    )
    try addPoisonedTitleColumn(
        "title",
        to: "session",
        in: unauthorized,
        databasePath: ".zcode/cli/db/db.sqlite"
    )
    _ = try unauthorized.makeDatabase(
        ".zcode/v2/tasks-index.sqlite",
        statements: [
            """
            CREATE TABLE tasks (
                task_id TEXT, task_status TEXT, updated_at INTEGER,
                root_path TEXT, project_id TEXT, title_overridden INTEGER,
                cli_last_outcome TEXT, worktree_root TEXT
            );
            """,
            """
            INSERT INTO tasks VALUES (
                'z-boundary-unauth', 'completed', \(fixedNowMs - 25_000),
                '/workspace/boundary', NULL, 0, NULL, NULL
            );
            """
        ]
    )
    try addPoisonedTitleColumn(
        "title",
        to: "tasks",
        in: unauthorized,
        databasePath: ".zcode/v2/tasks-index.sqlite"
    )
    try addPoisonedTitleColumn(
        "cli_title",
        to: "tasks",
        in: unauthorized,
        databasePath: ".zcode/v2/tasks-index.sqlite"
    )
    let unauthorizedOutput = AgentMonitorZCodeAdapter(
        homeOverride: unauthorized.root
    ).collect(context: testContext(home: unauthorized.root))
    localTestHarness.equal(
        unauthorizedOutput.health.status,
        "ok",
        "ZCode unauthorized title read boundary health"
    )
    localTestHarness.equal(
        unauthorizedOutput.records.count,
        1,
        "ZCode unauthorized record count"
    )
    localTestHarness.equal(
        unauthorizedOutput.records.first?.phase,
        "completed",
        "ZCode unauthorized still reads task metadata"
    )
    localTestHarness.expect(
        unauthorizedOutput.records.first?.taskLabel == nil,
        "ZCode unauthorized emits no auto title"
    )

    let hidden = try LocalAdapterTempFixture(label: "zcode-title-hidden")
    defer {
        hidden.cleanup()
    }
    _ = try hidden.makeDatabase(
        ".zcode/cli/db/db.sqlite",
        statements: [
            """
            CREATE TABLE session (
                id TEXT, project_id TEXT, parent_id TEXT, directory TEXT,
                path TEXT, time_created INTEGER, time_updated INTEGER,
                time_archived INTEGER, task_type TEXT, last_outcome TEXT,
                slug TEXT, owner_project_path TEXT
            );
            """,
            """
            INSERT INTO session VALUES (
                'z-boundary-hidden', NULL, NULL, '/workspace/hidden',
                '/workspace/hidden', \(fixedNowMs - 120_000),
                \(fixedNowMs - 30_000), 0, 'main', NULL, NULL, NULL
            );
            """
        ]
    )
    try addPoisonedTitleColumn(
        "title_source",
        to: "session",
        in: hidden,
        databasePath: ".zcode/cli/db/db.sqlite"
    )
    try addPoisonedTitleColumn(
        "title",
        to: "session",
        in: hidden,
        databasePath: ".zcode/cli/db/db.sqlite"
    )
    _ = try hidden.makeDatabase(
        ".zcode/v2/tasks-index.sqlite",
        statements: [
            """
            CREATE TABLE tasks (
                task_id TEXT, task_status TEXT, updated_at INTEGER,
                root_path TEXT, project_id TEXT, title_overridden INTEGER,
                cli_last_outcome TEXT, worktree_root TEXT
            );
            """,
            """
            INSERT INTO tasks VALUES (
                'z-boundary-hidden', 'completed', \(fixedNowMs - 25_000),
                '/workspace/hidden', NULL, 0, NULL, NULL
            );
            """
        ]
    )
    try addPoisonedTitleColumn(
        "title",
        to: "tasks",
        in: hidden,
        databasePath: ".zcode/v2/tasks-index.sqlite"
    )
    try addPoisonedTitleColumn(
        "cli_title",
        to: "tasks",
        in: hidden,
        databasePath: ".zcode/v2/tasks-index.sqlite"
    )
    let hiddenOutput = AgentMonitorZCodeAdapter(
        homeOverride: hidden.root
    ).collect(
        context: testContext(
            home: hidden.root,
            allowToolDisplayTitles: true,
            hideSessionTitles: true
        )
    )
    localTestHarness.equal(
        hiddenOutput.health.status,
        "ok",
        "ZCode hidden title read boundary health"
    )
    localTestHarness.equal(
        hiddenOutput.records.count,
        1,
        "ZCode hidden keeps record without reading title columns"
    )
    localTestHarness.equal(
        hiddenOutput.records.first?.phase,
        "completed",
        "ZCode hidden still reads task status"
    )
    localTestHarness.expect(
        hiddenOutput.records.first?.taskLabel == nil,
        "ZCode hidden emits no title"
    )

    let authorized = try LocalAdapterTempFixture(
        label: "zcode-title-authorized"
    )
    defer {
        authorized.cleanup()
    }
    _ = try authorized.makeDatabase(
        ".zcode/cli/db/db.sqlite",
        statements: [
            """
            CREATE TABLE session (
                id TEXT, project_id TEXT, parent_id TEXT, directory TEXT,
                path TEXT, title TEXT, title_source TEXT,
                time_created INTEGER, time_updated INTEGER,
                time_archived INTEGER, task_type TEXT, last_outcome TEXT,
                slug TEXT, owner_project_path TEXT
            );
            """,
            """
            INSERT INTO session VALUES (
                'z-auth-session', NULL, NULL, '/workspace/auth1',
                '/workspace/auth1', 'Z Authorized Session Title', 'auto',
                \(fixedNowMs - 100_000), \(fixedNowMs - 30_000), 0, 'main',
                NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO session VALUES (
                'z-auth-task-cli', NULL, NULL, '/workspace/auth2',
                '/workspace/auth2', NULL, 'auto',
                \(fixedNowMs - 100_000), \(fixedNowMs - 31_000), 0, 'main',
                NULL, NULL, NULL
            );
            """,
            """
            INSERT INTO session VALUES (
                'z-auth-task-override', NULL, NULL, '/workspace/auth3',
                '/workspace/auth3', 'Session Fallback Title', 'auto',
                \(fixedNowMs - 100_000), \(fixedNowMs - 32_000), 0, 'main',
                NULL, NULL, NULL
            );
            """
        ]
    )
    _ = try authorized.makeDatabase(
        ".zcode/v2/tasks-index.sqlite",
        statements: [
            """
            CREATE TABLE tasks (
                task_id TEXT, title TEXT, task_status TEXT, updated_at INTEGER,
                root_path TEXT, project_id TEXT, title_overridden INTEGER,
                cli_title TEXT, cli_last_outcome TEXT, worktree_root TEXT
            );
            """,
            """
            INSERT INTO tasks VALUES (
                'z-auth-session', 'Task Fallback Title', 'completed',
                \(fixedNowMs - 25_000), '/workspace/auth1', NULL, 0,
                'Task CLI Fallback', NULL, NULL
            );
            """,
            """
            INSERT INTO tasks VALUES (
                'z-auth-task-cli', 'Task Stored Title', 'completed',
                \(fixedNowMs - 26_000), '/workspace/auth2', NULL, 0,
                'Z Authorized Task CLI Title', NULL, NULL
            );
            """,
            """
            INSERT INTO tasks VALUES (
                'z-auth-task-override', 'Z Authorized Override Title',
                'completed', \(fixedNowMs - 27_000), '/workspace/auth3', NULL,
                1, NULL, NULL, NULL
            );
            """
        ]
    )
    let authorizedOutput = AgentMonitorZCodeAdapter(
        homeOverride: authorized.root
    ).collect(
        context: testContext(
            home: authorized.root,
            allowToolDisplayTitles: true
        )
    )
    localTestHarness.equal(
        authorizedOutput.records.count,
        3,
        "ZCode authorized record count"
    )
    localTestHarness.equal(
        requireRecord(
            authorizedOutput,
            source: .zcode,
            rawSessionID: "z-auth-session"
        )?.taskLabel,
        "Z Authorized Session Title",
        "ZCode authorized reads session title"
    )
    localTestHarness.equal(
        requireRecord(
            authorizedOutput,
            source: .zcode,
            rawSessionID: "z-auth-task-cli"
        )?.taskLabel,
        "Z Authorized Task CLI Title",
        "ZCode authorized reads task cli title"
    )
    localTestHarness.equal(
        requireRecord(
            authorizedOutput,
            source: .zcode,
            rawSessionID: "z-auth-task-override"
        )?.taskLabel,
        "Z Authorized Override Title",
        "ZCode authorized reads overridden task title"
    )
}

private func testMiniMaxTitleReadBoundary() throws {
    let boundaryFixture = try LocalAdapterTempFixture(
        label: "minimax-title-boundary"
    )
    defer {
        boundaryFixture.cleanup()
    }
    _ = try boundaryFixture.makeDatabase(
        ".minimax/v2/sqlite/runtime-state.sqlite",
        statements: [
            """
            CREATE TABLE local_runtime_sessions (
                session_id TEXT, project_id INTEGER, parent_session_id TEXT,
                status TEXT, created_at_ms INTEGER, updated_at_ms INTEGER,
                archived INTEGER, session_kind TEXT, session_type TEXT,
                visibility TEXT, workspace_dir TEXT, project_workspace_dir TEXT
            );
            """,
            """
            CREATE TABLE local_runtime_projects (
                project_id INTEGER, display_name TEXT, workspace_dir TEXT,
                latest_activity_at_ms INTEGER
            );
            """,
            """
            CREATE TABLE local_runtime_session_agent_state (
                session_id TEXT, terminal_outcome TEXT, updated_at_ms INTEGER
            );
            """,
            """
            INSERT INTO local_runtime_projects VALUES (
                1, 'MM Boundary Project', '/Users/fixture/mm-boundary',
                \(fixedNowMs - 4_000)
            );
            """,
            """
            INSERT INTO local_runtime_sessions VALUES (
                'mm-boundary', 1, NULL, 'started',
                \(fixedNowMs - 30_000), \(fixedNowMs - 10_000), 0,
                'main', 'agent', 'visible', '/Users/fixture/mm-boundary', NULL
            );
            """,
            """
            INSERT INTO local_runtime_session_agent_state VALUES (
                'mm-boundary', NULL, \(fixedNowMs - 9_000)
            );
            """
        ]
    )
    try addPoisonedTitleColumn(
        "title",
        to: "local_runtime_sessions",
        in: boundaryFixture,
        databasePath: ".minimax/v2/sqlite/runtime-state.sqlite"
    )
    let adapter = AgentMonitorMiniMaxCodeAdapter(
        homeOverride: boundaryFixture.root
    )
    let unauthorizedOutput = adapter.collect(
        context: testContext(home: boundaryFixture.root)
    )
    localTestHarness.equal(
        unauthorizedOutput.health.status,
        "ok",
        "MiniMax unauthorized title read boundary health"
    )
    localTestHarness.equal(
        unauthorizedOutput.records.count,
        1,
        "MiniMax unauthorized record count"
    )
    localTestHarness.equal(
        unauthorizedOutput.records.first?.phase,
        "running",
        "MiniMax unauthorized row phase"
    )
    localTestHarness.expect(
        unauthorizedOutput.records.first?.taskLabel == nil,
        "MiniMax unauthorized emits no title"
    )

    let hiddenOutput = adapter.collect(
        context: testContext(
            home: boundaryFixture.root,
            allowToolDisplayTitles: true,
            hideSessionTitles: true
        )
    )
    localTestHarness.equal(
        hiddenOutput.health.status,
        "ok",
        "MiniMax hidden title read boundary health"
    )
    localTestHarness.equal(
        hiddenOutput.records.count,
        1,
        "MiniMax hidden keeps record without reading title"
    )
    localTestHarness.expect(
        hiddenOutput.records.first?.taskLabel == nil,
        "MiniMax hidden emits no title"
    )

    let authorizedFixture = try LocalAdapterTempFixture(
        label: "minimax-title-authorized"
    )
    defer {
        authorizedFixture.cleanup()
    }
    _ = try authorizedFixture.makeDatabase(
        ".minimax/v2/sqlite/runtime-state.sqlite",
        statements: [
            """
            CREATE TABLE local_runtime_sessions (
                session_id TEXT, project_id INTEGER, parent_session_id TEXT,
                status TEXT, title TEXT, created_at_ms INTEGER,
                updated_at_ms INTEGER, archived INTEGER, session_kind TEXT,
                session_type TEXT, visibility TEXT, workspace_dir TEXT,
                project_workspace_dir TEXT
            );
            """,
            """
            CREATE TABLE local_runtime_projects (
                project_id INTEGER, display_name TEXT, workspace_dir TEXT,
                latest_activity_at_ms INTEGER
            );
            """,
            """
            CREATE TABLE local_runtime_session_agent_state (
                session_id TEXT, terminal_outcome TEXT, updated_at_ms INTEGER
            );
            """,
            """
            INSERT INTO local_runtime_projects VALUES (
                1, 'MM Authorized Project', '/Users/fixture/mm-authorized',
                \(fixedNowMs - 4_000)
            );
            """,
            """
            INSERT INTO local_runtime_sessions VALUES (
                'mm-boundary-auth', 1, NULL, 'started',
                'MiniMax Authorized Tool Title',
                \(fixedNowMs - 30_000), \(fixedNowMs - 10_000), 0,
                'main', 'agent', 'visible', '/Users/fixture/mm-authorized', NULL
            );
            """,
            """
            INSERT INTO local_runtime_session_agent_state VALUES (
                'mm-boundary-auth', NULL, \(fixedNowMs - 9_000)
            );
            """
        ]
    )
    let authorizedOutput = AgentMonitorMiniMaxCodeAdapter(
        homeOverride: authorizedFixture.root
    ).collect(
        context: testContext(
            home: authorizedFixture.root,
            allowToolDisplayTitles: true
        )
    )
    localTestHarness.equal(
        authorizedOutput.records.count,
        1,
        "MiniMax authorized record count"
    )
    localTestHarness.equal(
        authorizedOutput.records.first?.taskLabel,
        "MiniMax Authorized Tool Title",
        "MiniMax authorized reads title"
    )
}

private func testCursorTitleReadBoundary() throws {
    let fixture = try LocalAdapterTempFixture(label: "cursor-title-boundary")
    defer {
        fixture.cleanup()
    }
    let stateURL = try fixture.makeDatabase(
        "Library/Application Support/Cursor/User/globalStorage/state.vscdb",
        statements: [
            """
            CREATE TABLE composerHeaders (
                composerId TEXT, workspaceId TEXT, createdAt INTEGER,
                lastUpdatedAt INTEGER, isArchived INTEGER, isSubagent INTEGER
            );
            """,
            """
            INSERT INTO composerHeaders VALUES (
                'cursor-boundary', 'ws-boundary', \(fixedNowMs - 20_000),
                \(fixedNowMs - 5_000), 0, 0
            );
            """
        ]
    )
    let conversationURL = try fixture.makeDatabase(
        "Library/Application Support/Cursor/User/globalStorage/conversation-search.db",
        statements: [
            """
            CREATE TABLE conversations (
                id TEXT, title TEXT, updated_at INTEGER, is_archived INTEGER
            );
            """,
            """
            INSERT INTO conversations VALUES (
                'cursor-boundary', 'Cursor Authorized Title',
                \(fixedNowMs - 4_000), 0
            );
            """
        ]
    )
    let adapter = AgentMonitorCursorAdapter(homeOverride: fixture.root)

    let unauthorized = SQLiteOpenPathProbe.observe {
        adapter.collect(context: testContext(home: fixture.root))
    }
    localTestHarness.expect(
        SQLiteOpenPathProbe.wasOpened(
            stateURL.path,
            in: unauthorized.openedPaths
        ),
        "Cursor probe observes composerHeaders database open"
    )
    localTestHarness.expect(
        !SQLiteOpenPathProbe.wasOpened(
            conversationURL.path,
            in: unauthorized.openedPaths
        ),
        "Cursor unauthorized must not open conversation title database"
    )
    localTestHarness.equal(
        unauthorized.value.records.count,
        1,
        "Cursor unauthorized record count"
    )
    localTestHarness.expect(
        unauthorized.value.records.first?.taskLabel == nil,
        "Cursor unauthorized emits no title"
    )

    let hidden = SQLiteOpenPathProbe.observe {
        adapter.collect(
            context: testContext(
                home: fixture.root,
                allowToolDisplayTitles: true,
                hideSessionTitles: true
            )
        )
    }
    localTestHarness.expect(
        !SQLiteOpenPathProbe.wasOpened(
            conversationURL.path,
            in: hidden.openedPaths
        ),
        "Cursor hidden must not open conversation title database"
    )
    localTestHarness.equal(
        hidden.value.records.count,
        1,
        "Cursor hidden record count"
    )
    localTestHarness.expect(
        hidden.value.records.first?.taskLabel == nil,
        "Cursor hidden emits no title"
    )

    let authorized = SQLiteOpenPathProbe.observe {
        adapter.collect(
            context: testContext(
                home: fixture.root,
                allowToolDisplayTitles: true
            )
        )
    }
    localTestHarness.expect(
        SQLiteOpenPathProbe.wasOpened(
            conversationURL.path,
            in: authorized.openedPaths
        ),
        "Cursor authorized opens conversation title database"
    )
    localTestHarness.equal(
        authorized.value.records.count,
        1,
        "Cursor authorized record count"
    )
    localTestHarness.equal(
        authorized.value.records.first?.taskLabel,
        "Cursor Authorized Title",
        "Cursor authorized reads and emits conversation title"
    )
}

private func testTitleReadBoundaryRegressions() throws {
    try testWorkBuddyTitleReadBoundary()
    try testZCodeTitleReadBoundary()
    try testMiniMaxTitleReadBoundary()
    try testCursorTitleReadBoundary()
}

private func runAllTests() throws {
    try testWorkBuddy()
    try testZCode()
    try testMiniMax()
    try testCursor()
    try testTrae()
    try testTitleReadBoundaryRegressions()
}

@main
private struct AgentMonitorLocalAdaptersTests {
    static func main() {
        do {
            try runAllTests()
        } catch {
            print("AgentMonitorLocalAdaptersTests: fatal fixture error: \(error)")
            exit(1)
        }
        localTestHarness.finish()
    }
}
