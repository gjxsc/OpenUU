import CoreFoundation
import CryptoKit
import Darwin
import Foundation

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

private struct TestContext {
    let baseURL: URL
    let configDirectory: URL
}

private func require(
    _ condition: @autoclosure () -> Bool,
    _ message: String,
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    if !condition() {
        throw TestFailure(
            description: "\(file):\(line): \(message)"
        )
    }
}

private func requireEqual<T: Equatable>(
    _ actual: T,
    _ expected: T,
    _ field: String,
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    if actual != expected {
        throw TestFailure(
            description: "\(file):\(line): \(field): expected \(expected), got \(actual)"
        )
    }
}

private func XCTUnwrap<T>(
    _ value: T?,
    _ message: String,
    file: StaticString = #filePath,
    line: UInt = #line
) throws -> T {
    guard let value else {
        throw TestFailure(
            description: "\(file):\(line): unexpected nil: \(message)"
        )
    }
    return value
}

private func expectError<E: Error & Equatable>(
    _ expected: E,
    _ message: String,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ body: () throws -> Void
) throws {
    do {
        try body()
    } catch let error as E {
        try requireEqual(error, expected, message, file: file, line: line)
        return
    } catch {
        throw TestFailure(
            description: "\(file):\(line): \(message): unexpected \(error)"
        )
    }
    throw TestFailure(
        description: "\(file):\(line): \(message): expected \(expected), got no error"
    )
}

private func fixtureURL(
    _ context: TestContext,
    _ label: String,
    _ relativePath: String
) throws -> URL {
    let root = context.baseURL.appendingPathComponent(
        "fixtures/\(label)-\(UUID().uuidString)",
        isDirectory: true
    )
    try FileManager.default.createDirectory(
        at: root,
        withIntermediateDirectories: true
    )
    return root.appendingPathComponent(relativePath)
}

private func writeString(
    _ string: String,
    to url: URL,
    permissions: Int? = nil
) throws {
    try writeData(
        Data(string.utf8),
        to: url,
        permissions: permissions
    )
}

private func writeData(
    _ data: Data,
    to url: URL,
    permissions: Int? = nil
) throws {
    let manager = FileManager.default
    try manager.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try data.write(to: url, options: [])
    if let permissions {
        try manager.setAttributes(
            [.posixPermissions: permissions],
            ofItemAtPath: url.path
        )
    }
}

private func jsonObject(
    _ data: Data
) throws -> [String: Any] {
    let object = try JSONSerialization.jsonObject(
        with: data,
        options: []
    )
    return try XCTUnwrap(
        object as? [String: Any],
        "JSON object"
    )
}

private func posixMode(
    _ url: URL
) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(
        atPath: url.path
    )
    let number = try XCTUnwrap(
        attributes[.posixPermissions] as? NSNumber,
        "posix permissions for \(url.path)"
    )
    return number.intValue & 0o777
}

private func sha256Hex(
    _ data: Data
) -> String {
    SHA256.hash(data: data)
        .map { String(format: "%02x", $0) }
        .joined()
}

private func managedCommands(
    inGroups groups: [Any]
) -> [String] {
    var commands: [String] = []
    for entry in groups {
        guard let group = entry as? [String: Any],
              let hooks = group["hooks"] as? [Any] else {
            continue
        }
        for rawHook in hooks {
            guard let hook = rawHook as? [String: Any],
                  let command = hook["command"] as? String,
                  command.contains("--agent-monitor-hook") else {
                continue
            }
            commands.append(command)
        }
    }
    return commands
}

private func managedHooks(
    inGroups groups: [Any]
) -> [[String: Any]] {
    var hooks: [[String: Any]] = []
    for entry in groups {
        guard let group = entry as? [String: Any],
              let rawHooks = group["hooks"] as? [Any] else {
            continue
        }
        for rawHook in rawHooks {
            guard let hook = rawHook as? [String: Any],
                  let command = hook["command"] as? String,
                  command.contains("--agent-monitor-hook") else {
                continue
            }
            hooks.append(hook)
        }
    }
    return hooks
}

private struct ParsedTomlBlock {
    var values: [String: String] = [:]
}

private func parseSimpleTomlBlocks(
    _ text: String
) -> [ParsedTomlBlock] {
    var blocks: [ParsedTomlBlock] = []
    var current: ParsedTomlBlock?
    for rawLine in text.split(
        separator: "\n",
        omittingEmptySubsequences: false
    ) {
        let line = String(rawLine)
        let trimmed = line.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        if trimmed == "[[hooks]]" {
            if let current {
                blocks.append(current)
            }
            current = ParsedTomlBlock()
            continue
        }
        if trimmed.hasPrefix("[") {
            if let current {
                blocks.append(current)
            }
            current = nil
            continue
        }
        guard current != nil,
              let equals = trimmed.firstIndex(of: "=") else {
            continue
        }
        let key = trimmed[..<equals]
            .trimmingCharacters(in: .whitespaces)
        let rawValue = trimmed[trimmed.index(after: equals)...]
            .trimmingCharacters(in: .whitespaces)
        current?.values[key] = String(rawValue)
    }
    if let current {
        blocks.append(current)
    }
    return blocks
}

private func decodedTomlScalar(
    _ raw: String
) -> String {
    if raw.hasPrefix("\""),
       let data = raw.data(using: .utf8),
       let decoded = try? JSONDecoder().decode(
           String.self,
           from: data
       ) {
        return decoded
    }
    if raw.hasPrefix("'"), raw.hasSuffix("'"), raw.count >= 2 {
        return String(raw.dropFirst().dropLast())
    }
    return raw
}

private func textContains(
    _ haystack: String,
    _ needle: String
) -> Bool {
    haystack.range(of: needle) != nil
}

private func testConfigPathsAndCommands(
    _ context: TestContext
) throws {
    let home = context.baseURL.appendingPathComponent(
        "home-\(UUID().uuidString)",
        isDirectory: true
    )
    try FileManager.default.createDirectory(
        at: home,
        withIntermediateDirectories: true
    )
    let expected: [(AgentMonitorSource, String)] = [
        (.antigravity, ".gemini/config/hooks.json"),
        (.zcode, ".zcode/cli/config.json"),
        (.minimaxCode, ".minimax/hooks.json"),
        (.kimiCode, ".kimi-code/config.toml"),
        (.cursor, ".cursor/hooks.json"),
        (.trae, ".trae-cn/hooks.json"),
        (.codebuddy, ".codebuddy/settings.json"),
    ]
    try requireEqual(
        AgentMonitorHookConfigInstaller.supportedSources,
        expected.map(\.0),
        "supported sources"
    )
    for (source, path) in expected {
        let url = try XCTUnwrap(
            AgentMonitorHookConfigInstaller.configURL(
                for: source,
                homeDirectory: home,
                environment: [:]
            ),
            "config URL for \(source)"
        )
        try requireEqual(
            url.path,
            home.appendingPathComponent(path).path,
            "\(source.rawValue) config path"
        )
        let command = AgentMonitorHookConfigInstaller.currentCommand(
            for: source
        )
        try require(
            command.hasSuffix(" --agent-monitor-hook \(source.rawValue)"),
            "\(source.rawValue) command suffix"
        )
        let status = AgentMonitorHookConfigInstaller.status(
            for: source,
            configURL: url
        )
        try require(!status.isInstalled, "\(source.rawValue) starts uninstalled")
        try requireEqual(status.configURL, url, "status config URL")
    }
    try require(
        AgentMonitorHookConfigInstaller.configURL(
            for: .workbuddy,
            homeDirectory: home,
            environment: [:]
        ) == nil,
        "unsupported source must have no hook config URL"
    )

    let kimiOverride = context.baseURL.appendingPathComponent(
        "Kimi Custom Home",
        isDirectory: true
    )
    let codebuddyOverride = context.baseURL.appendingPathComponent(
        "CodeBuddy Config",
        isDirectory: true
    )
    let overriddenKimi = try XCTUnwrap(
        AgentMonitorHookConfigInstaller.configURL(
            for: .kimiCode,
            homeDirectory: home,
            environment: ["KIMI_CODE_HOME": kimiOverride.path]
        ),
        "Kimi override"
    )
    try requireEqual(
        overriddenKimi.path,
        kimiOverride.appendingPathComponent("config.toml").path,
        "Kimi override path"
    )
    let overriddenCodeBuddy = try XCTUnwrap(
        AgentMonitorHookConfigInstaller.configURL(
            for: .codebuddy,
            homeDirectory: home,
            environment: ["CODEBUDDY_CONFIG_DIR": codebuddyOverride.path]
        ),
        "CodeBuddy override"
    )
    try requireEqual(
        overriddenCodeBuddy.path,
        codebuddyOverride.appendingPathComponent("settings.json").path,
        "CodeBuddy override path"
    )
}

