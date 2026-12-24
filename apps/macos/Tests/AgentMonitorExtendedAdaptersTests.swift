import Foundation
import SQLite3

private func require(
    _ condition: @autoclosure () -> Bool,
    _ message: String,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    if !condition() {
        fputs("FAIL \(file):\(line): \(message)\n", stderr)
        fatalError(message)
    }
}

private struct TemporaryHome {
    let url: URL

    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "openuu-r11-ext-\(UUID().uuidString)",
            isDirectory: true
        )
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: url)
    }
}

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let nowMs = UInt64(now.timeIntervalSince1970 * 1_000)

@main
struct AgentMonitorExtendedAdaptersTests {
    static func main() {
        var passed = 0
        func run(_ name: String, _ body: () throws -> Void) {
            do {
                try body()
                print("  ok  \(name)")
                passed += 1
            } catch {
                fputs("FAIL \(name): \(error)\n", stderr)
                fatalError("\(name): \(error)")
            }
        }
        struct Failure: Error, CustomStringConvertible {
            let description: String
        }
        func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            if !condition() {
                throw Failure(description: message)
            }
        }

        run("kimi metadata and title authorization") {
            let home = TemporaryHome()
            defer { home.cleanup() }
            let sessions = home.url.appendingPathComponent("sessions", isDirectory: true)
            try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
            let k1 = sessions.appendingPathComponent("k1", isDirectory: true)
            let k2 = sessions.appendingPathComponent("k2", isDirectory: true)
            try FileManager.default.createDirectory(at: k1, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: k2, withIntermediateDirectories: true)
            let updated = now.addingTimeInterval(-120)
            let stateA: [String: Any] = [
                "id": "k1",
                "title": "自动生成标题",
                "titleKind": "generated",
                "cwd": "/Users/tester/kimi-proj",
                "updatedAt": Int(updated.timeIntervalSince1970 * 1_000),
                "archived": false,
            ]
            let stateB: [String: Any] = [
                "id": "k2",
                "title": "显式标题",
                "titleKind": "user",
                "cwd": "/Users/tester/kimi-proj-2",
                "updatedAt": Int(updated.timeIntervalSince1970 * 1_000),
            ]
            try JSONSerialization.data(withJSONObject: stateA).write(to: k1.appendingPathComponent("state.json"))
            try JSONSerialization.data(withJSONObject: stateB).write(to: k2.appendingPathComponent("state.json"))
            let index = [
                "{\"sessionId\":\"k1\",\"sessionDir\":\"sessions/k1\",\"workDir\":\"/Users/tester/kimi-proj\"}",
                "{\"sessionId\":\"k2\",\"sessionDir\":\"sessions/k2\",\"workDir\":\"/Users/tester/kimi-proj-2\"}",
                "{\"sessionId\":\"k3\",\"deleted\":true}",
            ].joined(separator: "\n")
            try index.write(to: home.url.appendingPathComponent("session_index.jsonl"), atomically: true, encoding: .utf8)

            let adapter = AgentMonitorKimiCodeAdapter(homeOverride: home.url)
            let context = AgentMonitorAdapterContext(
                now: now,
                allowToolDisplayTitles: false,
                hideSessionTitles: false,
                homeDirectory: home.url
            )
            let output = adapter.collect(context: context)
            try check(output.records.count == 2, "kimi should return two live sessions")
            let explicit = output.records.first(where: { $0.taskLabel == "显式标题" })
            let auto = output.records.first(where: { $0.taskLabel == nil })
            try check(explicit != nil, "explicit title should always be allowed")
            try check(auto != nil, "auto title must be hidden without authorization")
            try check(output.records.allSatisfy { $0.projectLabel == "kimi-proj" || $0.projectLabel == "kimi-proj-2" }, "project label from cwd basename")
            try check(output.records.allSatisfy { $0.phase == "loaded" }, "recent metadata-only session maps to loaded")

            let allowed = adapter.collect(
                context: AgentMonitorAdapterContext(
                    now: now,
                    allowToolDisplayTitles: true,
                    hideSessionTitles: false,
                    homeDirectory: home.url
                )
            )
            try check(allowed.records.contains(where: { $0.taskLabel == "自动生成标题" }), "auto title allowed after authorization")

            let hidden = adapter.collect(
                context: AgentMonitorAdapterContext(
                    now: now,
                    allowToolDisplayTitles: true,
                    hideSessionTitles: true,
                    homeDirectory: home.url
                )
            )
            try check(hidden.records.allSatisfy { $0.taskLabel == nil }, "hide switch removes all session titles")
        }

