import CryptoKit
import Foundation
import SQLite3

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

private func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() {
        throw TestFailure(description: message)
    }
}

private func requireEqual<T: Equatable>(
    _ actual: T,
    _ expected: T,
    _ message: String
) throws {
    if actual != expected {
        throw TestFailure(description: "\(message): expected \(expected), got \(actual)")
    }
}

private struct FixtureDatabase {
    let directory: URL
    let url: URL

    init(label: String, schema: String, statements: [String]) throws {
        let directory = URL(
            fileURLWithPath: "/private/tmp/openuu-codex-metadata-\(label)-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        self.directory = directory
        self.url = directory.appendingPathComponent("state_5.sqlite")
        try Self.execute(url: url, sql: schema)
        for statement in statements {
            try Self.execute(url: url, sql: statement)
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    static func execute(url: URL, sql: String) throws {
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
            throw TestFailure(description: "failed to open fixture database")
        }
        defer {
            sqlite3_close(database)
        }
        var errorMessage: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(database, sql, nil, nil, &errorMessage) == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? "unknown sqlite error"
            sqlite3_free(errorMessage)
            throw TestFailure(description: "fixture sqlite error: \(message)")
        }
    }
}

private let standardSchema = """
    CREATE TABLE threads (
        id TEXT PRIMARY KEY,
        rollout_path TEXT NOT NULL DEFAULT '',
        cwd TEXT NOT NULL DEFAULT '',
        title TEXT NOT NULL DEFAULT '',
        name TEXT,
        first_user_message TEXT NOT NULL DEFAULT '',
        preview TEXT NOT NULL DEFAULT '',
        thread_source TEXT NOT NULL DEFAULT '',
        agent_nickname TEXT,
        agent_role TEXT,
        project_id TEXT
    );
    CREATE TABLE projects (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        metadata TEXT NOT NULL DEFAULT '{}',
        position INTEGER NOT NULL DEFAULT 0,
        created_at_ms INTEGER NOT NULL DEFAULT 1,
        updated_at_ms INTEGER NOT NULL DEFAULT 1
    );
    CREATE TABLE project_roots (
        project_id TEXT NOT NULL,
        position INTEGER NOT NULL DEFAULT 0,
        path TEXT NOT NULL,
        PRIMARY KEY (project_id, position)
    );
    """

private func sqlString(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
}

private func threadInsert(
    id: String,
    rolloutPath: String,
    cwd: String,
    title: String,
    name: String?,
    firstUserMessage: String = "SECRET_PROMPT_MUST_NOT_LEAK",
    preview: String = "SECRET_PREVIEW_MUST_NOT_LEAK",
    threadSource: String = "",
    agentNickname: String? = nil,
    agentRole: String? = nil,
    projectID: String? = nil
) -> String {
    let nameSQL = name.map(sqlString) ?? "NULL"
    let nicknameSQL = agentNickname.map(sqlString) ?? "NULL"
    let roleSQL = agentRole.map(sqlString) ?? "NULL"
    let projectSQL = projectID.map(sqlString) ?? "NULL"
    return """
        INSERT INTO threads
            (id, rollout_path, cwd, title, name, first_user_message, preview,
             thread_source, agent_nickname, agent_role, project_id)
        VALUES (
            \(sqlString(id)),
            \(sqlString(rolloutPath)),
            \(sqlString(cwd)),
            \(sqlString(title)),
            \(nameSQL),
            \(sqlString(firstUserMessage)),
            \(sqlString(preview)),
            \(sqlString(threadSource)),
            \(nicknameSQL),
            \(roleSQL),
            \(projectSQL)
        );
        """
}

private func independentCanonicalSessionID(stem: String) -> String {
    let digest = SHA256.hash(data: Data("session|\(stem)".utf8))
    return "session:" + digest.prefix(16).map { String(format: "%02x", $0) }.joined()
}

private func testNameTitlePriorityAndNoContentFallback() throws {
    let stem = "rollout-2026-12-24T03-04-05-11111111-2222-3333-4444-555555555555"
    let rolloutPath = "/private/not/sent/2026/12/24/\(stem).jsonl"
    let fixture = try FixtureDatabase(
        label: "priority",
        schema: standardSchema,
        statements: [
            "INSERT INTO projects VALUES ('p1','Alpha 项目','{}',0,1,1);",
            "INSERT INTO project_roots VALUES ('p1',0,'/Users/demo/workspace/alpha');",
            threadInsert(
                id: "11111111-2222-3333-4444-555555555555",
                rolloutPath: rolloutPath,
                cwd: "/Users/demo/workspace/alpha/packages/app",
                title: "Title should lose to explicit name",
                name: "  修复\t登录\n流程  "
            ),
            threadInsert(
                id: "title-only",
                rolloutPath: "/private/rollout-title-only.jsonl",
                cwd: "/Users/demo/workspace/alpha",
                title: "  Add\tsearch\nand filters  ",
                name: "   ",
                firstUserMessage: "  Add\tsearch\nand filters  "
            ),
            threadInsert(
                id: "no-name-title",
                rolloutPath: "/private/rollout-none.jsonl",
                cwd: "/Users/demo/workspace/alpha",
                title: "   ",
                name: nil
            ),
            threadInsert(
                id: "punctuated-name",
                rolloutPath: "/private/rollout-punctuated.jsonl",
                cwd: "/Users/demo/workspace/alpha",
                title: "ignored title",
                name: "Fix <login> \"now\" 'and' `retry`"
            ),
        ]
    )
    defer {
        fixture.remove()
    }

    let store = AgentMonitorCodexMetadataStore(databaseURL: fixture.url)
    let canonical = independentCanonicalSessionID(stem: stem)
    try requireEqual(
        AgentMonitorCodexMetadataStore.canonicalSessionID(forSessionStem: stem),
        canonical,
        "canonical digest must match collector formula"
    )

    let byCanonical = store.metadata(forSessionIdentifier: canonical)
    try requireEqual(byCanonical?.projectName, "Alpha 项目", "project by root")
    try requireEqual(byCanonical?.taskName, "修复 登录 流程", "explicit name normalized")

    let byRawID = store.metadata(forSessionIdentifier: "11111111-2222-3333-4444-555555555555")
    try requireEqual(byRawID, byCanonical, "raw thread id lookup")
    let byStem = store.metadata(forSessionIdentifier: stem)
    try requireEqual(byStem, byCanonical, "rollout stem lookup")
    let byFilename = store.metadata(forSessionIdentifier: "\(stem).jsonl")
    try requireEqual(byFilename, byCanonical, "rollout filename lookup")

    let byTitle = store.metadata(forSessionIdentifier: "title-only")
    try requireEqual(byTitle?.projectName, "Alpha 项目", "project remains available without explicit name")
    try check(byTitle?.taskName == nil, "title matching first user message must never become task name")
    try check(
        !String(describing: byTitle).contains("Add search and filters"),
        "first user message must not leak through title"
    )

    let noTitle = store.metadata(forSessionIdentifier: "no-name-title")
    try requireEqual(noTitle?.projectName, "Alpha 项目", "project remains available without task title")
    try check(noTitle?.taskName == nil, "empty name/title must not fall back to prompt or preview")

    let punctuated = store.metadata(forSessionIdentifier: "punctuated-name")
    try requireEqual(
        punctuated?.taskName,
        "Fix login now and retry",
        "forbidden label punctuation is sanitized consistently"
    )
    try requireEqual(
        AgentMonitorCodexMetadataStore.validateDisplayLabel(punctuated?.taskName),
        .valid("Fix login now and retry"),
        "sanitized task label must pass projection validation"
    )

    let batch = store.metadata(
        forSessionIdentifiers: [canonical, "title-only", "absent", "  "]
    )
    try requireEqual(batch.count, 2, "batch lookup count")
    try check(batch["absent"] == nil, "absent key omitted")

    let metadataText = String(describing: byCanonical)
    for forbidden in [
        "/private/",
        "/Users/",
        "SECRET_PROMPT",
        "SECRET_PREVIEW",
        "Title should lose",
    ] {
        try check(!metadataText.contains(forbidden), "label metadata leaked \(forbidden)")
    }
}

private func testSanitizationAndUTF8Truncation() throws {
    for unsafe in [
        "/Users/alice/secret/project",
        "~/secret/project",
        "C:\\Users\\alice\\secret",
        "file:///Users/alice/secret",
        "https://internal.example/private/path",
        "Update /Users/alice/secret/file.swift",
        "Open C:\\Users\\alice\\secret.txt",
        "\\\\server\\share\\private",
        "open ../secrets/config",
        "\0hidden",
        "   \n\t ",
    ] {
        try check(
            AgentMonitorCodexMetadataStore.sanitizeLabel(unsafe) == nil,
            "unsafe path or blank label must be rejected"
        )
    }

    let separators = AgentMonitorCodexMetadataStore.sanitizeLabel(
        "  fix: login/logout\\retry\u{202E} now  "
    )
    try requireEqual(separators, "fix login logout retry now", "separators/control removed")
    for forbidden in ["/", "\\", ":", "\u{202E}", "\n", "\t"] {
        try check(!(separators ?? "").contains(forbidden), "separator leaked")
    }
    let family = AgentMonitorCodexMetadataStore.sanitizeLabel("发布 👨‍👩‍👧‍👦 版本")
    try requireEqual(family, "发布 👨‍👩‍👧‍👦 版本", "emoji grapheme sequence remains intact")
    let heart = AgentMonitorCodexMetadataStore.sanitizeLabel("修复 ❤️ 任务")
    try requireEqual(heart, "修复 ❤️ 任务", "emoji variation selector remains intact")
    try requireEqual(
        AgentMonitorCodexMetadataStore.validateDisplayLabel(heart),
        .valid("修复 ❤️ 任务"),
        "emoji variation selector must pass validation"
    )
    let punctuation = AgentMonitorCodexMetadataStore.sanitizeLabel(
        "Fix <login> \"now\" 'and' `retry`"
    )
    try requireEqual(
        punctuation,
        "Fix login now and retry",
        "forbidden punctuation is normalized to separators"
    )
    try check(
        AgentMonitorCodexMetadataStore.sanitizeLabel("<>\"'`") == nil,
        "punctuation-only label must become empty"
    )

    let long = "修复登录流程🚀" + String(repeating: "后续任务说明", count: 30)
    let truncated = AgentMonitorCodexMetadataStore.sanitizeLabel(
        long,
        maxUTF8Bytes: 60
    )
    let value = try {
        guard let truncated else {
            throw TestFailure(description: "long valid label should truncate, not disappear")
        }
        return truncated
    }()
    try check(value.utf8.count <= 60, "truncation must respect UTF-8 byte budget")
    try check(value.hasSuffix("…"), "truncation must be explicit")
    try check(value.hasPrefix("修复登录流程"), "truncation keeps readable prefix")
    try requireEqual(
        AgentMonitorCodexMetadataStore.validateDisplayLabel(value, maxUTF8Bytes: 60),
        .valid(value),
        "truncated label must still pass projection validation"
    )

    let tiny = AgentMonitorCodexMetadataStore.sanitizeLabel(
        "abcdef",
        maxUTF8Bytes: 2
    )
    try requireEqual(tiny, "ab", "tiny byte budget without overshoot")

    let consistencySamples: [(String, Int)] = [
        ("fix: login/logout\\retry\u{202E} now", 120),
        ("Fix <login> \"now\" 'and' `retry`", 120),
        ("发布 👨‍👩‍👧‍👦 版本", 120),
        ("修复登录流程🚀" + String(repeating: "后续任务说明", count: 30), 60),
        ("abcdef", 2),
    ]
    for (raw, limit) in consistencySamples {
        guard let sanitized = AgentMonitorCodexMetadataStore.sanitizeLabel(
            raw,
            maxUTF8Bytes: limit
        ) else {
            throw TestFailure(description: "expected sanitized label for \(raw)")
        }
        try requireEqual(
            AgentMonitorCodexMetadataStore.validateDisplayLabel(
                sanitized,
                maxUTF8Bytes: limit
            ),
            .valid(sanitized),
            "sanitized label must satisfy projection validation: \(raw)"
        )
    }
}

private func testProjectLongestPrefixAndFallback() throws {
    let fixture = try FixtureDatabase(
        label: "projects",
        schema: standardSchema,
        statements: [
            "INSERT INTO projects VALUES ('p-base','Monorepo','{}',0,1,1);",
            "INSERT INTO projects VALUES ('p-web','Web Client','{}',1,1,1);",
            "INSERT INTO projects VALUES ('p-bad','/Users/demo/secret-project','{}',2,1,1);",
            "INSERT INTO project_roots VALUES ('p-base',0,'/Users/demo/project/');",
            "INSERT INTO project_roots VALUES ('p-web',0,'/Users/demo/project/web');",
            "INSERT INTO project_roots VALUES ('p-bad',0,'/Users/demo/badroot');",
            threadInsert(
                id: "nested",
                rolloutPath: "/private/a.jsonl",
                cwd: "/Users/demo/project/web/tools",
                title: "nested",
                name: "Nested"
            ),
            threadInsert(
                id: "base",
                rolloutPath: "/private/b.jsonl",
                cwd: "/Users/demo/project/server",
                title: "base",
                name: "Base"
            ),
            threadInsert(
                id: "boundary",
                rolloutPath: "/private/c.jsonl",
                cwd: "/Users/demo/project/web-two/src",
                title: "boundary",
                name: "Boundary"
            ),
            threadInsert(
                id: "outside-base",
                rolloutPath: "/private/c2.jsonl",
                cwd: "/Users/demo/projects/web-two/src",
                title: "outside",
                name: "Outside"
            ),
            threadInsert(
                id: "basename",
                rolloutPath: "/private/d.jsonl",
                cwd: "/Users/demo/unregistered/toolbox/",
                title: "fallback",
                name: "Fallback"
            ),
            threadInsert(
                id: "unsafe-project",
                rolloutPath: "/private/e.jsonl",
                cwd: "/Users/demo/badroot/child",
                title: "unsafe",
                name: "Unsafe project"
            ),
            threadInsert(
                id: "root-only",
                rolloutPath: "/private/f.jsonl",
                cwd: "/",
                title: "root",
                name: "Root"
            ),
        ]
    )
    defer {
        fixture.remove()
    }

    let store = AgentMonitorCodexMetadataStore(databaseURL: fixture.url)
    try requireEqual(
        store.metadata(forSessionIdentifier: "nested")?.projectName,
        "Web Client",
        "longest root wins"
    )
    try requireEqual(
        store.metadata(forSessionIdentifier: "base")?.projectName,
        "Monorepo",
        "parent root matches descendants"
    )
    try requireEqual(
        store.metadata(forSessionIdentifier: "boundary")?.projectName,
        "Monorepo",
        "sibling web-two path must not match the web root"
    )
    try requireEqual(
        store.metadata(forSessionIdentifier: "outside-base")?.projectName,
        "src",
        "unregistered path falls back to cwd basename"
    )
    try requireEqual(
        store.metadata(forSessionIdentifier: "basename")?.projectName,
        "toolbox",
        "trailing slash basename fallback"
    )
    try requireEqual(
        store.metadata(forSessionIdentifier: "unsafe-project")?.projectName,
        "child",
        "unsafe project name falls back to cwd basename"
    )
    try check(
        store.metadata(forSessionIdentifier: "root-only")?.projectName == nil,
        "filesystem root must not become a label"
    )
}

private func testExplicitProjectAssociationAndSubagentNames() throws {
    let fixture = try FixtureDatabase(
        label: "associations",
        schema: standardSchema,
        statements: [
            "INSERT INTO projects VALUES ('p-base','Base Workspace','{}',0,1,1);",
            "INSERT INTO projects VALUES ('p-web','Web Client','{}',1,1,1);",
            "INSERT INTO projects VALUES ('p-explicit','Explicit Project','{}',2,1,1);",
            "INSERT INTO project_roots VALUES ('p-base',0,'/Users/demo/workspace');",
            "INSERT INTO project_roots VALUES ('p-web',0,'/Users/demo/workspace/web');",
            threadInsert(
                id: "project-linked",
                rolloutPath: "/private/linked.jsonl",
                cwd: "/Users/demo/workspace/web/apps",
                title: "ignored linked title",
                name: "Linked task",
                projectID: "p-explicit"
            ),
            threadInsert(
                id: "missing-project",
                rolloutPath: "/private/missing-link.jsonl",
                cwd: "/Users/demo/workspace/web/apps",
                title: "ignored missing title",
                name: "Missing link",
                projectID: "p-missing"
            ),
            threadInsert(
                id: "sub-nickname",
                rolloutPath: "/private/sub-nickname.jsonl",
                cwd: "/Users/demo/workspace/web",
                title: "SECRET_SUB_PROMPT",
                name: nil,
                firstUserMessage: "SECRET_SUB_PROMPT",
                threadSource: "subagent",
                agentNickname: "Pascal",
                agentRole: "worker"
            ),
            threadInsert(
                id: "sub-role",
                rolloutPath: "/private/sub-role.jsonl",
                cwd: "/Users/demo/workspace/web",
                title: "SECRET_ROLE_PROMPT",
                name: "",
                firstUserMessage: "SECRET_ROLE_PROMPT",
                threadSource: " SubAgent ",
                agentNickname: "   ",
                agentRole: "explorer"
            ),
            threadInsert(
                id: "sub-unsafe-nickname",
                rolloutPath: "/private/sub-unsafe.jsonl",
                cwd: "/Users/demo/workspace/web",
                title: "ignored unsafe title",
                name: nil,
                threadSource: "subagent",
                agentNickname: "/Users/demo/secret/nickname",
                agentRole: "reviewer"
            ),
            threadInsert(
                id: "sub-none",
                rolloutPath: "/private/sub-none.jsonl",
                cwd: "/Users/demo/workspace/web",
                title: "SECRET_NONE_PROMPT",
                name: nil,
                firstUserMessage: "SECRET_NONE_PROMPT",
                threadSource: "subagent"
            ),
            threadInsert(
                id: "sub-explicit-name",
                rolloutPath: "/private/sub-explicit.jsonl",
                cwd: "/Users/demo/workspace/web",
                title: "ignored title",
                name: "Custom Name",
                threadSource: "subagent",
                agentNickname: "Pascal",
                agentRole: "worker"
            ),
            threadInsert(
                id: "user-nickname-only",
                rolloutPath: "/private/user-nickname.jsonl",
                cwd: "/Users/demo/workspace/web",
                title: "SECRET_USER_PROMPT",
                name: nil,
                firstUserMessage: "SECRET_USER_PROMPT",
                threadSource: "user",
                agentNickname: "Pascal",
                agentRole: "worker"
            ),
        ]
    )
    defer {
        fixture.remove()
    }

    let store = AgentMonitorCodexMetadataStore(databaseURL: fixture.url)

    let linked = store.metadata(forSessionIdentifier: "project-linked")
    try requireEqual(linked?.projectName, "Explicit Project", "project_id association beats root/cwd inference")
    try requireEqual(linked?.taskName, "Linked task", "explicit thread name remains")

    let missing = store.metadata(forSessionIdentifier: "missing-project")
    try requireEqual(missing?.projectName, "Web Client", "missing project association falls back to root")

    try requireEqual(
        store.metadata(forSessionIdentifier: "sub-nickname")?.taskName,
        "Pascal",
        "subagent nickname is used when name is absent"
    )
    try requireEqual(
        store.metadata(forSessionIdentifier: "sub-role")?.taskName,
        "explorer",
        "subagent role is used when nickname is absent"
    )
    try requireEqual(
        store.metadata(forSessionIdentifier: "sub-unsafe-nickname")?.taskName,
        "reviewer",
        "unsafe nickname falls back to safe role"
    )
    try check(
        store.metadata(forSessionIdentifier: "sub-none")?.taskName == nil,
        "subagent without name/nickname/role must stay on alias"
    )
    try requireEqual(
        store.metadata(forSessionIdentifier: "sub-explicit-name")?.taskName,
        "Custom Name",
        "explicit thread name beats subagent nickname"
    )
    try check(
        store.metadata(forSessionIdentifier: "user-nickname-only")?.taskName == nil,
        "non-subagent rows must not borrow subagent nickname"
    )

    let allMetadata = [
        linked,
        missing,
        store.metadata(forSessionIdentifier: "sub-nickname"),
        store.metadata(forSessionIdentifier: "sub-role"),
        store.metadata(forSessionIdentifier: "sub-unsafe-nickname"),
        store.metadata(forSessionIdentifier: "sub-none"),
        store.metadata(forSessionIdentifier: "sub-explicit-name"),
        store.metadata(forSessionIdentifier: "user-nickname-only"),
    ]
    let serialized = String(describing: allMetadata)
    for forbidden in [
        "/Users/demo",
        "/private/",
        "SECRET_SUB_PROMPT",
        "SECRET_ROLE_PROMPT",
        "SECRET_NONE_PROMPT",
        "SECRET_USER_PROMPT",
        "ignored linked title",
        "ignored unsafe title",
    ] {
        try check(!serialized.contains(forbidden), "metadata leaked \(forbidden)")
    }
}

private func testMissingCorruptAndLegacySchema() throws {
    let missingURL = URL(
        fileURLWithPath: "/private/tmp/openuu-codex-metadata-missing-\(UUID().uuidString).sqlite"
    )
    let missingStore = AgentMonitorCodexMetadataStore(databaseURL: missingURL)
    try check(
        missingStore.metadata(forSessionIdentifier: "none")
            == nil,
        "missing database must be empty"
    )
    try check(
        missingStore.metadata(forSessionIdentifiers: ["none"]).isEmpty,
        "missing database batch must be empty"
    )

    let corruptDirectory = URL(
        fileURLWithPath: "/private/tmp/openuu-codex-metadata-corrupt-\(UUID().uuidString)",
        isDirectory: true
    )
    try FileManager.default.createDirectory(
        at: corruptDirectory,
        withIntermediateDirectories: true
    )
    defer {
        try? FileManager.default.removeItem(at: corruptDirectory)
    }
    let corruptURL = corruptDirectory.appendingPathComponent("state_5.sqlite")
    try Data("not a sqlite database".utf8).write(to: corruptURL)
    let corruptStore = AgentMonitorCodexMetadataStore(databaseURL: corruptURL)
    try check(
        corruptStore.metadata(forSessionIdentifiers: ["none"]).isEmpty,
        "corrupt database must degrade to empty metadata"
    )

    let legacySchema = """
        CREATE TABLE threads (
            id TEXT PRIMARY KEY,
            rollout_path TEXT,
            cwd TEXT,
            title TEXT
        );
        """
    let legacyFixture = try FixtureDatabase(
        label: "legacy",
        schema: legacySchema,
        statements: [
            """
            INSERT INTO threads (id, rollout_path, cwd, title)
            VALUES ('legacy', '/private/rollout-legacy.jsonl', '/Volumes/work/Legacy Project', 'Legacy task');
            """
        ]
    )
    defer {
        legacyFixture.remove()
    }
    let legacyBytesBefore = try Data(contentsOf: legacyFixture.url)
    let legacyStore = AgentMonitorCodexMetadataStore(databaseURL: legacyFixture.url)
    let legacy = legacyStore.metadata(forSessionIdentifier: "legacy")
    try requireEqual(legacy?.projectName, "Legacy Project", "legacy project basename")
    try check(
        legacy?.taskName == nil,
        "legacy title must not become a task label without an explicit name"
    )
    let legacyBytesAfter = try Data(contentsOf: legacyFixture.url)
    try check(legacyBytesBefore == legacyBytesAfter, "read-only lookup must not modify sqlite file")
}

private func testProjectionLabelValidation() throws {
    try requireEqual(
        AgentMonitorCodexMetadataStore.validateDisplayLabel(nil),
        .absent,
        "nil label"
    )
    try requireEqual(
        AgentMonitorCodexMetadataStore.validateDisplayLabel(""),
        .absent,
        "empty label"
    )
    try requireEqual(
        AgentMonitorCodexMetadataStore.validateDisplayLabel("   "),
        .absent,
        "blank label"
    )
    try requireEqual(
        AgentMonitorCodexMetadataStore.validateDisplayLabel("OpenUU"),
        .valid("OpenUU"),
        "plain label"
    )
    try requireEqual(
        AgentMonitorCodexMetadataStore.validateDisplayLabel("修复 审批 👨‍👩‍👧‍👦"),
        .valid("修复 审批 👨‍👩‍👧‍👦"),
        "unicode display label"
    )

    let invalidLabels = [
        " leading",
        "trailing ",
        "/Users/example/project",
        "C:/Users/example",
        "https://example.com/session",
        "foo/bar",
        "foo\\bar",
        "bad\nlabel",
        "bad\u{202E}label",
        "bad\"label",
        "bad'label",
        "bad`label",
        String(repeating: "任", count: 41),
    ]
    for label in invalidLabels {
        try requireEqual(
            AgentMonitorCodexMetadataStore.validateDisplayLabel(label),
            .invalid,
            "unsafe projection label: \(label)"
        )
    }
}

@main
private struct AgentMonitorCodexMetadataTestMain {
    static func main() {
        let tests: [(String, () throws -> Void)] = [
            ("explicit name only, lookup keys, and no prompt/title fallback", testNameTitlePriorityAndNoContentFallback),
            ("path rejection, sanitization, and UTF-8 byte truncation", testSanitizationAndUTF8Truncation),
            ("project longest-prefix matching and basename fallback", testProjectLongestPrefixAndFallback),
            ("explicit project association and subagent label fallbacks", testExplicitProjectAssociationAndSubagentNames),
            ("missing, corrupt, legacy schema, and read-only behavior", testMissingCorruptAndLegacySchema),
            ("projection label validation rejects unsafe values", testProjectionLabelValidation),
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