private func testZCodeInstallUninstallAndState(
    _ context: TestContext
) throws {
    let target = try fixtureURL(
        context,
        "zcode",
        ".zcode/cli/config.json"
    )
    let original = """
    {
      "custom_top": {"keep": true},
      "hooks": {
        "enabled": false,
        "SessionStart": [
          {
            "matcher": "keep-matcher",
            "hooks": [
              {"type": "command", "command": "echo keep", "timeout": 7}
            ]
          }
        ],
        "CustomEvent": [
          {"hooks": [{"type": "command", "command": "echo custom"}]}
        ]
      }
    }
    """
    try writeString(original, to: target, permissions: 0o640)
    let originalData = try Data(contentsOf: target)
    let preview = try AgentMonitorHookConfigInstaller.previewInstall(
        for: .zcode,
        configURL: target,
        now: Date(timeIntervalSince1970: 1_800_000_100)
    )
    try require(preview.changed, "ZCode install must change config")
    try requireEqual(preview.addedCount, 4, "ZCode added count")
    try requireEqual(preview.removedCount, 0, "ZCode removed count")
    try requireEqual(
        preview.beforeSHA256,
        sha256Hex(originalData),
        "ZCode before SHA"
    )
    try requireEqual(
        preview.afterSHA256,
        sha256Hex(preview.afterData),
        "ZCode after SHA"
    )
    let backupURL = try XCTUnwrap(
        preview.backupURL,
        "ZCode backup URL"
    )
    try require(
        backupURL.lastPathComponent.contains("zcode"),
        "backup filename includes source"
    )
    try require(
        backupURL.path.contains("agent-monitor-hook-backups"),
        "backup uses sibling directory"
    )
    try require(
        !FileManager.default.fileExists(atPath: backupURL.path),
        "preview must not create backup"
    )
    let previewTargetData = try Data(contentsOf: target)
    try require(
        previewTargetData == originalData,
        "preview must not modify target"
    )

    let installedRoot = try jsonObject(preview.afterData)
    try requireEqual(
        (installedRoot["custom_top"] as? [String: Any])?["keep"] as? Bool,
        true,
        "ZCode custom top-level key"
    )
    let installedHooks = try XCTUnwrap(
        installedRoot["hooks"] as? [String: Any],
        "ZCode hooks"
    )
    try requireEqual(
        installedHooks["enabled"] as? Bool,
        true,
        "ZCode enabled"
    )
    for event in [
        "SessionStart",
        "UserPromptSubmit",
        "PermissionRequest",
        "Stop",
    ] {
        let groups = try XCTUnwrap(
            installedHooks[event] as? [Any],
            "ZCode event \(event)"
        )
        let hooks = managedHooks(inGroups: groups)
        try requireEqual(hooks.count, 1, "ZCode managed hooks for \(event)")
        let hook = try XCTUnwrap(hooks.first, "ZCode hook for \(event)")
        try requireEqual(
            hook["type"] as? String,
            "command",
            "ZCode hook type"
        )
        try requireEqual(
            hook["command"] as? String,
            AgentMonitorHookConfigInstaller.currentCommand(for: .zcode),
            "ZCode hook command"
        )
        try requireEqual(hook["timeout"] as? Int, 5, "ZCode timeout")
        try require(
            hook.keys.sorted() == ["command", "timeout", "type"],
            "ZCode managed hook has only expected fields"
        )
    }
    let sessionGroups = try XCTUnwrap(
        installedHooks["SessionStart"] as? [Any],
        "ZCode SessionStart groups"
    )
    try requireEqual(
        sessionGroups.count,
        2,
        "ZCode preserves unrelated SessionStart group"
    )
    let customGroups = try XCTUnwrap(
        installedHooks["CustomEvent"] as? [Any],
        "ZCode custom event"
    )
    try requireEqual(customGroups.count, 1, "ZCode custom event preserved")

    try AgentMonitorHookConfigInstaller.apply(preview)
    let appliedData = try Data(contentsOf: target)
    try requireEqual(appliedData, preview.afterData, "ZCode applied data")
    try requireEqual(
        try Data(contentsOf: backupURL),
        originalData,
        "ZCode backup contents"
    )
    try requireEqual(
        try posixMode(backupURL),
        0o600,
        "backup file mode"
    )
    try requireEqual(
        try posixMode(backupURL.deletingLastPathComponent()),
        0o700,
        "backup directory mode"
    )
    try requireEqual(
        try posixMode(target),
        0o640,
        "existing target permissions preserved"
    )
    let stateURL = AgentMonitorApprovalPaths.configDirectory
        .appendingPathComponent("agent-monitor", isDirectory: true)
        .appendingPathComponent("hook-install-state.json")
    try require(
        FileManager.default.fileExists(atPath: stateURL.path),
        "ZCode install state is stored"
    )
    let installedStatus = AgentMonitorHookConfigInstaller.status(
        for: .zcode,
        configURL: target
    )
    try require(installedStatus.isInstalled, "ZCode status installed")

    let secondPreview = try AgentMonitorHookConfigInstaller.previewInstall(
        for: .zcode,
        configURL: target,
        now: Date(timeIntervalSince1970: 1_800_000_200)
    )
    try require(!secondPreview.changed, "ZCode install idempotent")
    try requireEqual(secondPreview.addedCount, 0, "ZCode second added")
    try requireEqual(secondPreview.backupURL, nil, "ZCode second backup")
    try requireEqual(
        secondPreview.afterData,
        appliedData,
        "ZCode unchanged bytes"
    )
    try AgentMonitorHookConfigInstaller.apply(secondPreview)

    let uninstall = try AgentMonitorHookConfigInstaller.previewUninstall(
        for: .zcode,
        configURL: target,
        now: Date(timeIntervalSince1970: 1_800_000_300)
    )
    try require(uninstall.changed, "ZCode uninstall changes config")
    try requireEqual(uninstall.removedCount, 4, "ZCode uninstall removed")
    let uninstallPreviewRoot = try jsonObject(uninstall.afterData)
    let uninstallPreviewHooks = try XCTUnwrap(
        uninstallPreviewRoot["hooks"] as? [String: Any],
        "ZCode uninstall preview hooks"
    )
    try requireEqual(
        uninstallPreviewHooks["enabled"] as? Bool,
        false,
        "ZCode preview restores disabled state"
    )
    try AgentMonitorHookConfigInstaller.apply(uninstall)
    let uninstalledRoot = try jsonObject(Data(contentsOf: target))
    let uninstalledHooks = try XCTUnwrap(
        uninstalledRoot["hooks"] as? [String: Any],
        "ZCode uninstalled hooks"
    )
    try requireEqual(
        uninstalledHooks["enabled"] as? Bool,
        false,
        "ZCode uninstall restores original false"
    )
    let remainingSession = try XCTUnwrap(
        uninstalledHooks["SessionStart"] as? [Any],
        "ZCode remaining SessionStart"
    )
    try requireEqual(
        remainingSession.count,
        1,
        "ZCode unrelated group remains"
    )
    try require(
        uninstalledHooks["UserPromptSubmit"] == nil
            && uninstalledHooks["PermissionRequest"] == nil
            && uninstalledHooks["Stop"] == nil,
        "ZCode created events cleaned"
    )
    try require(
        !FileManager.default.fileExists(atPath: stateURL.path),
        "ZCode restore state cleared after uninstall"
    )
    let uninstallTargetMode = try posixMode(target)
    try require(
        uninstallTargetMode == 0o640,
        "ZCode uninstall preserves target mode"
    )

    let missingEnabledTarget = try fixtureURL(
        context,
        "zcode-missing-enabled",
        ".zcode/cli/config.json"
    )
    try writeString(
        "{\"hooks\":{\"Keep\":true}}",
        to: missingEnabledTarget
    )
    let missingInstall = try AgentMonitorHookConfigInstaller.previewInstall(
        for: .zcode,
        configURL: missingEnabledTarget,
        now: Date(timeIntervalSince1970: 1_800_001_000)
    )
    try AgentMonitorHookConfigInstaller.apply(missingInstall)
    let missingInstallHooks = try XCTUnwrap(
        try jsonObject(Data(contentsOf: missingEnabledTarget))["hooks"]
            as? [String: Any],
        "missing-enabled installed hooks"
    )
    try requireEqual(
        missingInstallHooks["enabled"] as? Bool,
        true,
        "missing enabled set true"
    )
    let missingUninstall = try AgentMonitorHookConfigInstaller.previewUninstall(
        for: .zcode,
        configURL: missingEnabledTarget,
        now: Date(timeIntervalSince1970: 1_800_001_100)
    )
    try AgentMonitorHookConfigInstaller.apply(missingUninstall)
    let restoredHooks = try XCTUnwrap(
        try jsonObject(Data(contentsOf: missingEnabledTarget))["hooks"]
            as? [String: Any],
        "missing-enabled restored hooks"
    )
    try require(
        restoredHooks["enabled"] == nil,
        "missing enabled removed on uninstall"
    )
    try requireEqual(
        restoredHooks["Keep"] as? Bool,
        true,
        "unknown hooks key preserved"
    )

    let pureTarget = try fixtureURL(
        context,
        "zcode-pure",
        ".zcode/cli/config.json"
    )
    let purePreview = try AgentMonitorHookConfigInstaller.previewInstall(
        for: .zcode,
        configURL: pureTarget,
        now: Date(timeIntervalSince1970: 1_800_002_000)
    )
    try require(purePreview.changed, "missing ZCode config is created in preview")
    try require(
        !FileManager.default.fileExists(atPath: pureTarget.path),
        "preview does not create missing config"
    )
    try require(
        !FileManager.default.fileExists(
            atPath: pureTarget.deletingLastPathComponent().path
        ),
        "preview does not create missing parent"
    )
    try AgentMonitorHookConfigInstaller.apply(purePreview)
    try requireEqual(
        try posixMode(pureTarget),
        0o600,
        "new config file mode"
    )
    try requireEqual(
        try posixMode(pureTarget.deletingLastPathComponent()),
        0o700,
        "new config parent mode"
    )

    let staleTarget = try fixtureURL(
        context,
        "zcode-stale",
        ".zcode/cli/config.json"
    )
    let stalePreview = try AgentMonitorHookConfigInstaller.previewInstall(
        for: .zcode,
        configURL: staleTarget,
        now: Date(timeIntervalSince1970: 1_800_003_000)
    )
    try writeString("{\"changed\":true}", to: staleTarget)
    let changedBytes = try Data(contentsOf: staleTarget)
    try expectError(
        AgentMonitorHookConfigError.stalePreview,
        "stale install preview"
    ) {
        try AgentMonitorHookConfigInstaller.apply(stalePreview)
    }
    try requireEqual(
        try Data(contentsOf: staleTarget),
        changedBytes,
        "stale apply leaves target untouched"
    )

    let invalidTarget = try fixtureURL(
        context,
        "zcode-invalid",
        ".zcode/cli/config.json"
    )
    let invalidBytes = Data("{\"hooks\":".utf8)
    try writeData(invalidBytes, to: invalidTarget)
    try expectError(
        AgentMonitorHookConfigError.invalidJSON,
        "invalid ZCode install JSON"
    ) {
        _ = try AgentMonitorHookConfigInstaller.previewInstall(
            for: .zcode,
            configURL: invalidTarget
        )
    }
    try expectError(
        AgentMonitorHookConfigError.invalidJSON,
        "invalid ZCode uninstall JSON"
    ) {
        _ = try AgentMonitorHookConfigInstaller.previewUninstall(
            for: .zcode,
            configURL: invalidTarget
        )
    }
    try requireEqual(
        try Data(contentsOf: invalidTarget),
        invalidBytes,
        "invalid ZCode config untouched"
    )
}

private func testMiniMaxAndMinimalFile(
    _ context: TestContext
) throws {
    let target = try fixtureURL(
        context,
        "minimax",
        ".minimax/hooks.json"
    )
    let original = """
    {
      "enabled": false,
      "custom": "keep",
      "hooks": {
        "SessionStart": [
          {
            "matcher": "keep",
            "hooks": [
              {"type": "command", "command": "echo keep", "timeout": 2}
            ]
          }
        ],
        "CustomEvent": [
          {"hooks": [{"type": "command", "command": "echo custom"}]}
        ]
      }
    }
    """
    try writeString(original, to: target)
    let preview = try AgentMonitorHookConfigInstaller.previewInstall(
        for: .minimaxCode,
        configURL: target,
        now: Date(timeIntervalSince1970: 1_800_010_000)
    )
    try require(preview.changed, "MiniMax install changed")
    try requireEqual(preview.addedCount, 6, "MiniMax added")
    let installedRoot = try jsonObject(preview.afterData)
    try requireEqual(
        installedRoot["enabled"] as? Bool,
        true,
        "MiniMax enabled"
    )
    try requireEqual(
        installedRoot["custom"] as? String,
        "keep",
        "MiniMax custom key"
    )
    let hooks = try XCTUnwrap(
        installedRoot["hooks"] as? [String: Any],
        "MiniMax hooks"
    )
    for event in [
        "SessionStart",
        "SessionEnd",
        "UserPromptSubmit",
        "Stop",
        "SubagentStart",
        "SubagentStop",
    ] {
        let groups = try XCTUnwrap(
            hooks[event] as? [Any],
            "MiniMax event \(event)"
        )
        let managed = managedHooks(inGroups: groups)
        try requireEqual(managed.count, 1, "MiniMax managed \(event)")
        let hook = try XCTUnwrap(managed.first, "MiniMax hook \(event)")
        try requireEqual(hook["type"] as? String, "command", "MiniMax type")
        try requireEqual(
            hook["name"] as? String,
            "OpenUU",
            "MiniMax name"
        )
        try requireEqual(
            hook["command"] as? String,
            AgentMonitorHookConfigInstaller.currentCommand(
                for: .minimaxCode
            ),
            "MiniMax command"
        )
        let timeout = try XCTUnwrap(
            hook["timeout"] as? Int,
            "MiniMax timeout"
        )
        try require(
            (1...10).contains(timeout),
            "MiniMax timeout within 1...10"
        )
        try require(
            hook.keys.sorted() == ["command", "name", "timeout", "type"],
            "MiniMax managed fields only"
        )
    }
    let sessionGroups = try XCTUnwrap(
        hooks["SessionStart"] as? [Any],
        "MiniMax SessionStart"
    )
    try requireEqual(
        sessionGroups.count,
        2,
        "MiniMax preserves unrelated SessionStart group"
    )
    try require(
        hooks["CustomEvent"] != nil,
        "MiniMax custom event preserved"
    )
    try AgentMonitorHookConfigInstaller.apply(preview)
    let second = try AgentMonitorHookConfigInstaller.previewInstall(
        for: .minimaxCode,
        configURL: target,
        now: Date(timeIntervalSince1970: 1_800_010_100)
    )
    try require(!second.changed, "MiniMax install idempotent")
    try requireEqual(second.addedCount, 0, "MiniMax second added")
    let uninstall = try AgentMonitorHookConfigInstaller.previewUninstall(
        for: .minimaxCode,
        configURL: target,
        now: Date(timeIntervalSince1970: 1_800_010_200)
    )
    try requireEqual(uninstall.removedCount, 6, "MiniMax removed")
    let uninstalledHooks = try XCTUnwrap(
        try jsonObject(uninstall.afterData)["hooks"] as? [String: Any],
        "MiniMax uninstalled hooks"
    )
    try require(
        uninstalledHooks["SessionEnd"] == nil
            && uninstalledHooks["UserPromptSubmit"] == nil
            && uninstalledHooks["Stop"] == nil
            && uninstalledHooks["SubagentStart"] == nil
            && uninstalledHooks["SubagentStop"] == nil,
        "MiniMax empty events cleaned"
    )
    let remainingSession = try XCTUnwrap(
        uninstalledHooks["SessionStart"] as? [Any],
        "MiniMax SessionStart retained"
    )
    try requireEqual(remainingSession.count, 1, "MiniMax unrelated group kept")
    try require(
        uninstalledHooks["CustomEvent"] != nil,
        "MiniMax custom event kept"
    )
    try AgentMonitorHookConfigInstaller.apply(uninstall)
    try require(
        !AgentMonitorHookConfigInstaller.status(
            for: .minimaxCode,
            configURL: target
        ).isInstalled,
        "MiniMax status uninstalled"
    )

    let missingTarget = try fixtureURL(
        context,
        "minimax-new",
        ".minimax/hooks.json"
    )
    let newPreview = try AgentMonitorHookConfigInstaller.previewInstall(
        for: .minimaxCode,
        configURL: missingTarget,
        now: Date(timeIntervalSince1970: 1_800_011_000)
    )
    try requireEqual(newPreview.backupURL, nil, "new MiniMax no backup")
    try require(
        !FileManager.default.fileExists(atPath: missingTarget.path),
        "MiniMax preview pure"
    )
    try AgentMonitorHookConfigInstaller.apply(newPreview)
    try requireEqual(try posixMode(missingTarget), 0o600, "MiniMax new mode")
    try requireEqual(
        try posixMode(missingTarget.deletingLastPathComponent()),
        0o700,
        "MiniMax parent mode"
    )
    let newUninstall = try AgentMonitorHookConfigInstaller.previewUninstall(
        for: .minimaxCode,
        configURL: missingTarget,
        now: Date(timeIntervalSince1970: 1_800_011_100)
    )
    try requireEqual(newUninstall.removedCount, 6, "new MiniMax removed")
    try AgentMonitorHookConfigInstaller.apply(newUninstall)
    let minimal = try jsonObject(Data(contentsOf: missingTarget))
    try requireEqual(
        minimal["enabled"] as? Bool,
        true,
        "minimal MiniMax remains valid"
    )
    let minimalHooks = try XCTUnwrap(
        minimal["hooks"] as? [String: Any],
        "minimal MiniMax hooks object"
    )
    try require(
        minimalHooks.isEmpty,
        "minimal MiniMax has no managed event handlers"
    )
}