        run("codebuddy bounded metadata without prompt") {
            let home = TemporaryHome()
            defer { home.cleanup() }
            let project = home.url.appendingPathComponent("projects/-Users-tester-cb", isDirectory: true)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            let line = "{\"type\":\"user\",\"sessionId\":\"cb1\",\"cwd\":\"/Users/tester/cb-proj\",\"timestamp\":\"\(ISO8601DateFormatter().string(from: now.addingTimeInterval(-60)))\",\"message\":{\"content\":\"SECRET_PROMPT_SENTINEL\"}}"
            try line.write(to: project.appendingPathComponent("cb1.jsonl"), atomically: true, encoding: .utf8)
            let adapter = AgentMonitorCodeBuddyAdapter(homeOverride: home.url)
            let output = adapter.collect(context: AgentMonitorAdapterContext(now: now, homeDirectory: home.url))
            try check(output.records.count == 1, "one codebuddy session")
            try check(output.records[0].projectLabel == "cb-proj", "project basename")
            try check(output.records[0].taskLabel == nil, "no title source")
            let encoded = String(
                data: try JSONEncoder().encode(output),
                encoding: .utf8
            ) ?? ""
            try check(!encoded.contains("SECRET_PROMPT_SENTINEL"), "prompt must never be emitted")
            try check(!encoded.contains("/Users/tester"), "full path must never be emitted")
        }

        run("codebuddy fresh file activity overrides stale first event") {
            let home = TemporaryHome()
            defer { home.cleanup() }
            let project = home.url.appendingPathComponent("projects/-Users-tester-cb-mtime", isDirectory: true)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            let file = project.appendingPathComponent("cb-mtime.jsonl")
            let prompt = "SECRET_PROMPT_SENTINEL \"quoted\" (nested) {\"content\":\"hidden\"}"
            let lineObject: [String: Any] = [
                "type": "user",
                "sessionId": "cb-mtime",
                "cwd": "/Users/tester/cb-mtime-proj",
                "timestamp": ISO8601DateFormatter().string(
                    from: now.addingTimeInterval(-7_200)
                ),
                "message": [
                    "role": "user",
                    "content": prompt,
                    "nested": ["text": prompt],
                ],
                "metadata": [
                    "quoted": "\"SECRET_PROMPT_SENTINEL\"",
                ],
            ]
            let data = try JSONSerialization.data(withJSONObject: lineObject)
            try data.write(to: file)
            try FileManager.default.setAttributes(
                [.modificationDate: now.addingTimeInterval(-5)],
                ofItemAtPath: file.path
            )
            let adapter = AgentMonitorCodeBuddyAdapter(homeOverride: home.url)
            let output = adapter.collect(
                context: AgentMonitorAdapterContext(
                    now: now,
                    homeDirectory: home.url
                )
            )
            try check(output.records.count == 1, "fresh codebuddy file must remain visible")
            try check(output.records[0].phase == "loaded", "fresh file must not be stale")
            try check(!output.records[0].stale, "fresh file must not carry stale flag")
            try check(output.records[0].projectLabel == "cb-mtime-proj", "project basename")
            let encoded = String(data: try JSONEncoder().encode(output), encoding: .utf8) ?? ""
            try check(!encoded.contains("SECRET_PROMPT_SENTINEL"), "prompt sentinel must not leak")
            try check(!encoded.contains("/Users/tester"), "full path must not leak")
        }

