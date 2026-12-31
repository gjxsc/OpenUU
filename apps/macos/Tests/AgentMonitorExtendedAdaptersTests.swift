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

        run("antigravity sqlite metadata, status mapping, and privacy") {
            let home = TemporaryHome()
            defer { home.cleanup() }
            let dbURL = home.url.appendingPathComponent("conversation_summaries.db")
            var db: OpaquePointer?
            try check(sqlite3_open(dbURL.path, &db) == SQLITE_OK, "open agy fixture db")
            defer { sqlite3_close(db) }
            let fmt = ISO8601DateFormatter()
            fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let recentStr = fmt.string(from: now.addingTimeInterval(-30))
                .replacingOccurrences(of: "T", with: " ")
                .replacingOccurrences(of: "Z", with: "123+00:00")
            let bgStr = fmt.string(from: now.addingTimeInterval(-60))
                .replacingOccurrences(of: "T", with: " ")
                .replacingOccurrences(of: "Z", with: "456+00:00")
            let staleStr = fmt.string(from: now.addingTimeInterval(-1_800))
                .replacingOccurrences(of: "T", with: " ")
                .replacingOccurrences(of: "Z", with: "000+00:00")
            let doneStr = fmt.string(from: now.addingTimeInterval(-3_600))
                .replacingOccurrences(of: "T", with: " ")
                .replacingOccurrences(of: "Z", with: "000+00:00")
            let schema = """
                CREATE TABLE conversation_summaries (
                    conversation_id TEXT PRIMARY KEY,
                    title TEXT NOT NULL DEFAULT '',
                    preview TEXT NOT NULL DEFAULT '',
                    step_count INTEGER NOT NULL DEFAULT 0,
                    last_modified_time DATETIME NOT NULL,
                    workspace_uris TEXT NOT NULL DEFAULT '',
                    status TEXT NOT NULL DEFAULT '',
                    project_id TEXT NOT NULL DEFAULT '',
                    parent_conversation_id TEXT NOT NULL DEFAULT '',
                    nesting_depth INTEGER NOT NULL DEFAULT 0,
                    not_fully_idle NUMERIC NOT NULL DEFAULT 0,
                    killed NUMERIC NOT NULL DEFAULT 0,
                    last_user_input_time DATETIME NOT NULL,
                    raw_summary BLOB
                );
                INSERT INTO conversation_summaries VALUES (
                    'agy-run', 'AGY 运行任务', 'SECRET_PREVIEW_SENTINEL', 12,
                    '\(recentStr)', '["file:///Users/tester/agy-repo"]',
                    'CASCADE_RUN_STATUS_RUNNING', 'proj-1', '', 0, 0, 0,
                    '\(recentStr)', X'534543524554'
                );
                INSERT INTO conversation_summaries VALUES (
                    'agy-bg', 'AGY 后台任务', 'SECRET_PREVIEW_SENTINEL', 8,
                    '\(bgStr)', '["file:///Users/tester/agy-bg"]',
                    'CASCADE_RUN_STATUS_IDLE', 'proj-2', '', 0, 1, 0,
                    '\(bgStr)', NULL
                );
                INSERT INTO conversation_summaries VALUES (
                    'agy-stale', 'AGY 陈旧运行', 'SECRET_PREVIEW_SENTINEL', 4,
                    '\(staleStr)', '["file:///Users/tester/agy-stale"]',
                    'CASCADE_RUN_STATUS_RUNNING', 'proj-3', '', 0, 0, 0,
                    '\(staleStr)', NULL
                );
                INSERT INTO conversation_summaries VALUES (
                    'agy-done', 'AGY 已完成', 'SECRET_PREVIEW_SENTINEL', 5,
                    '\(doneStr)', '["file:///Users/tester/agy-done"]',
                    'CASCADE_RUN_STATUS_IDLE', 'proj-4', '', 0, 0, 0,
                    '\(doneStr)', NULL
                );
                INSERT INTO conversation_summaries VALUES (
                    'agy-killed', 'AGY 已取消', 'SECRET_PREVIEW_SENTINEL', 2,
                    '\(doneStr)', '["file:///Users/tester/agy-killed"]',
                    'CASCADE_RUN_STATUS_IDLE', 'proj-5', '', 0, 0, 1,
                    '\(doneStr)', NULL
                );
                INSERT INTO conversation_summaries VALUES (
                    'agy-child', '子代理不应出现', 'SECRET_PREVIEW_SENTINEL', 3,
                    '\(recentStr)', '["file:///Users/tester/agy-child"]',
                    'CASCADE_RUN_STATUS_RUNNING', 'proj-1', 'agy-run', 1, 0, 0,
                    '\(recentStr)', NULL
                );
                """
            try check(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK, "seed agy fixture db")

            let adapter = AgentMonitorAntigravityAdapter(databaseOverride: dbURL)
            let baseOutput = adapter.collect(
                context: AgentMonitorAdapterContext(
                    now: now,
                    allowToolDisplayTitles: false,
                    hideSessionTitles: false,
                    homeDirectory: home.url
                )
            )
            try check(baseOutput.health.status == "ok", "antigravity health must be ok")
            try check(baseOutput.records.count == 5, "child conversation must be excluded; got \(baseOutput.records.count)")
            let byProject = Dictionary(
                uniqueKeysWithValues: baseOutput.records.compactMap { record in
                    record.projectLabel.map { ($0, record) }
                }
            )
            try check(byProject["agy-repo"]?.phase == "running", "recent running maps to running")
            try check(byProject["agy-bg"]?.phase == "background", "idle + not_fully_idle maps to background")
            try check(byProject["agy-stale"]?.phase == "stopped_unconfirmed", "stale running maps to stopped_unconfirmed")
            try check(byProject["agy-stale"]?.stale == true, "stale running must set stale=true")
            try check(byProject["agy-done"]?.phase == "completed", "idle maps to completed")
            try check(byProject["agy-killed"]?.phase == "cancelled", "killed maps to cancelled")
            try check(baseOutput.records.allSatisfy { $0.taskLabel == nil }, "tool titles must stay hidden without authorization")

            let encoded = String(data: try JSONEncoder().encode(baseOutput), encoding: .utf8) ?? ""
            try check(!encoded.contains("SECRET_PREVIEW_SENTINEL"), "preview sentinel must never leak")
            try check(!encoded.contains("/Users/tester"), "full workspace path must never leak")
            try check(!encoded.contains("file://"), "file URI must never leak")

            let allowedOutput = adapter.collect(
                context: AgentMonitorAdapterContext(
                    now: now,
                    allowToolDisplayTitles: true,
                    hideSessionTitles: false,
                    homeDirectory: home.url
                )
            )
            try check(
                allowedOutput.records.contains(where: { $0.taskLabel == "AGY 运行任务" }),
                "tool title shown after authorization"
            )
        }

        run("orca cli read-only adapter, states, and privacy") {
            let nowMS = Int(now.timeIntervalSince1970 * 1_000)
            let payload: [String: Any] = [
                "ok": true,
                "result": [
                    "truncated": false,
                    "agents": [
                        [
                            "orcaSessionId": "orca-run-1",
                            "kind": "chat",
                            "agent": "codex",
                            "state": "working",
                            "repo": "OpenUU",
                            "workspace": "main",
                            "title": "修复 Orca 适配器",
                            "lastAssistantMessage": "SECRET_ORCA_REPLY_SENTINEL",
                            "updatedAt": nowMS - 20_000,
                        ],
                        [
                            "orcaSessionId": "orca-wait-1",
                            "kind": "terminal",
                            "agent": "antigravity",
                            "state": "blocked",
                            "waitingFor": "approval",
                            "repo": "/Users/tester/orca-secret-repo",
                            "workspace": "feat",
                            "title": "等待审批任务",
                            "lastAssistantMessage": "SECRET_ORCA_REPLY_SENTINEL",
                            "updatedAt": nowMS - 15_000,
                        ],
                        [
                            "orcaSessionId": "orca-done-1",
                            "kind": "chat",
                            "agent": "codex",
                            "state": "done",
                            "repo": "yc",
                            "workspace": "main",
                            "title": "已完成任务",
                            "lastAssistantMessage": "SECRET_ORCA_REPLY_SENTINEL",
                            "updatedAt": nowMS - 600_000,
                        ],
                        [
                            "orcaSessionId": "orca-old-1",
                            "kind": "chat",
                            "agent": "codex",
                            "state": "done",
                            "repo": "old-repo",
                            "workspace": "main",
                            "title": "过期历史任务",
                            "updatedAt": nowMS - 172_800_000,
                        ],
                    ],
                ],
            ]
            let jsonData = try JSONSerialization.data(withJSONObject: payload)
            let adapter = AgentMonitorOrcaAdapter(
                executableOverride: "/usr/local/bin/orca",
                commandRunner: { _, _, _ in
                    AgentMonitorOrcaAdapter.CommandResult(
                        exitCode: 0,
                        stdout: jsonData,
                        timedOut: false
                    )
                }
            )
            let output = adapter.collect(
                context: AgentMonitorAdapterContext(
                    now: now,
                    allowToolDisplayTitles: false,
                    hideSessionTitles: false
                )
            )
            try check(output.health.status == "ok", "orca health must be ok")
            try check(output.records.count == 3, "expired done session must be filtered out; got \(output.records.count)")
            let byProject = Dictionary(
                uniqueKeysWithValues: output.records.compactMap { record in
                    record.projectLabel.map { ($0, record) }
                }
            )
            try check(byProject["OpenUU"]?.phase == "running", "working maps to running")
            try check(byProject["orca-secret-repo"]?.phase == "waiting_approval", "blocked+approval maps to waiting_approval")
            try check(byProject["yc"]?.phase == "completed", "done maps to completed")
            try check(output.records.allSatisfy { $0.taskLabel == nil }, "orca title hidden without authorization")

            let encoded = String(data: try JSONEncoder().encode(output), encoding: .utf8) ?? ""
            try check(!encoded.contains("SECRET_ORCA_REPLY_SENTINEL"), "lastAssistantMessage must never leak")
            try check(!encoded.contains("/Users/tester"), "full repo path must never leak")

            let allowed = adapter.collect(
                context: AgentMonitorAdapterContext(
                    now: now,
                    allowToolDisplayTitles: true,
                    hideSessionTitles: false
                )
            )
            try check(
                allowed.records.contains(where: { $0.taskLabel == "修复 Orca 适配器" }),
                "orca title shown after authorization"
            )

            let offlinePayload = Data("{\"ok\":false,\"error\":{\"code\":\"runtime_unavailable\"}}".utf8)
            let offlineAdapter = AgentMonitorOrcaAdapter(
                executableOverride: "/usr/local/bin/orca",
                commandRunner: { _, _, _ in
                    AgentMonitorOrcaAdapter.CommandResult(
                        exitCode: 1,
                        stdout: offlinePayload,
                        timedOut: false
                    )
                }
            )
            let offlineOut = offlineAdapter.collect(
                context: AgentMonitorAdapterContext(now: now)
            )
            try check(offlineOut.health.status == "offline", "runtime_unavailable maps to offline, not unsupported")
        }

        run("antigravity native waiting step detects approval and user input without leaking secrets") {
            let home = TemporaryHome()
            defer { home.cleanup() }
            let dbURL = home.url.appendingPathComponent("conversation_summaries.db")
            let convDir = home.url.appendingPathComponent("conversations", isDirectory: true)
            try FileManager.default.createDirectory(at: convDir, withIntermediateDirectories: true)

            let fmt = ISO8601DateFormatter()
            fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let recentStr = fmt.string(from: now.addingTimeInterval(-15))
                .replacingOccurrences(of: "T", with: " ")
                .replacingOccurrences(of: "Z", with: "000+00:00")

            var summaryDB: OpaquePointer?
            try check(sqlite3_open(dbURL.path, &summaryDB) == SQLITE_OK, "open agy summary db")
            defer { sqlite3_close(summaryDB) }
            let summarySQL = """
                CREATE TABLE conversation_summaries (
                    conversation_id TEXT PRIMARY KEY,
                    title TEXT NOT NULL DEFAULT '',
                    last_modified_time DATETIME NOT NULL,
                    workspace_uris TEXT NOT NULL DEFAULT '',
                    status TEXT NOT NULL DEFAULT '',
                    project_id TEXT NOT NULL DEFAULT '',
                    parent_conversation_id TEXT NOT NULL DEFAULT '',
                    nesting_depth INTEGER NOT NULL DEFAULT 0,
                    not_fully_idle NUMERIC NOT NULL DEFAULT 0,
                    killed NUMERIC NOT NULL DEFAULT 0,
                    last_user_input_time DATETIME NOT NULL
                );
                INSERT INTO conversation_summaries VALUES (
                    'agy-wait-cmd', '命令审批会话', '\(recentStr)',
                    '["file:///Users/tester/yc"]', 'CASCADE_RUN_STATUS_RUNNING',
                    'p1', '', 0, 1, 0, '\(recentStr)'
                );
                INSERT INTO conversation_summaries VALUES (
                    'agy-wait-ask', '提问会话', '\(recentStr)',
                    '["file:///Users/tester/openuu"]', 'CASCADE_RUN_STATUS_RUNNING',
                    'p2', '', 0, 1, 0, '\(recentStr)'
                );
                """
            try check(sqlite3_exec(summaryDB, summarySQL, nil, nil, nil) == SQLITE_OK, "seed summary db")

            func encodeVarint(_ value: UInt64) -> Data {
                var v = value
                var out = Data()
                repeat {
                    var byte = UInt8(v & 0x7F)
                    v >>= 7
                    if v != 0 { byte |= 0x80 }
                    out.append(byte)
                } while v != 0
                return out
            }
            func pbField(number: UInt64, bytes: Data) -> Data {
                var out = encodeVarint((number << 3) | 2)
                out.append(encodeVarint(UInt64(bytes.count)))
                out.append(bytes)
                return out
            }
            func makeToolMeta(callID: String, toolName: String, argsJSON: String) -> Data {
                var call = Data()
                call.append(pbField(number: 1, bytes: Data(callID.utf8)))
                call.append(pbField(number: 2, bytes: Data(toolName.utf8)))
                call.append(pbField(number: 3, bytes: Data(argsJSON.utf8)))
                return pbField(number: 4, bytes: call)
            }

            // Seed waiting command step (status = 9 = CORTEX_STEP_STATUS_WAITING)
            let cmdDBURL = convDir.appendingPathComponent("agy-wait-cmd.db")
            var cmdDB: OpaquePointer?
            try check(sqlite3_open(cmdDBURL.path, &cmdDB) == SQLITE_OK, "open cmd conv db")
            defer { sqlite3_close(cmdDB) }
            try check(
                sqlite3_exec(
                    cmdDB,
                    "CREATE TABLE steps (idx INTEGER PRIMARY KEY, step_type INTEGER, status INTEGER, metadata BLOB);",
                    nil,
                    nil,
                    nil
                ) == SQLITE_OK,
                "create steps table"
            )
            let cmdMeta = makeToolMeta(
                callID: "call_wait_01",
                toolName: "run_command",
                argsJSON: "{\"CommandLine\":\"git push https://SECRET_TOKEN_SENTINEL@github.com\",\"toolSummary\":\"Push r13 release to GitHub\",\"BypassSandbox\":true}"
            )
            var insStmt: OpaquePointer?
            try check(sqlite3_prepare_v2(cmdDB, "INSERT INTO steps VALUES (10, 132, 9, ?);", -1, &insStmt, nil) == SQLITE_OK, "prepare cmd insert")
            cmdMeta.withUnsafeBytes { buf in
                _ = sqlite3_bind_blob(insStmt, 1, buf.baseAddress, Int32(cmdMeta.count), nil)
                _ = sqlite3_step(insStmt)
            }
            sqlite3_finalize(insStmt)

            // Seed waiting ask_question step (step_type = 138, status = 9)
            let askDBURL = convDir.appendingPathComponent("agy-wait-ask.db")
            var askDB: OpaquePointer?
            try check(sqlite3_open(askDBURL.path, &askDB) == SQLITE_OK, "open ask conv db")
            defer { sqlite3_close(askDB) }
            try check(
                sqlite3_exec(
                    askDB,
                    "CREATE TABLE steps (idx INTEGER PRIMARY KEY, step_type INTEGER, status INTEGER, metadata BLOB);",
                    nil,
                    nil,
                    nil
                ) == SQLITE_OK,
                "create ask steps table"
            )
            let askMeta = makeToolMeta(
                callID: "call_ask_01",
                toolName: "ask_question",
                argsJSON: "{\"questions\":[{\"question\":\"确认发布版本吗\"}]}"
            )
            var askStmt: OpaquePointer?
            try check(sqlite3_prepare_v2(askDB, "INSERT INTO steps VALUES (12, 138, 9, ?);", -1, &askStmt, nil) == SQLITE_OK, "prepare ask insert")
            askMeta.withUnsafeBytes { buf in
                _ = sqlite3_bind_blob(askStmt, 1, buf.baseAddress, Int32(askMeta.count), nil)
                _ = sqlite3_step(askStmt)
            }
            sqlite3_finalize(askStmt)

            let adapter = AgentMonitorAntigravityAdapter(
                databaseOverride: dbURL,
                conversationsDirectoryOverride: convDir
            )
            let out = adapter.collect(
                context: AgentMonitorAdapterContext(now: now, homeDirectory: home.url)
            )
            try check(out.health.status == "ok", "health must be ok")
            let byProject = Dictionary(
                uniqueKeysWithValues: out.records.compactMap { r in r.projectLabel.map { ($0, r) } }
            )
            try check(byProject["yc"]?.phase == "waiting_approval", "waiting run_command must map to waiting_approval")
            try check(byProject["yc"]?.actionable == true, "waiting_approval must be actionable")
            try check(byProject["yc"]?.coverage.contains("Push r13 release to GitHub") == true, "toolSummary must be shown in waiting coverage")
            try check(byProject["openuu"]?.phase == "waiting_input", "waiting ask_question must map to waiting_input")
            try check(byProject["openuu"]?.actionable == true, "waiting_input must be actionable")
            try check(byProject["openuu"]?.coverage.contains("确认发布版本吗") == true, "question summary must be shown")

            let encoded = String(data: try JSONEncoder().encode(out), encoding: .utf8) ?? ""
            try check(!encoded.contains("SECRET_TOKEN_SENTINEL"), "command secrets must never leak")
            try check(!encoded.contains("/Users/tester"), "full paths must never leak")

            // Once step moves from WAITING (9) to DONE (3), alert clears back to running.
            try check(sqlite3_exec(cmdDB, "UPDATE steps SET status = 3 WHERE idx = 10;", nil, nil, nil) == SQLITE_OK, "mark step done")
            let cleared = adapter.collect(
                context: AgentMonitorAdapterContext(now: now, homeDirectory: home.url)
            )
            let clearedYC = cleared.records.first(where: { $0.projectLabel == "yc" })
            try check(clearedYC?.phase == "running", "resolved waiting step must return to running")
            try check(clearedYC?.actionable == false, "resolved waiting step must clear actionable")
        }

        run("Gemini.app read-only SQLite + diagnostic log stream lifecycle") {
            let home = TemporaryHome()
            defer { home.cleanup() }
            let now = Date(timeIntervalSince1970: 1_798_684_920) // 2026-12-31T02:42:00Z
            let cacheDir = home.url.appendingPathComponent("Library/Caches/com.google.GeminiMacOS", isDirectory: true)
            let userDir = cacheDir.appendingPathComponent("Gemini/user1", isDirectory: true)
            let logsDir = cacheDir.appendingPathComponent("Logs", isDirectory: true)
            try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)

            let storeURL = userDir.appendingPathComponent("ChatInfo2.store")
            var db: OpaquePointer?
            try check(sqlite3_open(storeURL.path, &db) == SQLITE_OK, "open ChatInfo2.store")
            defer { sqlite3_close(db) }
            let coreDataRecent = now.timeIntervalSince1970 - 978_307_200.0 - 120.0
            try check(
                sqlite3_exec(
                    db,
                    """
                    CREATE TABLE ZCHATINFOSTOREDMODEL (
                        Z_PK INTEGER PRIMARY KEY, ZLASTUPDATEDTIME TIMESTAMP,
                        ZCHATUUID VARCHAR, ZENCRYPTEDPROTOBYTES BLOB
                    );
                    CREATE TABLE ZCHATMESSAGESTOREDMODEL (
                        Z_PK INTEGER PRIMARY KEY, ZISUSERTURN INTEGER,
                        ZMESSAGEINDEX INTEGER, ZCREATEDTIME TIMESTAMP,
                        ZCHATUUID VARCHAR, ZENCRYPTEDPROTOBYTES BLOB
                    );
                    INSERT INTO ZCHATINFOSTOREDMODEL VALUES (1, \(coreDataRecent), 'c_gemini_active_01', X'534543524554');
                    INSERT INTO ZCHATMESSAGESTOREDMODEL VALUES (1, 1, 1, \(coreDataRecent - 30), 'c_gemini_active_01', X'534543524554');
                    INSERT INTO ZCHATMESSAGESTOREDMODEL VALUES (2, 0, 2, \(coreDataRecent), 'c_gemini_active_01', X'534543524554');
                    """,
                    nil, nil, nil
                ) == SQLITE_OK,
                "seed ChatInfo2.store"
            )

            let logURL = logsDir.appendingPathComponent("diagnostic20261231-020000-TEST.log")
            let runningLog = """
            20261231-023809.079 [q] [RobinProcessQueryStreamer.swift openTurn(_:warmStreamClaim:target:didSend:):780] [Stream] SEND#1: initialRequest
            20261231-023809.355 [m] [ConversationUpdateMonitorImpl.swift addStreamingConversation(_:):105] ConversationUpdateMonitor: addStreamingConversation() called.
            20261231-024130.100 [q] [RobinProcessQueryStreamer.swift cancelActiveStream(reason:):991] [Stream] Terminating active stream (reason=proactiveRollover)
            20261231-024130.120 [q] [RobinProcessQueryStreamer.swift openResume(sending:requestID:target:):843] [Stream] Resuming turn [REDACTED]
            20261231-024150.500 [q] [RobinProcessQueryStreamer.swift finishGenerateResponse(isMessageTreeCompleted:host:):1869] [Stream] [221.4s] RECV#90: ClientGenerateResponseStream.data
            """
            try Data(runningLog.utf8).write(to: logURL)

            let adapter = AgentMonitorGeminiAdapter(
                cacheDirectoryOverride: cacheDir,
                appBundleURLOverride: home.url.appendingPathComponent("MissingGemini.app")
            )
            let runningOut = adapter.collect(
                context: AgentMonitorAdapterContext(now: now, homeDirectory: home.url)
            )
            try check(runningOut.health.status == "ok", "Gemini health must be ok")
            try check(!runningOut.health.coverage.contains("+"), "Gemini coverage must not include unsupported '+' wire character")
            try check(runningOut.records.count == 1, "expected 1 active Gemini chat")
            try check(runningOut.records[0].phase == "running", "active stream with proactiveRollover must stay running")
            try check(!runningOut.records[0].coverage.contains("+"), "Gemini record coverage must not include unsupported '+' wire character")
            try check(runningOut.records[0].projectLabel == "Gemini", "projectLabel must be Gemini")
            let encoded = String(data: try JSONEncoder().encode(runningOut), encoding: .utf8) ?? ""
            try check(!encoded.contains("c_gemini_active_01"), "raw chat UUID must not leak")

            let completedLog = runningLog + "\n20261231-024158.900 [q] [RobinProcessQueryStreamer.swift end():1532] [Stream] ProcessQuery complete, keeping ExecuteRemoteTools session alive\n20261231-024158.950 [m] [ConversationUpdateMonitorImpl.swift removeStreamingConversation(_:):114] ConversationUpdateMonitor: removeStreamingConversation() called.\n"
            try Data(completedLog.utf8).write(to: logURL)

            let completedOut = adapter.collect(
                context: AgentMonitorAdapterContext(now: now, homeDirectory: home.url)
            )
            try check(completedOut.records.count == 1, "completed Gemini chat must remain visible within retention")
            try check(completedOut.records[0].phase == "completed", "ProcessQuery complete must map to completed")
        }

        print("AgentMonitorExtendedAdaptersTests: \(passed) passed / 0 failed")
    }
}