private func testCursorInstallUninstallAndInvalidJSON(
    _ context: TestContext
) throws {
    let target = try fixtureURL(
        context,
        "cursor",
        ".cursor/hooks.json"
    )
    let original = """
    {
      "version": 1,
      "other": {"keep": true},
      "hooks": {
        "sessionStart": [
          {"command": "echo keep", "timeout": 2, "failClosed": true}
        ],
        "preToolUse": [
          {"command": "echo tool", "timeout": 3, "failClosed": false}
        ]
      }
    }
    """
    try writeString(original, to: target)
    let preview = try AgentMonitorHookConfigInstaller.previewInstall(
        for: .cursor,
        configURL: target,
        now: Date(timeIntervalSince1970: 1_800_020_000)
    )
    try require(preview.changed, "Cursor install changed")
    try requireEqual(preview.addedCount, 6, "Cursor added")
    let installed = try jsonObject(preview.afterData)
    try requireEqual(installed["version"] as? Int, 1, "Cursor version")
    try requireEqual(
        (installed["other"] as? [String: Any])?["keep"] as? Bool,
        true,
        "Cursor other key"
    )
    let hooks = try XCTUnwrap(
        installed["hooks"] as? [String: Any],
        "Cursor hooks"
    )
    for event in [
        "sessionStart",
        "beforeSubmitPrompt",
        "stop",
        "sessionEnd",
        "subagentStart",
        "subagentStop",
    ] {
        let entries = try XCTUnwrap(
            hooks[event] as? [Any],
            "Cursor event \(event)"
        )
        let managed = entries.compactMap { entry -> [String: Any]? in
            guard let entry = entry as? [String: Any],
                  let command = entry["command"] as? String,
                  command.contains("--agent-monitor-hook") else {
                return nil
            }
            return entry
        }
        try requireEqual(managed.count, 1, "Cursor managed \(event)")
        let entry = try XCTUnwrap(managed.first, "Cursor hook \(event)")
        try requireEqual(
            entry["command"] as? String,
            AgentMonitorHookConfigInstaller.currentCommand(for: .cursor),
            "Cursor command"
        )
        try requireEqual(entry["timeout"] as? Int, 10, "Cursor timeout")
        try requireEqual(
            entry["failClosed"] as? Bool,
            false,
            "Cursor failClosed"
        )
        try require(
            entry["hooks"] == nil,
            "Cursor entries are direct objects"
        )
    }
    let sessionEntries = try XCTUnwrap(
        hooks["sessionStart"] as? [Any],
        "Cursor sessionStart"
    )
    try requireEqual(sessionEntries.count, 2, "Cursor preserves unrelated entry")
    try requireEqual(
        (hooks["preToolUse"] as? [Any])?.count,
        1,
        "Cursor unrelated event kept"
    )
    try AgentMonitorHookConfigInstaller.apply(preview)
    let second = try AgentMonitorHookConfigInstaller.previewInstall(
        for: .cursor,
        configURL: target,
        now: Date(timeIntervalSince1970: 1_800_020_100)
    )
    try require(!second.changed, "Cursor idempotent")

    let current = AgentMonitorHookConfigInstaller.currentCommand(for: .cursor)
    let moved = "/Applications/Old OpenUU.app/Contents/MacOS/OpenUU --agent-monitor-hook cursor"
    var movedRoot = try jsonObject(try Data(contentsOf: target))
    var movedHooks = try XCTUnwrap(
        movedRoot["hooks"] as? [String: Any],
        "Cursor moved hooks"
    )
    var replacedCount = 0
    for (event, rawEntries) in movedHooks {
        guard var entries = rawEntries as? [Any] else {
            continue
        }
        for index in entries.indices {
            guard var entry = entries[index] as? [String: Any],
                  let command = entry["command"] as? String else {
                continue
            }
            if command == current {
                entry["command"] = moved
                entries[index] = entry
                replacedCount += 1
            }
        }
        movedHooks[event] = entries
    }
    try requireEqual(replacedCount, 6, "Cursor current commands replaced")
    movedRoot["hooks"] = movedHooks
    try writeData(
        try JSONSerialization.data(
            withJSONObject: movedRoot,
            options: [.prettyPrinted, .sortedKeys]
        ),
        to: target
    )
    try require(
        AgentMonitorHookConfigInstaller.status(
            for: .cursor,
            configURL: target
        ).isInstalled,
        "Cursor recognizes moved OpenUU command"
    )
    let uninstall = try AgentMonitorHookConfigInstaller.previewUninstall(
        for: .cursor,
        configURL: target,
        now: Date(timeIntervalSince1970: 1_800_020_200)
    )
    try requireEqual(uninstall.removedCount, 6, "Cursor removed moved command")
    let uninstalled = try jsonObject(uninstall.afterData)
    let uninstalledHooks = try XCTUnwrap(
        uninstalled["hooks"] as? [String: Any],
        "Cursor uninstalled hooks"
    )
    try require(
        uninstalledHooks["sessionStart"] != nil
            && uninstalledHooks["preToolUse"] != nil,
        "Cursor preserves unrelated hooks"
    )
    try require(
        uninstalledHooks["beforeSubmitPrompt"] == nil
            && uninstalledHooks["stop"] == nil
            && uninstalledHooks["sessionEnd"] == nil
            && uninstalledHooks["subagentStart"] == nil
            && uninstalledHooks["subagentStop"] == nil,
        "Cursor cleans created event arrays"
    )
    try requireEqual(
        (uninstalledHooks["sessionStart"] as? [Any])?.count,
        1,
        "Cursor keeps unrelated sessionStart entry"
    )
    try AgentMonitorHookConfigInstaller.apply(uninstall)

    let movedInstallTarget = try fixtureURL(
        context,
        "cursor-moved-install",
        ".cursor/hooks.json"
    )
    try writeString(
        """
        {
          "version": 1,
          "hooks": {
            "sessionStart": [
              {
                "command": "/Applications/Old OpenUU.app/Contents/MacOS/OpenUU --agent-monitor-hook cursor",
                "timeout": 4,
                "failClosed": true
              }
            ]
          }
        }
        """,
        to: movedInstallTarget
    )
    let movedInstall = try AgentMonitorHookConfigInstaller.previewInstall(
        for: .cursor,
        configURL: movedInstallTarget,
        now: Date(timeIntervalSince1970: 1_800_021_000)
    )
    try requireEqual(
        movedInstall.addedCount,
        5,
        "Cursor moved command satisfies matching event"
    )
    let movedInstallHooks = try XCTUnwrap(
        try jsonObject(movedInstall.afterData)["hooks"] as? [String: Any],
        "Cursor moved install hooks"
    )
    try requireEqual(
        (movedInstallHooks["sessionStart"] as? [Any])?.count,
        1,
        "Cursor does not duplicate moved managed entry"
    )

    let invalidTarget = try fixtureURL(
        context,
        "cursor-invalid",
        ".cursor/hooks.json"
    )
    let jsonc = Data("// comment\n{\"version\":1}".utf8)
    try writeData(jsonc, to: invalidTarget)
    try expectError(
        AgentMonitorHookConfigError.invalidJSON,
        "Cursor JSONC rejected"
    ) {
        _ = try AgentMonitorHookConfigInstaller.previewInstall(
            for: .cursor,
            configURL: invalidTarget
        )
    }
    try requireEqual(
        try Data(contentsOf: invalidTarget),
        jsonc,
        "Cursor invalid file untouched"
    )
}