        run("codebuddy top-N keeps recently modified files") {
            let home = TemporaryHome()
            defer { home.cleanup() }
            let project = home.url.appendingPathComponent("projects/-Users-tester-cb-top", isDirectory: true)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            let fixtures: [(id: String, project: String, secondsAgo: TimeInterval)] = [
                ("cb-old", "cb-old-proj", 180),
                ("cb-mid", "cb-mid-proj", 90),
                ("cb-new", "cb-new-proj", 15),
            ]
            for fixture in fixtures {
                let file = project.appendingPathComponent("\(fixture.id).jsonl")
                let object: [String: Any] = [
                    "type": "user",
                    "sessionId": fixture.id,
                    "cwd": "/Users/tester/\(fixture.project)",
                    "timestamp": ISO8601DateFormatter().string(
                        from: now.addingTimeInterval(-7_200)
                    ),
                    "message": ["content": "SECRET_PROMPT_SENTINEL"],
                ]
                try JSONSerialization.data(withJSONObject: object).write(to: file)
                try FileManager.default.setAttributes(
                    [
                        .modificationDate: now.addingTimeInterval(
                            -fixture.secondsAgo
                        ),
                    ],
                    ofItemAtPath: file.path
                )
            }
            let adapter = AgentMonitorCodeBuddyAdapter(
                homeOverride: home.url,
                maxSessions: 2
            )
            let output = adapter.collect(
                context: AgentMonitorAdapterContext(
                    now: now,
                    homeDirectory: home.url
                )
            )
            try check(output.records.count == 2, "codebuddy maxSessions must cap results")
            let labels = Set(output.records.compactMap(\.projectLabel))
            try check(
                labels == ["cb-mid-proj", "cb-new-proj"],
                "codebuddy top-N must keep the two newest files"
            )
        }

        run("dsh projection cache filters titleInput") {
            let home = TemporaryHome()
            defer { home.cleanup() }
            let cache = home.url
                .appendingPathComponent("storages/session_projcache/sessions", isDirectory: true)
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            let json: [String: Any] = [
                "ver": 2,
                "record": [
                    "identity": ["sessionId": "d1", "cwd": "/Users/tester/dsh-proj"],
                    "status": "running",
                    "updatedAt": Int(now.addingTimeInterval(-30).timeIntervalSince1970 * 1_000),
                ],
                "titleInput": "SECRET_PROMPT_SENTINEL",
            ]
            try JSONSerialization.data(withJSONObject: json)
                .write(to: cache.appendingPathComponent("d1.json"))
            let adapter = AgentMonitorDSHAdapter(homeOverride: home.url)
            let output = adapter.collect(context: AgentMonitorAdapterContext(now: now, homeDirectory: home.url))
            try check(output.records.count == 1, "one dsh session")
            try check(output.records[0].phase == "running", "fresh running cache maps to running")
            try check(output.records[0].projectLabel == "dsh-proj", "project basename")
            try check(output.records[0].taskLabel == nil, "titleInput must not be surfaced")
            let encoded = String(data: try JSONEncoder().encode(output), encoding: .utf8) ?? ""
            try check(!encoded.contains("SECRET_PROMPT_SENTINEL"), "prompt sentinel must not leak")
            try check(!encoded.contains("/Users/tester"), "full path must not leak")
        }