private func testTraeRejectsArrayAndPreservesHooks(
    _ context: TestContext
) throws {
    let arrayTarget = try fixtureURL(
        context,
        "trae-array",
        ".trae-cn/hooks.json"
    )
    let arrayBytes = Data("[]".utf8)
    try writeData(arrayBytes, to: arrayTarget)
    try expectError(
        AgentMonitorHookConfigError.unsupportedConfigShape,
        "TRAE array root rejected"
    ) {
        _ = try AgentMonitorHookConfigInstaller.previewInstall(
            for: .trae,
            configURL: arrayTarget
        )
    }
    try expectError(
        AgentMonitorHookConfigError.unsupportedConfigShape,
        "TRAE array root uninstall rejected"
    ) {
        _ = try AgentMonitorHookConfigInstaller.previewUninstall(
            for: .trae,
            configURL: arrayTarget
        )
    }
    try requireEqual(
        try Data(contentsOf: arrayTarget),
        arrayBytes,
        "TRAE array bytes untouched"
    )
    try require(
        !AgentMonitorHookConfigInstaller.status(
            for: .trae,
            configURL: arrayTarget
        ).isInstalled,
        "TRAE array status not installed"
    )

    let target = try fixtureURL(
        context,
        "trae",
        ".trae-cn/hooks.json"
    )
    let original = """
    {
      "version": 1,
      "custom": {"keep": true},
      "hooks": {
        "SessionStart": [
          {
            "matcher": "keep-matcher",
            "hooks": [
              {"type": "command", "command": "echo keep", "timeout": 3}
            ]
          }
        ],
        "Stop": [
          {
            "hooks": [
              {"type": "command", "command": "echo stop", "timeout": 2}
            ]
          }
        ]
      }
    }
    """
    try writeString(original, to: target)
    let preview = try AgentMonitorHookConfigInstaller.previewInstall(
        for: .trae,
        configURL: target,
        now: Date(timeIntervalSince1970: 1_800_030_000)
    )
    try requireEqual(preview.addedCount, 4, "TRAE added")
    let installedHooks = try XCTUnwrap(
        try jsonObject(preview.afterData)["hooks"] as? [String: Any],
        "TRAE hooks"
    )
    for event in [
        "SessionStart",
        "UserPromptSubmit",
        "Stop",
        "Notification",
    ] {
        let groups = try XCTUnwrap(
            installedHooks[event] as? [Any],
            "TRAE event \(event)"
        )
        let managed = managedHooks(inGroups: groups)
        try requireEqual(managed.count, 1, "TRAE managed \(event)")
        let hook = try XCTUnwrap(managed.first, "TRAE hook \(event)")
        try requireEqual(
            hook["command"] as? String,
            AgentMonitorHookConfigInstaller.currentCommand(for: .trae),
            "TRAE command"
        )
        try requireEqual(hook["timeout"] as? Int, 10, "TRAE timeout")
        try require(
            hook.keys.sorted() == ["command", "timeout", "type"],
            "TRAE hook fields only"
        )
    }
    let sessionGroups = try XCTUnwrap(
        installedHooks["SessionStart"] as? [Any],
        "TRAE SessionStart groups"
    )
    try requireEqual(sessionGroups.count, 2, "TRAE keeps matcher group")
    let stopGroups = try XCTUnwrap(
        installedHooks["Stop"] as? [Any],
        "TRAE Stop groups"
    )
    try requireEqual(stopGroups.count, 2, "TRAE keeps unrelated Stop group")
    let traePreviewRoot = try jsonObject(preview.afterData)
    try require(
        (traePreviewRoot["custom"] as? [String: Any])?["keep"] as? Bool == true,
        "TRAE custom key preserved"
    )
    try AgentMonitorHookConfigInstaller.apply(preview)
    let second = try AgentMonitorHookConfigInstaller.previewInstall(
        for: .trae,
        configURL: target,
        now: Date(timeIntervalSince1970: 1_800_030_100)
    )
    try require(!second.changed, "TRAE idempotent")
    let uninstall = try AgentMonitorHookConfigInstaller.previewUninstall(
        for: .trae,
        configURL: target,
        now: Date(timeIntervalSince1970: 1_800_030_200)
    )
    try requireEqual(uninstall.removedCount, 4, "TRAE removed")
    let uninstalled = try jsonObject(uninstall.afterData)
    try requireEqual(uninstalled["version"] as? Int, 1, "TRAE version kept")
    let uninstalledHooks = try XCTUnwrap(
        uninstalled["hooks"] as? [String: Any],
        "TRAE uninstalled hooks"
    )
    try require(
        uninstalledHooks["UserPromptSubmit"] == nil
            && uninstalledHooks["Notification"] == nil,
        "TRAE created events cleaned"
    )
    try requireEqual(
        (uninstalledHooks["SessionStart"] as? [Any])?.count,
        1,
        "TRAE preserves original SessionStart"
    )
    try requireEqual(
        (uninstalledHooks["Stop"] as? [Any])?.count,
        1,
        "TRAE preserves original Stop"
    )
    try AgentMonitorHookConfigInstaller.apply(uninstall)

    let emptyTarget = try fixtureURL(
        context,
        "trae-empty",
        ".trae-cn/hooks.json"
    )
    try writeString("{}", to: emptyTarget)
    let emptyInstall = try AgentMonitorHookConfigInstaller.previewInstall(
        for: .trae,
        configURL: emptyTarget,
        now: Date(timeIntervalSince1970: 1_800_031_000)
    )
    let emptyRoot = try jsonObject(emptyInstall.afterData)
    try requireEqual(emptyRoot["version"] as? Int, 1, "TRAE empty adds version")
}

private func testCodeBuddySettingsPreservation(
    _ context: TestContext
) throws {
    let target = try fixtureURL(
        context,
        "codebuddy",
        ".codebuddy/settings.json"
    )
    let original = """
    {
      "theme": "dark",
      "permissions": {"allow": ["read"]},
      "hooks": {
        "UserPromptSubmit": [
          {
            "hooks": [
              {"type": "command", "command": "echo keep", "timeout": 4}
            ]
          }
        ],
        "Notification": [
          {
            "hooks": [
              {"type": "command", "command": "echo notify", "timeout": 1}
            ]
          }
        ]
      }
    }
    """
    try writeString(original, to: target)
    let preview = try AgentMonitorHookConfigInstaller.previewInstall(
        for: .codebuddy,
        configURL: target,
        now: Date(timeIntervalSince1970: 1_800_040_000)
    )
    try requireEqual(preview.addedCount, 6, "CodeBuddy added")
    let installed = try jsonObject(preview.afterData)
    try require(
        installed["version"] == nil,
        "CodeBuddy must not add version"
    )
    try requireEqual(
        installed["theme"] as? String,
        "dark",
        "CodeBuddy settings preserved"
    )
    try requireEqual(
        (installed["permissions"] as? [String: Any])?["allow"] as? [String],
        ["read"],
        "CodeBuddy permissions preserved"
    )
    let hooks = try XCTUnwrap(
        installed["hooks"] as? [String: Any],
        "CodeBuddy hooks"
    )
    for event in [
        "SessionStart",
        "UserPromptSubmit",
        "PermissionRequest",
        "Stop",
        "StopFailure",
        "SessionEnd",
    ] {
        let groups = try XCTUnwrap(
            hooks[event] as? [Any],
            "CodeBuddy event \(event)"
        )
        let managed = managedHooks(inGroups: groups)
        try requireEqual(managed.count, 1, "CodeBuddy managed \(event)")
        let hook = try XCTUnwrap(managed.first, "CodeBuddy hook \(event)")
        try requireEqual(
            hook["command"] as? String,
            AgentMonitorHookConfigInstaller.currentCommand(for: .codebuddy),
            "CodeBuddy command"
        )
        try requireEqual(hook["timeout"] as? Int, 10, "CodeBuddy timeout")
        try require(
            hook.keys.sorted() == ["command", "timeout", "type"],
            "CodeBuddy hook fields only"
        )
    }
    try requireEqual(
        (hooks["UserPromptSubmit"] as? [Any])?.count,
        2,
        "CodeBuddy preserves unrelated prompt hook"
    )
    try requireEqual(
        (hooks["Notification"] as? [Any])?.count,
        1,
        "CodeBuddy preserves unrelated notification hook"
    )
    try AgentMonitorHookConfigInstaller.apply(preview)
    let second = try AgentMonitorHookConfigInstaller.previewInstall(
        for: .codebuddy,
        configURL: target,
        now: Date(timeIntervalSince1970: 1_800_040_100)
    )
    try require(!second.changed, "CodeBuddy idempotent")
    let uninstall = try AgentMonitorHookConfigInstaller.previewUninstall(
        for: .codebuddy,
        configURL: target,
        now: Date(timeIntervalSince1970: 1_800_040_200)
    )
    try requireEqual(uninstall.removedCount, 6, "CodeBuddy removed")
    let uninstalled = try jsonObject(uninstall.afterData)
    try require(
        uninstalled["version"] == nil,
        "CodeBuddy uninstall keeps version absent"
    )
    let uninstalledHooks = try XCTUnwrap(
        uninstalled["hooks"] as? [String: Any],
        "CodeBuddy uninstalled hooks"
    )
    try require(
        uninstalledHooks["SessionStart"] == nil
            && uninstalledHooks["PermissionRequest"] == nil
            && uninstalledHooks["Stop"] == nil
            && uninstalledHooks["StopFailure"] == nil
            && uninstalledHooks["SessionEnd"] == nil,
        "CodeBuddy created events cleaned"
    )
    try requireEqual(
        (uninstalledHooks["UserPromptSubmit"] as? [Any])?.count,
        1,
        "CodeBuddy keeps unrelated prompt hook"
    )
    try requireEqual(
        (uninstalledHooks["Notification"] as? [Any])?.count,
        1,
        "CodeBuddy keeps unrelated notification hook"
    )
    try AgentMonitorHookConfigInstaller.apply(uninstall)
    try requireEqual(
        try jsonObject(Data(contentsOf: target))["theme"] as? String,
        "dark",
        "CodeBuddy uninstall settings preserved"
    )
}

private func testKimiTomlInstallUninstallAndRobustParse(
    _ context: TestContext
) throws {
    let target = try fixtureURL(
        context,
        "kimi",
        ".kimi-code/config.toml"
    )
    let original = """
    # user config
    model = "kimi"

    [[hooks]]
    event = "PreToolUse"
    command = "echo keep"
    timeout = 5

    [other]
    foo = "bar"
    # trailing comment
    """
    let originalText = original + "\n"
    try writeString(originalText, to: target)
    let originalData = try Data(contentsOf: target)
    let preview = try AgentMonitorHookConfigInstaller.previewInstall(
        for: .kimiCode,
        configURL: target,
        now: Date(timeIntervalSince1970: 1_800_050_000)
    )
    try require(preview.changed, "Kimi install changed")
    try requireEqual(preview.addedCount, 13, "Kimi added 13 events")
    let afterText = try XCTUnwrap(
        String(data: preview.afterData, encoding: .utf8),
        "Kimi after text"
    )
    try require(
        afterText.hasPrefix(originalText),
        "Kimi install preserves original text prefix"
    )
    let parsedBlocks = parseSimpleTomlBlocks(afterText)
    let managedBlocks = parsedBlocks.filter { block in
        guard let command = block.values["command"] else {
            return false
        }
        return decodedTomlScalar(command).contains("--agent-monitor-hook")
    }
    try requireEqual(managedBlocks.count, 13, "Kimi managed block count")
    let expectedKimiEvents = [
        "SessionStart",
        "SessionEnd",
        "UserPromptSubmit",
        "TurnStarted",
        "Stop",
        "StopFailure",
        "Interrupt",
        "PermissionRequest",
        "PermissionResult",
        "SessionHeartbeat",
        "TaskStarted",
        "SubagentStart",
        "SubagentStop",
    ]
    try requireEqual(
        managedBlocks.compactMap {
            $0.values["event"].map(decodedTomlScalar)
        },
        expectedKimiEvents,
        "Kimi event order"
    )
    let expectedCommand = AgentMonitorHookConfigInstaller.currentCommand(
        for: .kimiCode
    )
    for block in managedBlocks {
        try requireEqual(
            Set(block.values.keys),
            Set(["event", "command", "timeout"]),
            "Kimi block only allowed fields"
        )
        try requireEqual(
            decodedTomlScalar(
                try XCTUnwrap(block.values["command"], "Kimi command")
            ),
            expectedCommand,
            "Kimi generated command"
        )
        try requireEqual(
            block.values["timeout"],
            "5",
            "Kimi timeout"
        )
    }
    let backupURL = try XCTUnwrap(preview.backupURL, "Kimi backup")
    try require(
        !FileManager.default.fileExists(atPath: backupURL.path),
        "Kimi preview creates no backup"
    )
    let kimiPreviewTarget = try Data(contentsOf: target)
    try require(
        kimiPreviewTarget == originalData,
        "Kimi preview pure"
    )
    try AgentMonitorHookConfigInstaller.apply(preview)
    try requireEqual(
        try Data(contentsOf: backupURL),
        originalData,
        "Kimi backup content"
    )
    try requireEqual(
        try posixMode(backupURL),
        0o600,
        "Kimi backup mode"
    )
    let second = try AgentMonitorHookConfigInstaller.previewInstall(
        for: .kimiCode,
        configURL: target,
        now: Date(timeIntervalSince1970: 1_800_050_100)
    )
    try require(!second.changed, "Kimi idempotent")
    try requireEqual(second.addedCount, 0, "Kimi second added")
    try requireEqual(
        second.afterData,
        preview.afterData,
        "Kimi unchanged data"
    )
    try require(
        AgentMonitorHookConfigInstaller.status(
            for: .kimiCode,
            configURL: target
        ).isInstalled,
        "Kimi status installed"
    )
    let uninstall = try AgentMonitorHookConfigInstaller.previewUninstall(
        for: .kimiCode,
        configURL: target,
        now: Date(timeIntervalSince1970: 1_800_050_200)
    )
    try requireEqual(uninstall.removedCount, 13, "Kimi removed")
    let uninstalledText = try XCTUnwrap(
        String(data: uninstall.afterData, encoding: .utf8),
        "Kimi uninstalled text"
    )
    try requireEqual(
        uninstalledText,
        originalText,
        "Kimi uninstall restores exact original text"
    )
    try AgentMonitorHookConfigInstaller.apply(uninstall)

    let manualTarget = try fixtureURL(
        context,
        "kimi-manual",
        ".kimi-code/config.toml"
    )
    let manualText = """
    # keep this
    model = "kimi"

    [[hooks]]
    event = "SessionStart"
    command = "/Applications/Old OpenUU.app/Contents/MacOS/OpenUU --agent-monitor-hook kimi_code"

    [[hooks]]
    event = "Stop"
    command = "/tmp/Old \\"OpenUU\\".app/OpenUU --agent-monitor-hook kimi_code"
    timeout = 5

    [[hooks]]
    event = "PreToolUse"
    command = "echo OpenUU-helper --agent-monitor-hook kimi_code_extra"
    timeout = 5
    """
    let manualWithNewline = manualText + "\n"
    try writeString(manualWithNewline, to: manualTarget)
    let manualInstall = try AgentMonitorHookConfigInstaller.previewInstall(
        for: .kimiCode,
        configURL: manualTarget,
        now: Date(timeIntervalSince1970: 1_800_051_000)
    )
    try requireEqual(
        manualInstall.addedCount,
        11,
        "Kimi recognizes quoted and optional-timeout managed blocks"
    )
    let manualUninstall = try AgentMonitorHookConfigInstaller.previewUninstall(
        for: .kimiCode,
        configURL: manualTarget,
        now: Date(timeIntervalSince1970: 1_800_051_100)
    )
    try requireEqual(manualUninstall.removedCount, 2, "Kimi manual removed")
    let manualAfter = try XCTUnwrap(
        String(data: manualUninstall.afterData, encoding: .utf8),
        "Kimi manual after"
    )
    try require(
        !manualAfter.contains("/Applications/Old OpenUU.app/Contents/MacOS/OpenUU --agent-monitor-hook kimi_code"),
        "Kimi removes double-quoted managed block"
    )
    try require(
        !manualAfter.contains("/tmp/Old"),
        "Kimi removes escaped managed block"
    )
    try require(
        manualAfter.contains("echo OpenUU-helper --agent-monitor-hook kimi_code_extra"),
        "Kimi preserves lookalike unrelated command"
    )
    try require(
        manualAfter.contains("# keep this") && manualAfter.contains("model = \"kimi\""),
        "Kimi preserves comments and keys"
    )
    try AgentMonitorHookConfigInstaller.apply(manualUninstall)
    let noManaged = try AgentMonitorHookConfigInstaller.previewUninstall(
        for: .kimiCode,
        configURL: manualTarget,
        now: Date(timeIntervalSince1970: 1_800_051_200)
    )
    try requireEqual(noManaged.removedCount, 0, "Kimi manual preview count")

    let noOpTarget = try fixtureURL(
        context,
        "kimi-noop",
        ".kimi-code/config.toml"
    )
    let noOpText = "# unchanged\nmodel = \"kimi\"\n"
    try writeString(noOpText, to: noOpTarget)
    let noOp = try AgentMonitorHookConfigInstaller.previewUninstall(
        for: .kimiCode,
        configURL: noOpTarget,
        now: Date(timeIntervalSince1970: 1_800_052_000)
    )
    try require(!noOp.changed, "Kimi uninstall no-op")
    try requireEqual(noOp.removedCount, 0, "Kimi no-op removed")
    try requireEqual(noOp.backupURL, nil, "Kimi no-op backup")
    try requireEqual(
        noOp.afterData,
        Data(noOpText.utf8),
        "Kimi no-op bytes"
    )

    let invalidTarget = try fixtureURL(
        context,
        "kimi-invalid",
        ".kimi-code/config.toml"
    )
    let invalidBytes = Data([0xFF, 0xFE, 0x00])
    try writeData(invalidBytes, to: invalidTarget)
    try expectError(
        AgentMonitorHookConfigError.unsupportedConfigShape,
        "Kimi invalid UTF-8 rejected"
    ) {
        _ = try AgentMonitorHookConfigInstaller.previewInstall(
            for: .kimiCode,
            configURL: invalidTarget
        )
    }
    try requireEqual(
        try Data(contentsOf: invalidTarget),
        invalidBytes,
        "Kimi invalid bytes untouched"
    )
}

private func testBridgeParsingPrivacyAndFields(
    _ context: TestContext
) throws {
    let nowMs: UInt64 = 2_000_000_000_000
    let payload: [String: Any] = [
        "hook_event_name": "UserPromptSubmit",
        "session_id": "raw-session-secret-123",
        "turn_id": "raw-turn-secret-456",
        "cwd": "/Users/alice/private-project-needle",
        "status": "approved",
        "reason": "window_close",
        "notification_type": "permission_prompt",
        "kind": "question",
        "prompt": "prompt-needle do not store",
        "text": "text-needle do not store",
        "attachments": ["attachment-needle"],
        "tool_input": ["command": "tool-input-needle"],
        "tool_output": "tool-output-needle",
        "tool_response": "tool-response-needle",
        "last_assistant_message": "assistant-message-needle",
        "transcript_path": "/Users/alice/.secret/transcript-needle.jsonl",
        "error_message": "error-message-needle",
        "unknown_secret": "unknown-needle",
    ]
    let input = try JSONSerialization.data(withJSONObject: payload)
    let event = try XCTUnwrap(
        AgentMonitorHookEventBridgeClient.parseEvent(
            source: .zcode,
            stdinData: input,
            nowMs: nowMs
        ),
        "parsed ZCode hook event"
    )
    let expectedSession = "session:"
        + AgentMonitorAdapterSanitizer.hexDigest(
            "zcode|raw-session-secret-123",
            prefix: 24
        )
    let expectedTurn = "turn:"
        + AgentMonitorAdapterSanitizer.hexDigest(
            "zcode|raw-session-secret-123|raw-turn-secret-456",
            prefix: 24
        )
    try requireEqual(event.source, "zcode", "bridge source")
    try requireEqual(event.event, "UserPromptSubmit", "bridge event")
    try requireEqual(event.canonicalSessionID, expectedSession, "bridge session")
    try requireEqual(event.turnKey, expectedTurn, "bridge turn")
    try requireEqual(
        event.projectLabel,
        "private-project-needle",
        "bridge cwd basename"
    )
    try requireEqual(event.status, "approved", "bridge status")
    try requireEqual(event.reason, "window_close", "bridge reason")
    try requireEqual(
        event.notificationType,
        "permission_prompt",
        "bridge notification type"
    )
    try requireEqual(event.taskKind, "question", "bridge task kind")
    try requireEqual(event.observedAtMs, nowMs, "bridge observed time")

    let encoded = try JSONEncoder().encode(event)
    let line = try XCTUnwrap(
        String(data: encoded, encoding: .utf8),
        "encoded event line"
    )
    let encodedObject = try jsonObject(encoded)
    try requireEqual(
        Set(encodedObject.keys),
        Set([
            "source",
            "event",
            "canonicalSessionID",
            "turnKey",
            "projectLabel",
            "status",
            "reason",
            "notificationType",
            "taskKind",
            "observedAtMs",
        ]),
        "bridge event fields"
    )
    for forbidden in [
        "raw-session-secret-123",
        "raw-turn-secret-456",
        "/Users/alice",
        "private-project-needle",
        "prompt-needle",
        "text-needle",
        "attachment-needle",
        "tool-input-needle",
        "tool-output-needle",
        "tool-response-needle",
        "assistant-message-needle",
        "transcript-needle",
        "error-message-needle",
        "unknown-needle",
    ] {
        if forbidden == "private-project-needle" {
            try require(
                line.contains(forbidden),
                "basename should be retained"
            )
        } else {
            try require(
                !line.contains(forbidden),
                "serialized event must not contain \(forbidden)"
            )
        }
    }
    for sensitiveKey in [
        "prompt",
        "text",
        "attachments",
        "tool_input",
        "tool_output",
        "tool_response",
        "last_assistant_message",
        "transcript_path",
        "error_message",
        "unknown_secret",
        "cwd",
    ] {
        try require(
            encodedObject[sensitiveKey] == nil,
            "serialized event must not carry key \(sensitiveKey)"
        )
    }

    let cursorPayload: [String: Any] = [
        "hookEventName": "stop",
        "conversationId": "cursor-conversation",
        "turnId": "cursor-turn",
        "workspace_roots": [
            "/Users/alice/Workspace Needle/project-from-workspace",
        ],
        "status": "aborted",
        "reason": "user_close",
        "notificationType": "ask_user_question",
        "task_kind": "question",
    ]
    let cursorData = try JSONSerialization.data(
        withJSONObject: cursorPayload
    )
    let cursorEvent = try XCTUnwrap(
        AgentMonitorHookEventBridgeClient.parseEvent(
            source: .cursor,
            stdinData: cursorData,
            nowMs: nowMs
        ),
        "parsed Cursor event"
    )
    try requireEqual(cursorEvent.event, "stop", "Cursor event")
    try requireEqual(
        cursorEvent.canonicalSessionID,
        "session:"
            + AgentMonitorAdapterSanitizer.hexDigest(
                "cursor|cursor-conversation",
                prefix: 24
            ),
        "Cursor session hash"
    )
    try requireEqual(
        cursorEvent.turnKey,
        "turn:"
            + AgentMonitorAdapterSanitizer.hexDigest(
                "cursor|cursor-conversation|cursor-turn",
                prefix: 24
            ),
        "Cursor turn hash"
    )
    try requireEqual(
        cursorEvent.projectLabel,
        "project-from-workspace",
        "Cursor workspace basename"
    )
    try requireEqual(cursorEvent.status, "aborted", "Cursor status")
    try requireEqual(cursorEvent.reason, "user_close", "Cursor reason")
    try requireEqual(
        cursorEvent.notificationType,
        "ask_user_question",
        "Cursor notification"
    )
    try requireEqual(cursorEvent.taskKind, "question", "Cursor task kind")

    let complexPrompt = "SECRET-HOOK-PROMPT \"quoted\" \\\\ backslash (parens) {\"nested\":true}"
    let complexPayload: [String: Any] = [
        "hook_event_name": "PermissionRequest",
        "session_id": "complex-session",
        "prompt": complexPrompt,
        "tool_input": [
            "command": complexPrompt,
            "nested": ["content": "SECRET-HOOK-NESTED \"quoted\""],
        ],
        "message": [
            "content": [
                ["type": "text", "text": complexPrompt],
            ],
        ],
        "transcript_path": "/Users/alice/.secret/SECRET-HOOK-TRANSCRIPT.jsonl",
        "status": "approved",
    ]
    let complexData = try JSONSerialization.data(
        withJSONObject: complexPayload
    )
    let complexEvent = try XCTUnwrap(
        AgentMonitorHookEventBridgeClient.parseEvent(
            source: .zcode,
            stdinData: complexData,
            nowMs: nowMs
        ),
        "complex hook payload"
    )
    try requireEqual(
        complexEvent.event,
        "PermissionRequest",
        "complex hook event"
    )
    let complexEncoded = String(
        data: try JSONEncoder().encode(complexEvent),
        encoding: .utf8
    ) ?? ""
    for sentinel in [
        "SECRET-HOOK-PROMPT",
        "SECRET-HOOK-NESTED",
        "SECRET-HOOK-TRANSCRIPT",
        "/Users/alice",
    ] {
        try require(
            !complexEncoded.contains(sentinel),
            "complex payload must not emit \(sentinel)"
        )
    }
    try require(
        AgentMonitorHookEventBridgeClient.parseEvent(
            source: .zcode,
            stdinData: Data(
                "{\"hook_event_name\":\"UserPromptSubmit\",\"session_id\":\"bad\",\"message\":{\"content\":}}".utf8
            ),
            nowMs: nowMs
        ) == nil,
        "malformed nested unknown field must reject payload"
    )

    let sessionless: [String: Any] = [
        "event": "Notification",
        "status": "/secret/path with spaces",
    ]
    let sessionlessData = try JSONSerialization.data(
        withJSONObject: sessionless
    )
    let sessionlessEvent = try XCTUnwrap(
        AgentMonitorHookEventBridgeClient.parseEvent(
            source: .trae,
            stdinData: sessionlessData,
            nowMs: nowMs
        ),
        "sessionless event"
    )
    try requireEqual(
        sessionlessEvent.canonicalSessionID,
        "",
        "sessionless canonical ID empty"
    )
    try requireEqual(sessionlessEvent.turnKey, "", "sessionless turn empty")
    try requireEqual(
        sessionlessEvent.status,
        nil,
        "unsafe status enum sanitized away"
    )
    try require(
        AgentMonitorHookEventBridgeClient.parseEvent(
            source: .zcode,
            stdinData: Data("not json".utf8),
            nowMs: nowMs
        ) == nil,
        "invalid hook JSON ignored"
    )
    try require(
        AgentMonitorHookEventBridgeClient.parseEvent(
            source: .zcode,
            stdinData: Data("[1,2,3]".utf8),
            nowMs: nowMs
        ) == nil,
        "non-object hook JSON ignored"
    )
    try require(
        AgentMonitorHookEventBridgeClient.parseEvent(
            source: .zcode,
            stdinData: Data(repeating: 0x20, count: 512 * 1024 + 1),
            nowMs: nowMs
        ) == nil,
        "oversized hook payload ignored"
    )
}