        run("dsh rejects unsupported schema even when record exists") {
            let home = TemporaryHome()
            defer { home.cleanup() }
            let cache = home.url
                .appendingPathComponent("storages/session_projcache/sessions", isDirectory: true)
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            let future: [String: Any] = [
                "ver": 3,
                "record": [
                    "identity": ["sessionId": "d-future", "cwd": "/Users/tester/dsh-future"],
                    "status": "running",
                    "updatedAt": Int(now.addingTimeInterval(-30).timeIntervalSince1970 * 1_000),
                ],
            ]
            let mixed: [String: Any] = [
                "ver": 2,
                "version": 3,
                "record": [
                    "identity": ["sessionId": "d-mixed", "cwd": "/Users/tester/dsh-mixed"],
                    "status": "running",
                    "updatedAt": Int(now.addingTimeInterval(-30).timeIntervalSince1970 * 1_000),
                ],
            ]
            try JSONSerialization.data(withJSONObject: future)
                .write(to: cache.appendingPathComponent("future.json"))
            try JSONSerialization.data(withJSONObject: mixed)
                .write(to: cache.appendingPathComponent("mixed.json"))
            let adapter = AgentMonitorDSHAdapter(homeOverride: home.url)
            let output = adapter.collect(
                context: AgentMonitorAdapterContext(
                    now: now,
                    homeDirectory: home.url
                )
            )
            try check(output.records.isEmpty, "unsupported dsh schema must not produce records")
            try check(output.health.status == "unsupported", "dsh health must be unsupported")
            try check(
                output.health.detail.contains("schema"),
                "dsh health detail must identify schema incompatibility"
            )
        }