private func hookEvent(
    source: AgentMonitorSource,
    event: String,
    session: String = "session:test-session",
    turn: String = "turn:test-turn",
    projectLabel: String? = "TestProject",
    status: String? = nil,
    reason: String? = nil,
    notificationType: String? = nil,
    taskKind: String? = nil,
    observedAtMs: UInt64
) -> AgentMonitorHookEvent {
    AgentMonitorHookEvent(
        source: source.rawValue,
        event: event,
        canonicalSessionID: session,
        turnKey: turn,
        projectLabel: projectLabel,
        status: status,
        reason: reason,
        notificationType: notificationType,
        taskKind: taskKind,
        observedAtMs: observedAtMs
    )
}

private func testReducerMappingsAndMetadata(
    _ context: TestContext
) throws {
    let nowMs: UInt64 = 2_000_000_000_000
    let contextAdapter = AgentMonitorAdapterContext(
        now: Date(timeIntervalSince1970: Double(nowMs) / 1_000),
        allowToolDisplayTitles: false,
        hideSessionTitles: false,
        homeDirectory: context.baseURL,
        environment: [:],
        hostAlias: "Hook Test Host"
    )
    let sources = AgentMonitorHookConfigInstaller.supportedSources
    let commonCases: [(String, String, String?, String?, String?)] = [
        ("SessionStart", "loaded", nil, nil, nil),
        ("UserPromptSubmit", "running", nil, nil, nil),
        ("PermissionRequest", "waiting_approval", nil, nil, nil),
        ("PermissionResult", "running", "approved", nil, nil),
        ("TaskStarted", "waiting_input", nil, nil, "question"),
        ("Stop", "completed", nil, nil, nil),
        ("StopFailure", "failed", nil, nil, nil),
        ("Interrupt", "cancelled", nil, nil, nil),
    ]
    for source in sources {
        for testCase in commonCases {
            let event = hookEvent(
                source: source,
                event: testCase.0,
                status: testCase.2,
                taskKind: testCase.4,
                observedAtMs: nowMs - 1_000
            )
            let records = AgentMonitorHookEventReducer.reduce(
                source: source,
                events: [event],
                metadataBySession: [:],
                context: contextAdapter
            )
            let expectedPhase: String
            if testCase.0 == "Stop"
                && (source == .cursor || source == .codebuddy) {
                expectedPhase = "stopped_unconfirmed"
            } else {
                expectedPhase = testCase.1
            }
            try requireEqual(
                records.count,
                1,
                "\(source.rawValue) \(testCase.0) record count"
            )
            let record = try XCTUnwrap(records.first, "record")
            try requireEqual(
                record.phase,
                expectedPhase,
                "\(source.rawValue) \(testCase.0) phase"
            )
            try requireEqual(
                record.canonicalSessionID,
                event.canonicalSessionID,
                "\(source.rawValue) canonical session preserved"
            )
            try requireEqual(record.turnID, turnKey(event), "turn ID preserved")
            try requireEqual(
                record.hostAlias,
                "Hook Test Host",
                "host alias"
            )
            try requireEqual(
                record.coverage,
                "Hook events (read-only)",
                "coverage"
            )
            try requireEqual(record.confidence, "reported", "confidence")
            try requireEqual(
                record.projectLabel,
                "TestProject",
                "fallback event project label"
            )
            try requireEqual(record.taskLabel, nil, "fallback task label")
            try require(!record.stale, "event-driven record not stale")
            try require(!record.actionable, "hook records not actionable")
            let expectedWaitReason: String
            switch expectedPhase {
            case "waiting_approval":
                expectedWaitReason = "approval"
            case "waiting_input":
                expectedWaitReason = "user_input"
            default:
                expectedWaitReason = "unspecified"
            }
            try requireEqual(
                record.waitReason,
                expectedWaitReason,
                "wait reason"
            )
        }
    }

    let metadataSession = "session:metadata-fixture"
    let hint = AgentMonitorSessionMetadataHint(
        canonicalSessionID: metadataSession,
        projectIdentity: "metadata-project-identity",
        projectLabel: "Metadata Project",
        taskLabel: "Metadata Task"
    )
    let metadataEvent = hookEvent(
        source: .zcode,
        event: "UserPromptSubmit",
        session: metadataSession,
        projectLabel: "Event Project",
        observedAtMs: nowMs - 500
    )
    let metadataRecords = AgentMonitorHookEventReducer.reduce(
        source: .zcode,
        events: [metadataEvent],
        metadataBySession: [metadataSession: hint],
        context: contextAdapter
    )
    let metadataRecord = try XCTUnwrap(metadataRecords.first, "metadata record")
    try requireEqual(metadataRecord.projectLabel, "Metadata Project", "hint project label")
    try requireEqual(metadataRecord.taskLabel, "Metadata Task", "hint task label")
    try requireEqual(
        metadataRecord.projectAlias,
        "ZCode 项目 #"
            + AgentMonitorAdapterSanitizer.shortDigest(
                "metadata-project-identity",
                prefix: 8
            ),
        "metadata project identity used for alias"
    )
    let fallbackRecords = AgentMonitorHookEventReducer.reduce(
        source: .zcode,
        events: [metadataEvent],
        metadataBySession: [:],
        context: contextAdapter
    )
    let fallbackRecord = try XCTUnwrap(fallbackRecords.first, "fallback record")
    try requireEqual(
        fallbackRecord.projectAlias,
        "ZCode 项目 #"
            + AgentMonitorAdapterSanitizer.shortDigest(
                "Event Project",
                prefix: 8
            ),
        "missing metadata uses sanitized event project label as project identity"
    )
    let noProjectEvent = hookEvent(
        source: .zcode,
        event: "UserPromptSubmit",
        session: metadataSession,
        projectLabel: nil,
        observedAtMs: nowMs - 500
    )
    let noProjectRecords = AgentMonitorHookEventReducer.reduce(
        source: .zcode,
        events: [noProjectEvent],
        metadataBySession: [:],
        context: contextAdapter
    )
    let noProjectRecord = try XCTUnwrap(
        noProjectRecords.first,
        "record without project label"
    )
    try requireEqual(
        noProjectRecord.projectAlias,
        "ZCode 项目 #"
            + AgentMonitorAdapterSanitizer.shortDigest(
                metadataSession,
                prefix: 8
            ),
        "missing project metadata falls back to session key"
    )

    let hiddenContext = AgentMonitorAdapterContext(
        now: contextAdapter.now,
        allowToolDisplayTitles: false,
        hideSessionTitles: true,
        homeDirectory: context.baseURL,
        environment: [:],
        hostAlias: "Hook Test Host"
    )
    let hiddenRecords = AgentMonitorHookEventReducer.reduce(
        source: .zcode,
        events: [metadataEvent],
        metadataBySession: [metadataSession: hint],
        context: hiddenContext
    )
    let hiddenRecord = try XCTUnwrap(hiddenRecords.first, "hidden record")
    try requireEqual(
        hiddenRecord.taskLabel,
        nil,
        "hideSessionTitles removes metadata task label"
    )
    try requireEqual(
        hiddenRecord.projectLabel,
        "Metadata Project",
        "hideSessionTitles keeps project label"
    )

    let missingLabelEvent = hookEvent(
        source: .cursor,
        event: "sessionStart",
        session: "session:missing-label",
        projectLabel: nil,
        observedAtMs: nowMs - 100
    )
    let missingLabel = try XCTUnwrap(
        AgentMonitorHookEventReducer.reduce(
            source: .cursor,
            events: [missingLabelEvent],
            metadataBySession: [:],
            context: contextAdapter
        ).first,
        "missing label record"
    )
    try requireEqual(missingLabel.projectLabel, nil, "nil project label")
    try requireEqual(missingLabel.phase, "loaded", "cursor sessionStart")
}

private func turnKey(_ event: AgentMonitorHookEvent) -> String {
    event.turnKey
}

private func testReducerCursorNotificationAndSessionEnd(
    _ context: TestContext
) throws {
    let nowMs: UInt64 = 2_000_000_000_000
    let adapterContext = AgentMonitorAdapterContext(
        now: Date(timeIntervalSince1970: Double(nowMs) / 1_000),
        allowToolDisplayTitles: false,
        hideSessionTitles: false,
        homeDirectory: context.baseURL,
        environment: [:],
        hostAlias: "Hook Test Host"
    )
    func phase(_ event: AgentMonitorHookEvent, source: AgentMonitorSource) -> String? {
        AgentMonitorHookEventReducer.reduce(
            source: source,
            events: [event],
            metadataBySession: [:],
            context: adapterContext
        ).first?.phase
    }

    let cursorCases: [(String, String?, String?, String?)] = [
        ("sessionStart", nil, nil, "loaded"),
        ("beforeSubmitPrompt", nil, nil, "running"),
        ("stop", nil, nil, "stopped_unconfirmed"),
        ("stop", "completed", nil, "completed"),
        ("stop", "aborted", nil, "cancelled"),
        ("stop", "error", nil, "failed"),
        ("stop", "unexpected", nil, "stopped_unconfirmed"),
        ("sessionEnd", nil, "error", "failed"),
        ("SESSION_START", nil, nil, "loaded"),
        ("before_submit_prompt", nil, nil, "running"),
    ]
    for item in cursorCases {
        let event = hookEvent(
            source: .cursor,
            event: item.0,
            status: item.1,
            reason: item.2,
            observedAtMs: nowMs - 100
        )
        try requireEqual(
            phase(event, source: .cursor),
            item.3,
            "Cursor \(item.0)/\(item.1 ?? "")"
        )
    }

    let sessionEndCases: [(String, String)] = [
        ("completed", "completed"),
        ("exit", "completed"),
        ("archive", "stopped_unconfirmed"),
        ("window_close", "stopped_unconfirmed"),
        ("user_close", "stopped_unconfirmed"),
        ("aborted", "cancelled"),
        ("error", "failed"),
        ("mystery", "stopped_unconfirmed"),
    ]
    for item in sessionEndCases {
        let event = hookEvent(
            source: .zcode,
            event: "SessionEnd",
            reason: item.0,
            observedAtMs: nowMs - 100
        )
        try requireEqual(
            phase(event, source: .zcode),
            item.1,
            "SessionEnd reason \(item.0)"
        )
    }
    let codeBuddyCompleted = hookEvent(
        source: .codebuddy,
        event: "SessionEnd",
        reason: "completed",
        observedAtMs: nowMs - 100
    )
    let codeBuddyRecord = try XCTUnwrap(
        AgentMonitorHookEventReducer.reduce(
            source: .codebuddy,
            events: [codeBuddyCompleted],
            metadataBySession: [:],
            context: adapterContext
        ).first,
        "CodeBuddy SessionEnd record"
    )
    try requireEqual(
        codeBuddyRecord.phase,
        "stopped_unconfirmed",
        "CodeBuddy SessionEnd never claims success"
    )
    try require(!codeBuddyRecord.stale, "explicit CodeBuddy SessionEnd not stale")

    let notificationCases: [(String, String?)] = [
        ("permission_prompt", "waiting_approval"),
        ("ask_user_question", "waiting_input"),
        ("document_review", "waiting_input"),
        ("browser_interaction", "waiting_input"),
        ("idle_prompt", "completed"),
        ("unknown_type", nil),
    ]
    for item in notificationCases {
        let event = hookEvent(
            source: .trae,
            event: "Notification",
            notificationType: item.0,
            observedAtMs: nowMs - 100
        )
        try requireEqual(
            phase(event, source: .trae),
            item.1,
            "Notification \(item.0)"
        )
    }

    for notificationType in [
        "permission_prompt",
        "ask_user_question",
        "idle_prompt",
        "unknown_type",
    ] {
        let notification = hookEvent(
            source: .codebuddy,
            event: "Notification",
            notificationType: notificationType,
            observedAtMs: nowMs - 100
        )
        try require(
            phase(notification, source: .codebuddy) == nil,
            "CodeBuddy Notification(\(notificationType)) must not drive state"
        )
    }

    let codeBuddyRunning = hookEvent(
        source: .codebuddy,
        event: "UserPromptSubmit",
        observedAtMs: nowMs - 2_000
    )
    for notificationType in ["permission_prompt", "idle_prompt"] {
        let notification = hookEvent(
            source: .codebuddy,
            event: "Notification",
            notificationType: notificationType,
            observedAtMs: nowMs - 100
        )
        let record = try XCTUnwrap(
            AgentMonitorHookEventReducer.reduce(
                source: .codebuddy,
                events: [codeBuddyRunning, notification],
                metadataBySession: [:],
                context: adapterContext
            ).first,
            "CodeBuddy running record"
        )
        try requireEqual(
            record.phase,
            "running",
            "CodeBuddy Notification(\(notificationType)) must preserve running"
        )
        try requireEqual(
            record.updatedAtMs,
            nowMs - 2_000,
            "CodeBuddy Notification(\(notificationType)) must not advance activity"
        )
    }

    let codeBuddyStopCases: [(String?, String?)] = [
        (nil, "stopped_unconfirmed"),
        ("completed", "stopped_unconfirmed"),
        ("aborted", "cancelled"),
        ("failed", "failed"),
        ("limited", "limited"),
    ]
    for item in codeBuddyStopCases {
        let event = hookEvent(
            source: .codebuddy,
            event: "Stop",
            status: item.0,
            observedAtMs: nowMs - 100
        )
        try requireEqual(
            phase(event, source: .codebuddy),
            item.1,
            "CodeBuddy Stop(\(item.0 ?? "nil"))"
        )
    }
    let codeBuddyFailureCases: [(String, String)] = [
        ("rate_limit", "limited"),
        ("max_tokens", "limited"),
        ("cancelled", "cancelled"),
        ("error", "failed"),
    ]
    for item in codeBuddyFailureCases {
        let event = hookEvent(
            source: .codebuddy,
            event: "StopFailure",
            status: item.0,
            observedAtMs: nowMs - 100
        )
        try requireEqual(
            phase(event, source: .codebuddy),
            item.1,
            "CodeBuddy StopFailure(\(item.0))"
        )
    }

    let running = hookEvent(
        source: .zcode,
        event: "UserPromptSubmit",
        observedAtMs: nowMs - 2_000
    )
    let unknownNotification = hookEvent(
        source: .zcode,
        event: "Notification",
        notificationType: "not_mapped",
        observedAtMs: nowMs - 500
    )
    let ignoredRecord = try XCTUnwrap(
        AgentMonitorHookEventReducer.reduce(
            source: .zcode,
            events: [running, unknownNotification],
            metadataBySession: [:],
            context: adapterContext
        ).first,
        "unknown notification does not drop state"
    )
    try requireEqual(ignoredRecord.phase, "running", "unknown notification ignored")
    try requireEqual(
        ignoredRecord.updatedAtMs,
        nowMs - 2_000,
        "ignored notification does not advance time"
    )
    try requireEqual(
        AgentMonitorHookEventReducer.reduce(
            source: .zcode,
            events: [unknownNotification],
            metadataBySession: [:],
            context: adapterContext
        ).count,
        0,
        "unknown notification alone produces no record"
    )

    let wrongSource = hookEvent(
        source: .cursor,
        event: "sessionStart",
        observedAtMs: nowMs - 100
    )
    try require(
        AgentMonitorHookEventReducer.reduce(
            source: .zcode,
            events: [wrongSource],
            metadataBySession: [:],
            context: adapterContext
        ).isEmpty,
        "source mismatches ignored"
    )
    let noSession = hookEvent(
        source: .zcode,
        event: "UserPromptSubmit",
        session: "",
        turn: "",
        observedAtMs: nowMs - 100
    )
    try require(
        AgentMonitorHookEventReducer.reduce(
            source: .zcode,
            events: [noSession],
            metadataBySession: [:],
            context: adapterContext
        ).isEmpty,
        "sessionless events ignored"
    )

    let earlier = hookEvent(
        source: .zcode,
        event: "UserPromptSubmit",
        observedAtMs: nowMs - 2_000
    )
    let laterStop = hookEvent(
        source: .zcode,
        event: "Stop",
        observedAtMs: nowMs - 1_000
    )
    let outOfOrder = try XCTUnwrap(
        AgentMonitorHookEventReducer.reduce(
            source: .zcode,
            events: [laterStop, earlier],
            metadataBySession: [:],
            context: adapterContext
        ).first,
        "latest timestamp wins"
    )
    try requireEqual(outOfOrder.phase, "completed", "latest timestamp phase")
}

private func testReducerStalenessRetentionAndHeartbeat(
    _ context: TestContext
) throws {
    let nowMs: UInt64 = 2_000_000_000_000
    let adapterContext = AgentMonitorAdapterContext(
        now: Date(timeIntervalSince1970: Double(nowMs) / 1_000),
        allowToolDisplayTitles: false,
        hideSessionTitles: false,
        homeDirectory: context.baseURL,
        environment: [:],
        hostAlias: "Hook Test Host"
    )
    func records(_ events: [AgentMonitorHookEvent], source: AgentMonitorSource = .kimiCode) -> [AgentMonitorAdapterRecord] {
        AgentMonitorHookEventReducer.reduce(
            source: source,
            events: events,
            metadataBySession: [:],
            context: adapterContext
        )
    }

    let exactlyFive = hookEvent(
        source: .kimiCode,
        event: "TurnStarted",
        observedAtMs: nowMs - 600_000
    )
    let boundary = try XCTUnwrap(records([exactlyFive]).first, "boundary")
    try requireEqual(boundary.phase, "running", "10-minute boundary stays running")
    try require(!boundary.stale, "boundary not stale")
    try requireEqual(boundary.confidence, "reported", "boundary confidence")

    let staleRunning = hookEvent(
        source: .kimiCode,
        event: "TurnStarted",
        observedAtMs: nowMs - 600_001
    )
    let staleRunningRecord = try XCTUnwrap(
        records([staleRunning]).first,
        "stale running"
    )
    try requireEqual(
        staleRunningRecord.phase,
        "stopped_unconfirmed",
        "stale running becomes stopped_unconfirmed"
    )
    try require(staleRunningRecord.stale, "stale running flag")
    try requireEqual(staleRunningRecord.confidence, "inferred", "stale confidence")

    let staleWaiting = hookEvent(
        source: .kimiCode,
        event: "PermissionRequest",
        observedAtMs: nowMs - 600_001
    )
    let staleWaitingRecord = try XCTUnwrap(
        records([staleWaiting]).first,
        "stale waiting"
    )
    try requireEqual(
        staleWaitingRecord.phase,
        "stopped_unconfirmed",
        "stale waiting becomes stopped_unconfirmed"
    )
    try require(staleWaitingRecord.stale, "stale waiting flag")

    let staleLoaded = hookEvent(
        source: .kimiCode,
        event: "SessionStart",
        observedAtMs: nowMs - 600_001
    )
    let staleLoadedRecord = try XCTUnwrap(
        records([staleLoaded]).first,
        "stale loaded"
    )
    try requireEqual(
        staleLoadedRecord.phase,
        "stopped_unconfirmed",
        "stale loaded becomes stopped_unconfirmed"
    )
    try require(staleLoadedRecord.stale, "stale loaded flag")

    let retainedTerminal = hookEvent(
        source: .kimiCode,
        event: "Stop",
        observedAtMs: nowMs - 3_600_000
    )
    let retained = try XCTUnwrap(
        records([retainedTerminal]).first,
        "terminal retained at one hour"
    )
    try requireEqual(retained.phase, "completed", "terminal boundary kept")
    try require(!retained.stale, "terminal boundary not stale")

    let expiredTerminal = hookEvent(
        source: .kimiCode,
        event: "Stop",
        observedAtMs: nowMs - 3_600_001
    )
    try require(
        records([expiredTerminal]).isEmpty,
        "terminal older than one hour dropped"
    )

    let expiredRunning = hookEvent(
        source: .kimiCode,
        event: "TurnStarted",
        observedAtMs: nowMs - 3_600_001
    )
    try require(
        records([expiredRunning]).isEmpty,
        "running older than one hour dropped"
    )

    let heartbeatRunning = hookEvent(
        source: .kimiCode,
        event: "TurnStarted",
        observedAtMs: nowMs - 700_000
    )
    let heartbeat = hookEvent(
        source: .kimiCode,
        event: "SessionHeartbeat",
        observedAtMs: nowMs - 1_000
    )
    let heartbeatRecord = try XCTUnwrap(
        records([heartbeatRunning, heartbeat]).first,
        "heartbeat record"
    )
    try requireEqual(
        heartbeatRecord.phase,
        "running",
        "heartbeat refreshes running state"
    )
    try require(!heartbeatRecord.stale, "heartbeat prevents stale")
    try requireEqual(
        heartbeatRecord.lastProgressAtMs,
        nowMs - 1_000,
        "heartbeat advances progress"
    )
    try requireEqual(
        heartbeatRecord.updatedAtMs,
        nowMs - 1_000,
        "heartbeat advances updated time"
    )
}