        run("kimi top-N returns most recently updated sessions") {
            let home = TemporaryHome()
            defer { home.cleanup() }
            let sessions = home.url.appendingPathComponent("sessions", isDirectory: true)
            try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
            let fixtures: [(id: String, project: String, secondsAgo: TimeInterval)] = [
                ("k-old", "kimi-old", 300),
                ("k-mid", "kimi-mid", 60),
                ("k-new", "kimi-new", 10),
            ]
            for fixture in fixtures {
                let directory = sessions.appendingPathComponent(fixture.id, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let state: [String: Any] = [
                    "id": fixture.id,
                    "cwd": "/Users/tester/\(fixture.project)",
                    "updatedAt": Int(
                        now.addingTimeInterval(-fixture.secondsAgo)
                            .timeIntervalSince1970 * 1_000
                    ),
                    "archived": false,
                ]
                let stateURL = directory.appendingPathComponent("state.json")
                try JSONSerialization.data(withJSONObject: state).write(to: stateURL)
                try FileManager.default.setAttributes(
                    [
                        .modificationDate: now.addingTimeInterval(
                            -fixture.secondsAgo
                        ),
                    ],
                    ofItemAtPath: stateURL.path
                )
            }
            let adapter = AgentMonitorKimiCodeAdapter(
                homeOverride: home.url,
                maxSessions: 2
            )
            let output = adapter.collect(
                context: AgentMonitorAdapterContext(
                    now: now,
                    homeDirectory: home.url
                )
            )
            try check(output.records.count == 2, "kimi maxSessions must cap results")
            let labels = Set(output.records.compactMap(\.projectLabel))
            try check(
                labels == ["kimi-mid", "kimi-new"],
                "kimi top-N must keep the two newest sessions"
            )
        }

        run("t3 sqlite projection read-only") {
            let home = TemporaryHome()
            defer { home.cleanup() }
            let dbURL = home.url.appendingPathComponent("state.sqlite")
            var db: OpaquePointer?
            try check(sqlite3_open(dbURL.path, &db) == SQLITE_OK, "open fixture db")
            defer { sqlite3_close(db) }
            let schema = """
                CREATE TABLE projection_projects (id TEXT PRIMARY KEY, title TEXT, workspace_root TEXT);
                CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT, created_at INTEGER, updated_at INTEGER);
                CREATE TABLE orchestration_v2_projection_runs (thread_id TEXT, status TEXT, updated_at INTEGER);
                CREATE TABLE messages (text TEXT);
                INSERT INTO projection_projects VALUES ('p1','T3 项目','/Users/tester/t3-proj');
                INSERT INTO orchestration_v2_projection_threads VALUES ('t1','p1','自动线程标题', 1700000000000, 1800000000000);
                INSERT INTO orchestration_v2_projection_runs VALUES ('t1','running', 1800000000000);
                INSERT INTO messages VALUES ('SECRET_PROMPT_SENTINEL');
                """
            try check(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK, "seed fixture db")
            let adapter = AgentMonitorT3CodeAdapter(databaseOverride: dbURL)
            let base = AgentMonitorAdapterContext(now: now, homeDirectory: home.url)
            let output = adapter.collect(context: base)
            try check(output.records.count == 1, "one t3 thread in window")
            try check(output.records[0].projectLabel == "T3 项目", "project title")
            try check(output.records[0].taskLabel == nil, "tool thread title hidden without authorization")
            try check(output.records[0].phase == "running", "running from latest run status")
            let encoded = String(data: try JSONEncoder().encode(output), encoding: .utf8) ?? ""
            try check(!encoded.contains("SECRET_PROMPT_SENTINEL"), "message sentinel must not leak")
            try check(!encoded.contains("/Users/tester"), "workspace root must not leak")

            let allowed = adapter.collect(
                context: AgentMonitorAdapterContext(
                    now: now,
                    allowToolDisplayTitles: true,
                    homeDirectory: home.url
                )
            )
            try check(allowed.records[0].taskLabel == "自动线程标题", "tool title shown after authorization")
        }

        run("t3 uses latest run activity and orders recent threads") {
            let home = TemporaryHome()
            defer { home.cleanup() }
            let dbURL = home.url.appendingPathComponent("state-v2.sqlite")
            var db: OpaquePointer?
            try check(sqlite3_open(dbURL.path, &db) == SQLITE_OK, "open fixture db")
            defer { sqlite3_close(db) }
            let nowMS = Int(now.timeIntervalSince1970 * 1_000)
            let schema = """
                CREATE TABLE projection_projects (id TEXT PRIMARY KEY, title TEXT, workspace_root TEXT);
                CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT, created_at INTEGER, updated_at INTEGER);
                CREATE TABLE orchestration_v2_projection_runs (thread_id TEXT, status TEXT, updated_at INTEGER);
                INSERT INTO projection_projects VALUES ('p-run','运行项目','/Users/tester/t3-run');
                INSERT INTO projection_projects VALUES ('p-new','最新项目','/Users/tester/t3-new');
                INSERT INTO projection_projects VALUES ('p-old','最旧项目','/Users/tester/t3-old');
                INSERT INTO orchestration_v2_projection_threads VALUES ('t-run','p-run','运行线程', \(nowMS - 7_320_000), \(nowMS - 7_200_000));
                INSERT INTO orchestration_v2_projection_threads VALUES ('t-new','p-new','最新线程', \(nowMS - 70_000), \(nowMS - 60_000));
                INSERT INTO orchestration_v2_projection_threads VALUES ('t-old','p-old','最旧线程', \(nowMS - 200_000), \(nowMS - 180_000));
                INSERT INTO orchestration_v2_projection_runs VALUES ('t-run','running', \(nowMS - 30_000));
                """
            try check(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK, "seed fixture db")
            let adapter = AgentMonitorT3CodeAdapter(
                databaseOverride: dbURL,
                maxSessions: 2
            )
            let output = adapter.collect(
                context: AgentMonitorAdapterContext(
                    now: now,
                    homeDirectory: home.url
                )
            )
            try check(output.records.count == 2, "t3 maxSessions must cap results")
            let byProject = Dictionary(
                uniqueKeysWithValues: output.records.compactMap { record in
                    record.projectLabel.map { ($0, record) }
                }
            )
            try check(
                byProject["运行项目"]?.phase == "running",
                "recent run must keep old thread running; phases=\(byProject.mapValues(\.phase))"
            )
            try check(byProject["最新项目"] != nil, "latest thread must be returned")
            try check(byProject["最旧项目"] == nil, "oldest inactive thread must be truncated")
        }

        print("AgentMonitorExtendedAdaptersTests: \(passed) passed / 0 failed")
    }
}