private func testHookEventStoreSpoolCapAndReader(
    _ context: TestContext
) throws {
    let root = context.baseURL.appendingPathComponent(
        "spool-\(UUID().uuidString)",
        isDirectory: true
    )
    let spool = root.appendingPathComponent(
        "hooks/hook-events.jsonl"
    )
    let stored = hookEvent(
        source: .zcode,
        event: "UserPromptSubmit",
        session: "session:spool-one",
        turn: "turn:spool-one",
        projectLabel: "SpoolProject",
        status: "approved",
        reason: "exit",
        notificationType: "permission_prompt",
        taskKind: "question",
        observedAtMs: 1_000
    )
    try require(
        AgentMonitorHookEventStore.append(stored, spoolURL: spool),
        "append first event"
    )
    try requireEqual(try posixMode(spool), 0o600, "spool file mode")
    try requireEqual(
        try posixMode(spool.deletingLastPathComponent()),
        0o700,
        "spool directory mode"
    )
    let roundTrip = AgentMonitorHookEventStore.readEvents(
        nowMs: 10_000,
        maxAgeMs: 20_000,
        maxCount: 10,
        spoolURL: spool
    )
    try requireEqual(roundTrip, [stored], "spool round trip")

    let old = hookEvent(
        source: .zcode,
        event: "SessionStart",
        session: "session:old",
        turn: "",
        projectLabel: nil,
        observedAtMs: 9_000
    )
    let zcode = hookEvent(
        source: .zcode,
        event: "UserPromptSubmit",
        session: "session:z",
        turn: "turn:z",
        projectLabel: "Z",
        observedAtMs: 9_900
    )
    let cursor = hookEvent(
        source: .cursor,
        event: "sessionStart",
        session: "session:c",
        turn: "",
        projectLabel: "C",
        observedAtMs: 9_950
    )
    let future = hookEvent(
        source: .zcode,
        event: "Stop",
        session: "session:future",
        turn: "",
        projectLabel: "Future",
        observedAtMs: 70_001
    )
    let filteredSpool = context.baseURL.appendingPathComponent(
        "spool-filter-\(UUID().uuidString)/hook-events.jsonl"
    )
    for event in [old, zcode, cursor, future] {
        try require(
            AgentMonitorHookEventStore.append(event, spoolURL: filteredSpool),
            "append filtered event"
        )
    }
    let readAll = AgentMonitorHookEventStore.readEvents(
        nowMs: 10_000,
        maxAgeMs: 500,
        maxCount: 10,
        spoolURL: filteredSpool
    )
    try requireEqual(readAll, [zcode, cursor], "age, future and order filter")
    let onlyCursor = AgentMonitorHookEventStore.readEvents(
        nowMs: 10_000,
        maxAgeMs: 500,
        maxCount: 10,
        source: "cursor",
        spoolURL: filteredSpool
    )
    try requireEqual(onlyCursor, [cursor], "source filter")
    let maxOne = AgentMonitorHookEventStore.readEvents(
        nowMs: 10_000,
        maxAgeMs: 500,
        maxCount: 1,
        spoolURL: filteredSpool
    )
    try requireEqual(maxOne, [cursor], "maxCount keeps newest")

    let handle = try FileHandle(forWritingTo: filteredSpool)
    try handle.seekToEnd()
    try handle.write(
        contentsOf: Data("not-json\n{\"source\":\"zcode\"".utf8)
    )
    try handle.close()
    let tolerant = AgentMonitorHookEventStore.readEvents(
        nowMs: 10_000,
        maxAgeMs: 500,
        maxCount: 10,
        spoolURL: filteredSpool
    )
    try requireEqual(tolerant, [zcode, cursor], "corrupt and partial lines tolerated")

    let capSpool = context.baseURL.appendingPathComponent(
        "spool-cap-\(UUID().uuidString)/hook-events.jsonl"
    )
    let filler = hookEvent(
        source: .zcode,
        event: "SessionStart",
        session: "session:filler",
        turn: "",
        projectLabel: "Filler",
        observedAtMs: 1_000
    )
    let fillerEncoder = JSONEncoder()
    fillerEncoder.outputFormatting = [.sortedKeys]
    let fillerLine = String(
        decoding: try fillerEncoder.encode(filler),
        as: UTF8.self
    ) + "\n"
    let repeatCount = (600 * 1024 / max(1, fillerLine.utf8.count)) + 10
    let prefix = String(repeating: fillerLine, count: repeatCount)
    try writeData(Data(prefix.utf8), to: capSpool, permissions: 0o600)
    let capFixtureSize = try Data(contentsOf: capSpool).count
    try require(
        capFixtureSize > 512 * 1024,
        "cap fixture exceeds 512 KiB"
    )
    let newest = hookEvent(
        source: .zcode,
        event: "Stop",
        session: "session:newest",
        turn: "",
        projectLabel: "Newest",
        observedAtMs: 2_000
    )
    try require(
        AgentMonitorHookEventStore.append(newest, spoolURL: capSpool),
        "append triggers cap trim"
    )
    let capped = try Data(contentsOf: capSpool)
    try require(
        capped.count <= 512 * 1024,
        "trimmed spool is under cap"
    )
    let cappedLines = capped.split(
        separator: 0x0A,
        omittingEmptySubsequences: true
    )
    try requireEqual(cappedLines.count, 300, "trim keeps last 300 lines")
    let lastEvent = try JSONDecoder().decode(
        AgentMonitorHookEvent.self,
        from: Data(try XCTUnwrap(cappedLines.last, "last capped line"))
    )
    try requireEqual(lastEvent, newest, "trim retains newest event")
    try requireEqual(try posixMode(capSpool), 0o600, "trimmed spool mode")
    let capEntries = try FileManager.default.contentsOfDirectory(
        atPath: capSpool.deletingLastPathComponent().path
    )
    try require(
        !capEntries.contains(where: { $0.contains(".tmp") }),
        "trim leaves no temporary file"
    )
}

private func testHookBridgeCLIChildProcess(
    _ context: TestContext
) throws {
    let executable = Bundle.main.executableURL
        ?? URL(fileURLWithPath: CommandLine.arguments[0])
    let cliConfig = context.baseURL.appendingPathComponent(
        "cli-config-\(UUID().uuidString)",
        isDirectory: true
    )
    var environment = ProcessInfo.processInfo.environment
    environment["OPENUU_CONFIG_DIR"] = cliConfig.path
    let payload: [String: Any] = [
        "hook_event_name": "UserPromptSubmit",
        "session_id": "cli-raw-session-needle",
        "turn_id": "cli-raw-turn-needle",
        "cwd": "/Users/alice/cli-private-project",
        "prompt": "cli-prompt-needle",
        "tool_output": "cli-tool-output-needle",
        "transcript_path": "/Users/alice/.hidden/transcript-needle.jsonl",
    ]
    let input = try JSONSerialization.data(withJSONObject: payload)
    let process = Process()
    process.executableURL = executable
    process.arguments = ["--agent-monitor-hook", "zcode"]
    process.environment = environment
    let stdinPipe = Pipe()
    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardInput = stdinPipe
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe
    try process.run()
    try stdinPipe.fileHandleForWriting.write(contentsOf: input)
    try stdinPipe.fileHandleForWriting.close()
    process.waitUntilExit()
    let stdoutData = try stdoutPipe.fileHandleForReading.readToEnd() ?? Data()
    let stderrData = try stderrPipe.fileHandleForReading.readToEnd() ?? Data()
    try requireEqual(process.terminationStatus, 0, "CLI exit status")
    try require(stdoutData.isEmpty, "CLI stdout empty")
    try require(stderrData.isEmpty, "CLI stderr empty")

    let spool = cliConfig
        .appendingPathComponent("agent-monitor", isDirectory: true)
        .appendingPathComponent("hook-events.jsonl")
    try require(
        FileManager.default.fileExists(atPath: spool.path),
        "CLI wrote spool"
    )
    try requireEqual(try posixMode(spool), 0o600, "CLI spool mode")
    try requireEqual(
        try posixMode(spool.deletingLastPathComponent()),
        0o700,
        "CLI spool parent mode"
    )
    let raw = try Data(contentsOf: spool)
    let text = String(decoding: raw, as: UTF8.self)
    for forbidden in [
        "cli-raw-session-needle",
        "cli-raw-turn-needle",
        "cli-prompt-needle",
        "cli-tool-output-needle",
        "transcript-needle",
        "/Users/alice",
    ] {
        try require(!text.contains(forbidden), "CLI spool excludes \(forbidden)")
    }
    let events = AgentMonitorHookEventStore.readEvents(
        nowMs: UInt64(Date().timeIntervalSince1970 * 1_000) + 1_000,
        maxAgeMs: 60_000,
        maxCount: 10,
        spoolURL: spool
    )
    try requireEqual(events.count, 1, "CLI spool decodes one event")
    let event = try XCTUnwrap(events.first, "CLI event")
    try requireEqual(event.source, "zcode", "CLI event source")
    try requireEqual(event.event, "UserPromptSubmit", "CLI event name")
    try requireEqual(
        event.projectLabel,
        "cli-private-project",
        "CLI basename only"
    )
    try require(
        event.canonicalSessionID.hasPrefix("session:"),
        "CLI canonical session hash"
    )

    let malformedConfig = context.baseURL.appendingPathComponent(
        "cli-malformed-\(UUID().uuidString)",
        isDirectory: true
    )
    environment["OPENUU_CONFIG_DIR"] = malformedConfig.path
    let malformed = Process()
    malformed.executableURL = executable
    malformed.arguments = ["--agent-monitor-hook", "cursor"]
    malformed.environment = environment
    let malformedIn = Pipe()
    let malformedOut = Pipe()
    let malformedErr = Pipe()
    malformed.standardInput = malformedIn
    malformed.standardOutput = malformedOut
    malformed.standardError = malformedErr
    try malformed.run()
    try malformedIn.fileHandleForWriting.write(
        contentsOf: Data("not valid json".utf8)
    )
    try malformedIn.fileHandleForWriting.close()
    malformed.waitUntilExit()
    let malformedStdout = try malformedOut.fileHandleForReading
        .readToEnd() ?? Data()
    let malformedStderr = try malformedErr.fileHandleForReading
        .readToEnd() ?? Data()
    try requireEqual(malformed.terminationStatus, 0, "malformed CLI exit 0")
    try require(malformedStdout.isEmpty, "malformed CLI stdout empty")
    try require(malformedStderr.isEmpty, "malformed CLI stderr empty")
    try require(
        !FileManager.default.fileExists(
            atPath: malformedConfig
                .appendingPathComponent("agent-monitor")
                .appendingPathComponent("hook-events.jsonl")
                .path
        ),
        "malformed CLI writes no spool"
    )
}

@main
private struct AgentMonitorHookTestsMain {
    static func main() {
        if let exitCode = AgentMonitorHookEventBridgeClient.runIfRequested() {
            exit(exitCode)
        }

        let baseURL = URL(
            fileURLWithPath: "/private/tmp/openuu-r11-hook-tests-\(UUID().uuidString)",
            isDirectory: true
        )
        let configDirectory = baseURL.appendingPathComponent(
            "config",
            isDirectory: true
        )
        do {
            try FileManager.default.createDirectory(
                at: baseURL,
                withIntermediateDirectories: true
            )
        } catch {
            print("AgentMonitorHookTests: 0 passed / 1 failed")
            exit(1)
        }
        let previousConfigDir = getenv("OPENUU_CONFIG_DIR")
            .map { String(cString: $0) }
        setenv("OPENUU_CONFIG_DIR", configDirectory.path, 1)
        defer {
            if let previousConfigDir {
                setenv("OPENUU_CONFIG_DIR", previousConfigDir, 1)
            } else {
                unsetenv("OPENUU_CONFIG_DIR")
            }
            try? FileManager.default.removeItem(at: baseURL)
        }

        let context = TestContext(
            baseURL: baseURL,
            configDirectory: configDirectory
        )
        let tests: [(String, (TestContext) throws -> Void)] = [
            ("config paths, supported sources, and commands", testConfigPathsAndCommands),
            ("ZCode install/uninstall restore, idempotence, backup, stale preview", testZCodeInstallUninstallAndState),
            ("MiniMax install/uninstall, preserved hooks, minimal file", testMiniMaxAndMinimalFile),
            ("Cursor install/uninstall, moved command, invalid JSONC", testCursorInstallUninstallAndInvalidJSON),
            ("TRAE array rejection and hook preservation", testTraeRejectsArrayAndPreservesHooks),
            ("CodeBuddy settings preservation without version", testCodeBuddySettingsPreservation),
            ("Kimi TOML install/uninstall and robust block parsing", testKimiTomlInstallUninstallAndRobustParse),
            ("hook bridge extraction, hashing, and privacy discard", testBridgeParsingPrivacyAndFields),
            ("hook reducer mappings for all six sources and metadata", testReducerMappingsAndMetadata),
            ("hook reducer Cursor names, notifications, and SessionEnd", testReducerCursorNotificationAndSessionEnd),
            ("hook reducer staleness, retention, and heartbeat", testReducerStalenessRetentionAndHeartbeat),
            ("hook event store reader filters and bounded spool trim", testHookEventStoreSpoolCapAndReader),
            ("hook bridge CLI child exits silently and writes only metadata", testHookBridgeCLIChildProcess),
        ]
        var passed = 0
        var failed = 0
        for (name, test) in tests {
            do {
                try test(context)
                passed += 1
                print("PASS: \(name)")
            } catch {
                failed += 1
                print("FAIL: \(name): \(error)")
            }
        }
        print("AgentMonitorHookTests: \(passed) passed / \(failed) failed")
        if failed > 0 {
            exit(1)
        }
    }
}
