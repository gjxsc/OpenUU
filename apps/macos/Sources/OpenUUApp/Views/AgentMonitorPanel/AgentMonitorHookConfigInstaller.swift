import CoreFoundation
import CryptoKit
import Foundation

struct AgentMonitorHookConfigPreview: Equatable, Sendable {
    let targetURL: URL
    let changed: Bool
    let beforeSHA256: String?
    let afterSHA256: String
    let backupURL: URL?
    let diff: String
    let addedCount: Int
    let removedCount: Int
    let afterData: Data
}

struct AgentMonitorHookInstallStatus: Equatable, Sendable {
    let isInstalled: Bool
    let configURL: URL
    let detail: String
}

enum AgentMonitorHookConfigError: Error, Equatable {
    case unsupportedConfigShape
    case invalidJSON
    case stalePreview
    case backupFailed
    case writeFailed
}

enum AgentMonitorHookConfigInstaller {
    static let supportedSources: [AgentMonitorSource] = [
        .antigravity,
        .zcode,
        .minimaxCode,
        .kimiCode,
        .cursor,
        .trae,
        .codebuddy,
    ]

    private static let hookArgument = "--agent-monitor-hook"
    private static let antigravityHookName = "openuu-agent-monitor"
    private static let antigravityEvents = [
        "SessionStart",
        "PreInvocation",
        "Stop",
    ]
    private static let zcodeEvents = [
        "SessionStart",
        "UserPromptSubmit",
        "PermissionRequest",
        "Stop",
    ]
    private static let minimaxEvents = [
        "SessionStart",
        "SessionEnd",
        "UserPromptSubmit",
        "Stop",
        "SubagentStart",
        "SubagentStop",
    ]
    private static let kimiEvents = [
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
    private static let cursorEvents = [
        "sessionStart",
        "beforeSubmitPrompt",
        "stop",
        "sessionEnd",
        "subagentStart",
        "subagentStop",
    ]
    private static let traeEvents = [
        "SessionStart",
        "UserPromptSubmit",
        "Stop",
        "Notification",
    ]
    private static let codebuddyEvents = [
        "SessionStart",
        "UserPromptSubmit",
        "PermissionRequest",
        "Stop",
        "StopFailure",
        "SessionEnd",
    ]

    static func configURL(
        for source: AgentMonitorSource,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        switch source {
        case .antigravity:
            let base = environmentBase(
                environment["ANTIGRAVITY_CONFIG_DIR"],
                relativeTo: homeDirectory
            ) ?? homeDirectory
                .appendingPathComponent(".gemini", isDirectory: true)
                .appendingPathComponent("config", isDirectory: true)
            return base.appendingPathComponent("hooks.json")
        case .zcode:
            return homeDirectory
                .appendingPathComponent(".zcode", isDirectory: true)
                .appendingPathComponent("cli", isDirectory: true)
                .appendingPathComponent("config.json")
        case .minimaxCode:
            return homeDirectory
                .appendingPathComponent(".minimax", isDirectory: true)
                .appendingPathComponent("hooks.json")
        case .kimiCode:
            let base = environmentBase(
                environment["KIMI_CODE_HOME"],
                relativeTo: homeDirectory
            ) ?? homeDirectory.appendingPathComponent(".kimi-code", isDirectory: true)
            return base.appendingPathComponent("config.toml")
        case .cursor:
            return homeDirectory
                .appendingPathComponent(".cursor", isDirectory: true)
                .appendingPathComponent("hooks.json")
        case .trae:
            return homeDirectory
                .appendingPathComponent(".trae-cn", isDirectory: true)
                .appendingPathComponent("hooks.json")
        case .codebuddy:
            let base = environmentBase(
                environment["CODEBUDDY_CONFIG_DIR"],
                relativeTo: homeDirectory
            ) ?? homeDirectory.appendingPathComponent(".codebuddy", isDirectory: true)
            return base.appendingPathComponent("settings.json")
        default:
            return nil
        }
    }

    static func currentCommand(for source: AgentMonitorSource) -> String {
        let executable = Bundle.main.executableURL?.path
            ?? CommandLine.arguments.first
            ?? "/Applications/OpenUU.app/Contents/MacOS/OpenUU"
        return shellQuote(executable)
            + " "
            + hookArgument
            + " "
            + source.rawValue
    }

    static func status(
        for source: AgentMonitorSource,
        configURL: URL? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> AgentMonitorHookInstallStatus {
        let target = configURL
            ?? Self.configURL(
                for: source,
                homeDirectory: homeDirectory,
                environment: environment
            )
            ?? homeDirectory.appendingPathComponent(
                "\(source.rawValue)-hooks.json"
            )
        guard supportedSources.contains(source) else {
            return AgentMonitorHookInstallStatus(
                isInstalled: false,
                configURL: target,
                detail: "该来源不支持 OpenUU 只读 Hook 配置。"
            )
        }
        guard let data = try? Data(contentsOf: target) else {
            return AgentMonitorHookInstallStatus(
                isInstalled: false,
                configURL: target,
                detail: "未安装 OpenUU 只读 Hook。"
            )
        }

        let isInstalled: Bool
        do {
            switch source {
            case .antigravity:
                guard let root = try parseJSONObject(data) else {
                    return invalidStatus(target)
                }
                isInstalled = containsManagedAntigravityHook(in: root)
            case .zcode:
                guard let root = try parseJSONObject(data),
                      let hooks = root["hooks"] as? [String: Any],
                      jsonBool(hooks["enabled"]) == true else {
                    return invalidStatus(target)
                }
                isInstalled = containsManagedGroupedHook(
                    in: hooks,
                    source: source
                )
            case .minimaxCode:
                guard let root = try parseJSONObject(data),
                      jsonBool(root["enabled"]) == true,
                      let hooks = root["hooks"] as? [String: Any] else {
                    return invalidStatus(target)
                }
                isInstalled = containsManagedGroupedHook(
                    in: hooks,
                    source: source
                )
            case .kimiCode:
                guard let text = String(data: data, encoding: .utf8) else {
                    return invalidStatus(target)
                }
                isInstalled = kimiManagedBlockCount(in: text) > 0
            case .cursor:
                guard let root = try parseJSONObject(data),
                      let hooks = root["hooks"] as? [String: Any] else {
                    return invalidStatus(target)
                }
                if let version = root["version"], !jsonIntegerIsOne(version) {
                    return invalidStatus(target)
                }
                isInstalled = containsManagedCursorHook(
                    in: hooks,
                    source: source
                )
            case .trae:
                guard let root = try parseJSONObject(data),
                      let hooks = root["hooks"] as? [String: Any] else {
                    return invalidStatus(target)
                }
                if let version = root["version"], !jsonIntegerIsOne(version) {
                    return invalidStatus(target)
                }
                isInstalled = containsManagedGroupedHook(
                    in: hooks,
                    source: source
                )
            case .codebuddy:
                guard let root = try parseJSONObject(data),
                      let hooks = root["hooks"] as? [String: Any] else {
                    return invalidStatus(target)
                }
                isInstalled = containsManagedGroupedHook(
                    in: hooks,
                    source: source
                )
            default:
                isInstalled = false
            }
        } catch {
            return invalidStatus(target)
        }
        return AgentMonitorHookInstallStatus(
            isInstalled: isInstalled,
            configURL: target,
            detail: isInstalled
                ? "已安装 OpenUU 只读 Hook。"
                : "未安装 OpenUU 只读 Hook。"
        )
    }

    static func previewInstall(
        for source: AgentMonitorSource,
        configURL: URL? = nil,
        now: Date = Date(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> AgentMonitorHookConfigPreview {
        let target = try resolvedConfigURL(
            for: source,
            explicit: configURL,
            homeDirectory: homeDirectory,
            environment: environment
        )
        let before = try readExistingData(at: target)
        let result: TransformResult
        switch source {
        case .antigravity:
            result = try antigravityInstall(before: before)
        case .zcode, .minimaxCode, .trae, .codebuddy:
            result = try groupedInstall(
                before: before,
                source: source
            )
        case .kimiCode:
            result = try kimiInstall(before: before)
        case .cursor:
            result = try cursorInstall(before: before, source: source)
        default:
            throw AgentMonitorHookConfigError.unsupportedConfigShape
        }
        return makePreview(
            source: source,
            targetURL: target,
            result: result,
            now: now
        )
    }

    static func previewUninstall(
        for source: AgentMonitorSource,
        configURL: URL? = nil,
        now: Date = Date(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> AgentMonitorHookConfigPreview {
        let target = try resolvedConfigURL(
            for: source,
            explicit: configURL,
            homeDirectory: homeDirectory,
            environment: environment
        )
        let before = try readExistingData(at: target)
        let result: TransformResult
        switch source {
        case .antigravity:
            result = try antigravityUninstall(before: before)
        case .zcode, .minimaxCode, .trae, .codebuddy:
            result = try groupedUninstall(
                before: before,
                source: source,
                targetURL: target
            )
        case .kimiCode:
            result = try kimiUninstall(before: before)
        case .cursor:
            result = try cursorUninstall(before: before, source: source)
        default:
            throw AgentMonitorHookConfigError.unsupportedConfigShape
        }
        return makePreview(
            source: source,
            targetURL: target,
            result: result,
            now: now
        )
    }

    static func apply(
        _ preview: AgentMonitorHookConfigPreview
    ) throws {
        let before: Data?
        do {
            before = try readExistingData(at: preview.targetURL)
        } catch {
            throw AgentMonitorHookConfigError.stalePreview
        }
        guard before.map(sha256Hex) == preview.beforeSHA256 else {
            throw AgentMonitorHookConfigError.stalePreview
        }
        guard preview.changed else {
            return
        }

        let targetParent = preview.targetURL.deletingLastPathComponent()
        do {
            try ensureDirectory700(targetParent)
        } catch {
            throw AgentMonitorHookConfigError.writeFailed
        }

        if let before {
            guard let backupURL = preview.backupURL else {
                throw AgentMonitorHookConfigError.backupFailed
            }
            do {
                try ensureDirectory700(backupURL.deletingLastPathComponent())
                try writeAtomic(
                    before,
                    to: backupURL,
                    permissions: 0o600
                )
            } catch {
                throw AgentMonitorHookConfigError.backupFailed
            }
        }

        do {
            let permissions = before.flatMap {
                _ in existingPermissions(at: preview.targetURL)
            } ?? 0o600
            try writeAtomic(
                preview.afterData,
                to: preview.targetURL,
                permissions: permissions
            )
        } catch {
            throw AgentMonitorHookConfigError.writeFailed
        }

        do {
            try syncInstallStateIfNeeded(
                targetURL: preview.targetURL,
                before: before,
                after: preview.afterData
            )
        } catch {
            throw AgentMonitorHookConfigError.writeFailed
        }
    }

    private struct TransformResult {
        let before: Data?
        let after: Data
        let changed: Bool
        let added: Int
        let removed: Int
    }

    private struct GroupedHookStyle {
        let events: [String]
        let timeout: Int
        let includeName: Bool
    }

    private enum HookEnabledState: Equatable {
        case missing
        case value(Bool)
        case invalid
    }

    private struct ZCodeEnabledRestore: Codable, Equatable {
        let existed: Bool
        let value: Bool?
    }

    private struct HookInstallState: Codable {
        var zcodeEnabledRestore: [String: ZCodeEnabledRestore] = [:]

        enum CodingKeys: String, CodingKey {
            case zcodeEnabledRestore = "zcode_enabled_restore"
        }
    }

    private static func environmentBase(
        _ raw: String?,
        relativeTo homeDirectory: URL
    ) -> URL? {
        guard let raw else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        if trimmed == "~" {
            return homeDirectory
        }
        if trimmed.hasPrefix("~/") {
            return homeDirectory.appendingPathComponent(
                String(trimmed.dropFirst(2)),
                isDirectory: true
            )
        }
        guard trimmed.hasPrefix("/") else {
            return nil
        }
        return URL(fileURLWithPath: trimmed, isDirectory: true)
    }

    private static func resolvedConfigURL(
        for source: AgentMonitorSource,
        explicit: URL?,
        homeDirectory: URL,
        environment: [String: String]
    ) throws -> URL {
        if let explicit {
            return explicit
        }
        guard supportedSources.contains(source),
              let url = configURL(
                  for: source,
                  homeDirectory: homeDirectory,
                  environment: environment
              ) else {
            throw AgentMonitorHookConfigError.unsupportedConfigShape
        }
        return url
    }

    private static func invalidStatus(
        _ url: URL
    ) -> AgentMonitorHookInstallStatus {
        AgentMonitorHookInstallStatus(
            isInstalled: false,
            configURL: url,
            detail: "Hook 配置无法读取或格式不受支持。"
        )
    }

    private static func isManagedCommand(
        _ command: String,
        for source: AgentMonitorSource
    ) -> Bool {
        command == currentCommand(for: source)
            || (
                command.hasSuffix(" \(hookArgument) \(source.rawValue)")
                    && command.contains("OpenUU")
            )
    }

    private static func groupedStyle(
        for source: AgentMonitorSource
    ) -> GroupedHookStyle? {
        switch source {
        case .zcode:
            return GroupedHookStyle(
                events: zcodeEvents,
                timeout: 5,
                includeName: false
            )
        case .minimaxCode:
            return GroupedHookStyle(
                events: minimaxEvents,
                timeout: 5,
                includeName: true
            )
        case .trae:
            return GroupedHookStyle(
                events: traeEvents,
                timeout: 10,
                includeName: false
            )
        case .codebuddy:
            return GroupedHookStyle(
                events: codebuddyEvents,
                timeout: 10,
                includeName: false
            )
        default:
            return nil
        }
    }

    private static func groupedInstall(
        before: Data?,
        source: AgentMonitorSource
    ) throws -> TransformResult {
        guard let style = groupedStyle(for: source) else {
            throw AgentMonitorHookConfigError.unsupportedConfigShape
        }
        var root: [String: Any]
        if let before {
            guard let parsed = try parseJSONObject(before) else {
                throw AgentMonitorHookConfigError.invalidJSON
            }
            root = parsed
        } else {
            root = [:]
        }
        var modified = false

        if let rawHooks = root["hooks"] {
            guard rawHooks is [String: Any] else {
                throw AgentMonitorHookConfigError.unsupportedConfigShape
            }
        } else {
            modified = true
        }
        var hooks = root["hooks"] as? [String: Any] ?? [:]

        switch source {
        case .zcode:
            if let rawEnabled = hooks["enabled"] {
                guard let enabled = jsonBool(rawEnabled) else {
                    throw AgentMonitorHookConfigError.unsupportedConfigShape
                }
                if !enabled {
                    hooks["enabled"] = true
                    modified = true
                }
            } else {
                hooks["enabled"] = true
                modified = true
            }
        case .minimaxCode:
            if let rawEnabled = root["enabled"] {
                guard let enabled = jsonBool(rawEnabled) else {
                    throw AgentMonitorHookConfigError.unsupportedConfigShape
                }
                if !enabled {
                    root["enabled"] = true
                    modified = true
                }
            } else {
                root["enabled"] = true
                modified = true
            }
        case .trae:
            if let rawVersion = root["version"] {
                guard jsonIntegerIsOne(rawVersion) else {
                    throw AgentMonitorHookConfigError.unsupportedConfigShape
                }
            } else {
                root["version"] = 1
                modified = true
            }
        case .codebuddy:
            break
        default:
            throw AgentMonitorHookConfigError.unsupportedConfigShape
        }

        let added = try addGroupedHandlers(
            &hooks,
            source: source,
            style: style
        )
        if added > 0 {
            modified = true
        }
        guard modified else {
            return TransformResult(
                before: before,
                after: before ?? Data(),
                changed: false,
                added: 0,
                removed: 0
            )
        }
        root["hooks"] = hooks
        return TransformResult(
            before: before,
            after: try serializeJSON(root),
            changed: true,
            added: added,
            removed: 0
        )
    }

    private static func containsManagedAntigravityHook(
        in root: [String: Any]
    ) -> Bool {
        guard let hookSpec = root[antigravityHookName] as? [String: Any] else {
            return false
        }
        if let enabled = hookSpec["enabled"], jsonBool(enabled) == false {
            return false
        }
        return antigravityEvents.contains { event in
            guard let handlers = hookSpec[event] as? [Any] else {
                return false
            }
            return handlers.contains { item in
                guard let entry = item as? [String: Any],
                      let command = entry["command"] as? String else {
                    return false
                }
                return isManagedCommand(command, for: .antigravity)
            }
        }
    }

    private static func antigravityInstall(
        before: Data?
    ) throws -> TransformResult {
        var root: [String: Any]
        if let before {
            guard let parsed = try parseJSONObject(before) else {
                throw AgentMonitorHookConfigError.invalidJSON
            }
            root = parsed
        } else {
            root = [:]
        }
        if let existing = root[antigravityHookName], !(existing is [String: Any]) {
            throw AgentMonitorHookConfigError.unsupportedConfigShape
        }
        var spec = (root[antigravityHookName] as? [String: Any]) ?? [:]
        spec.removeValue(forKey: "enabled")
        let command = currentCommand(for: .antigravity)
        var added = 0
        var modified = false
        for event in antigravityEvents {
            if let raw = spec[event], !(raw is [Any]) {
                throw AgentMonitorHookConfigError.unsupportedConfigShape
            }
            var entries = (spec[event] as? [Any]) ?? []
            var foundIndex: Int?
            for (idx, item) in entries.enumerated() {
                guard let dict = item as? [String: Any],
                      let existingCmd = dict["command"] as? String else {
                    continue
                }
                if isManagedCommand(existingCmd, for: .antigravity) {
                    foundIndex = idx
                    break
                }
            }
            let managedEntry: [String: Any] = [
                "type": "command",
                "command": command,
                "timeout": 5,
            ]
            if let foundIndex {
                if let existingDict = entries[foundIndex] as? [String: Any],
                   existingDict["command"] as? String == command,
                   existingDict["type"] as? String == "command",
                   (existingDict["timeout"] as? NSNumber)?.intValue == 5 {
                    continue
                }
                entries[foundIndex] = managedEntry
                modified = true
            } else {
                entries.append(managedEntry)
                added += 1
                modified = true
            }
            spec[event] = entries
        }
        root[antigravityHookName] = spec
        let afterData = try serializeJSON(root)
        let changed = modified || before != afterData
        return TransformResult(
            before: before,
            after: changed ? afterData : (before ?? afterData),
            changed: changed,
            added: added,
            removed: 0
        )
    }

    private static func antigravityUninstall(
        before: Data?
    ) throws -> TransformResult {
        guard let before else {
            return TransformResult(
                before: nil,
                after: Data(),
                changed: false,
                added: 0,
                removed: 0
            )
        }
        guard var root = try parseJSONObject(before) else {
            throw AgentMonitorHookConfigError.invalidJSON
        }
        guard let rawSpec = root[antigravityHookName] else {
            return TransformResult(
                before: before,
                after: before,
                changed: false,
                added: 0,
                removed: 0
            )
        }
        guard var spec = rawSpec as? [String: Any] else {
            throw AgentMonitorHookConfigError.unsupportedConfigShape
        }
        var removed = 0
        for event in antigravityEvents {
            guard let entries = spec[event] as? [Any] else {
                continue
            }
            let kept = entries.filter { item in
                guard let dict = item as? [String: Any],
                      let command = dict["command"] as? String else {
                    return true
                }
                if isManagedCommand(command, for: .antigravity) {
                    removed += 1
                    return false
                }
                return true
            }
            if kept.isEmpty {
                spec.removeValue(forKey: event)
            } else {
                spec[event] = kept
            }
        }
        guard removed > 0 else {
            return TransformResult(
                before: before,
                after: before,
                changed: false,
                added: 0,
                removed: 0
            )
        }
        let nonMetaKeys = spec.keys.filter { $0 != "enabled" }
        if nonMetaKeys.isEmpty {
            root.removeValue(forKey: antigravityHookName)
        } else {
            root[antigravityHookName] = spec
        }
        return TransformResult(
            before: before,
            after: try serializeJSON(root),
            changed: true,
            added: 0,
            removed: removed
        )
    }

    private static func groupedUninstall(
        before: Data?,
        source: AgentMonitorSource,
        targetURL: URL
    ) throws -> TransformResult {
        guard let style = groupedStyle(for: source),
              let before else {
            if !supportedSources.contains(source) {
                throw AgentMonitorHookConfigError.unsupportedConfigShape
            }
            return TransformResult(
                before: before,
                after: before ?? Data(),
                changed: false,
                added: 0,
                removed: 0
            )
        }
        guard let root = try parseJSONObject(before) else {
            throw AgentMonitorHookConfigError.invalidJSON
        }
        var updatedRoot = root

        if source == .trae,
           let rawVersion = root["version"],
           !jsonIntegerIsOne(rawVersion) {
            throw AgentMonitorHookConfigError.unsupportedConfigShape
        }
        guard let rawHooks = root["hooks"] else {
            return TransformResult(
                before: before,
                after: before,
                changed: false,
                added: 0,
                removed: 0
            )
        }
        guard var hooks = rawHooks as? [String: Any] else {
            throw AgentMonitorHookConfigError.unsupportedConfigShape
        }
        let removal = try removeGroupedHandlers(
            &hooks,
            source: source,
            requiredEvents: style.events
        )
        var modified = removal.removed > 0

        if source == .zcode,
           !removal.remainingManaged,
           !removal.hadInvalidUntouched {
            let state = readInstallState()
            if let restore = state.zcodeEnabledRestore[stateKey(targetURL)] {
                let currentState = enabledState(inHooks: hooks)
                if currentState == .invalid {
                    throw AgentMonitorHookConfigError.unsupportedConfigShape
                }
                let restoreState: HookEnabledState = restore.existed
                    ? .value(restore.value ?? false)
                    : .missing
                switch restoreState {
                case .missing:
                    if hooks["enabled"] != nil {
                        hooks.removeValue(forKey: "enabled")
                        modified = true
                    }
                case let .value(value):
                    if currentState != .value(value) {
                        hooks["enabled"] = value
                        modified = true
                    }
                case .invalid:
                    break
                }
            }
        }

        guard modified else {
            return TransformResult(
                before: before,
                after: before,
                changed: false,
                added: 0,
                removed: 0
            )
        }
        updatedRoot["hooks"] = hooks
        return TransformResult(
            before: before,
            after: try serializeJSON(updatedRoot),
            changed: true,
            added: 0,
            removed: removal.removed
        )
    }

    private static func addGroupedHandlers(
        _ hooks: inout [String: Any],
        source: AgentMonitorSource,
        style: GroupedHookStyle
    ) throws -> Int {
        let command = currentCommand(for: source)
        var added = 0
        for event in style.events {
            var groups: [Any]
            if let rawGroups = hooks[event] {
                guard let existingGroups = rawGroups as? [Any] else {
                    throw AgentMonitorHookConfigError.unsupportedConfigShape
                }
                try validateHookGroups(existingGroups)
                if containsManagedHook(
                    in: existingGroups,
                    source: source
                ) {
                    continue
                }
                groups = existingGroups
            } else {
                groups = []
            }
            var hook: [String: Any] = [
                "type": "command",
                "command": command,
                "timeout": style.timeout,
            ]
            if style.includeName {
                hook["name"] = "OpenUU"
            }
            groups.append(["hooks": [hook]])
            hooks[event] = groups
            added += 1
        }
        return added
    }

    private struct GroupedRemoval {
        let removed: Int
        let remainingManaged: Bool
        let hadInvalidUntouched: Bool
    }

    private static func removeGroupedHandlers(
        _ hooks: inout [String: Any],
        source: AgentMonitorSource,
        requiredEvents: [String]
    ) throws -> GroupedRemoval {
        var removed = 0
        var remainingManaged = false
        var hadInvalidUntouched = false
        let keys = Array(hooks.keys)

        for key in keys {
            guard let rawValue = hooks[key] else {
                continue
            }
            guard let entries = rawValue as? [Any] else {
                if requiredEvents.contains(key) {
                    throw AgentMonitorHookConfigError.unsupportedConfigShape
                }
                continue
            }
            do {
                try validateHookGroups(entries)
            } catch {
                if requiredEvents.contains(key) {
                    throw error
                }
                hadInvalidUntouched = true
                continue
            }

            var updatedEntries: [Any] = []
            var removedHere = 0
            for entry in entries {
                guard var group = entry as? [String: Any],
                      var hookEntries = group["hooks"] as? [Any] else {
                    throw AgentMonitorHookConfigError.unsupportedConfigShape
                }
                let beforeCount = hookEntries.count
                hookEntries.removeAll { hook in
                    guard let hook = hook as? [String: Any],
                          let command = hook["command"] as? String else {
                        return false
                    }
                    return isManagedCommand(command, for: source)
                }
                let removedCount = beforeCount - hookEntries.count
                removedHere += removedCount
                if removedCount > 0 {
                    if hookEntries.isEmpty {
                        continue
                    }
                    group["hooks"] = hookEntries
                    updatedEntries.append(group)
                } else {
                    updatedEntries.append(entry)
                }
            }
            if removedHere > 0 {
                removed += removedHere
                if updatedEntries.isEmpty {
                    hooks.removeValue(forKey: key)
                } else {
                    hooks[key] = updatedEntries
                    if containsManagedHook(
                        in: updatedEntries,
                        source: source
                    ) {
                        remainingManaged = true
                    }
                }
            } else if containsManagedHook(in: entries, source: source) {
                remainingManaged = true
            }
        }
        return GroupedRemoval(
            removed: removed,
            remainingManaged: remainingManaged,
            hadInvalidUntouched: hadInvalidUntouched
        )
    }

    private static func validateHookGroups(_ groups: [Any]) throws {
        for entry in groups {
            guard let group = entry as? [String: Any],
                  let hooks = group["hooks"] as? [Any] else {
                throw AgentMonitorHookConfigError.unsupportedConfigShape
            }
            for hook in hooks {
                guard hook is [String: Any] else {
                    throw AgentMonitorHookConfigError.unsupportedConfigShape
                }
            }
        }
    }

    private static func containsManagedHook(
        in groups: [Any],
        source: AgentMonitorSource
    ) -> Bool {
        for entry in groups {
            guard let group = entry as? [String: Any],
                  let hooks = group["hooks"] as? [Any] else {
                continue
            }
            for hook in hooks {
                guard let hook = hook as? [String: Any],
                      let command = hook["command"] as? String else {
                    continue
                }
                if isManagedCommand(command, for: source) {
                    return true
                }
            }
        }
        return false
    }

    private static func containsManagedGroupedHook(
        in hooks: [String: Any],
        source: AgentMonitorSource
    ) -> Bool {
        for value in hooks.values {
            guard let groups = value as? [Any] else {
                continue
            }
            if containsManagedHook(in: groups, source: source) {
                return true
            }
        }
        return false
    }

    private static func cursorInstall(
        before: Data?,
        source: AgentMonitorSource
    ) throws -> TransformResult {
        var root: [String: Any]
        if let before {
            guard let parsed = try parseJSONObject(before) else {
                throw AgentMonitorHookConfigError.invalidJSON
            }
            root = parsed
        } else {
            root = [:]
        }
        var modified = false
        if let rawVersion = root["version"] {
            guard jsonIntegerIsOne(rawVersion) else {
                throw AgentMonitorHookConfigError.unsupportedConfigShape
            }
        } else {
            root["version"] = 1
            modified = true
        }
        var hooks: [String: Any]
        if let rawHooks = root["hooks"] {
            guard let existing = rawHooks as? [String: Any] else {
                throw AgentMonitorHookConfigError.unsupportedConfigShape
            }
            hooks = existing
        } else {
            hooks = [:]
            modified = true
        }
        let added = try addCursorHandlers(
            &hooks,
            source: source
        )
        if added > 0 {
            modified = true
        }
        guard modified else {
            return TransformResult(
                before: before,
                after: before ?? Data(),
                changed: false,
                added: 0,
                removed: 0
            )
        }
        root["hooks"] = hooks
        return TransformResult(
            before: before,
            after: try serializeJSON(root),
            changed: true,
            added: added,
            removed: 0
        )
    }

    private static func addCursorHandlers(
        _ hooks: inout [String: Any],
        source: AgentMonitorSource
    ) throws -> Int {
        let command = currentCommand(for: source)
        var added = 0
        for event in cursorEvents {
            var entries: [Any]
            if let rawEntries = hooks[event] {
                guard let existing = rawEntries as? [Any] else {
                    throw AgentMonitorHookConfigError.unsupportedConfigShape
                }
                try validateCursorEntries(existing)
                if containsManagedCursorHook(
                    in: existing,
                    source: source
                ) {
                    continue
                }
                entries = existing
            } else {
                entries = []
            }
            entries.append([
                "command": command,
                "timeout": 10,
                "failClosed": false,
            ] as [String: Any])
            hooks[event] = entries
            added += 1
        }
        return added
    }

    private static func cursorUninstall(
        before: Data?,
        source: AgentMonitorSource
    ) throws -> TransformResult {
        guard let before else {
            return TransformResult(
                before: nil,
                after: Data(),
                changed: false,
                added: 0,
                removed: 0
            )
        }
        guard let root = try parseJSONObject(before) else {
            throw AgentMonitorHookConfigError.invalidJSON
        }
        if let rawVersion = root["version"], !jsonIntegerIsOne(rawVersion) {
            throw AgentMonitorHookConfigError.unsupportedConfigShape
        }
        guard let rawHooks = root["hooks"] else {
            return TransformResult(
                before: before,
                after: before,
                changed: false,
                added: 0,
                removed: 0
            )
        }
        guard var hooks = rawHooks as? [String: Any] else {
            throw AgentMonitorHookConfigError.unsupportedConfigShape
        }
        var updatedRoot = root
        var removed = 0
        for key in Array(hooks.keys) {
            guard let rawEntries = hooks[key] else {
                continue
            }
            guard let entries = rawEntries as? [Any] else {
                if cursorEvents.contains(key) {
                    throw AgentMonitorHookConfigError.unsupportedConfigShape
                }
                continue
            }
            do {
                try validateCursorEntries(entries)
            } catch {
                if cursorEvents.contains(key) {
                    throw error
                }
                continue
            }
            var removedHere = 0
            let remaining = entries.filter { entry in
                guard let entry = entry as? [String: Any],
                      let command = entry["command"] as? String else {
                    return true
                }
                if isManagedCommand(command, for: source) {
                    removedHere += 1
                    return false
                }
                return true
            }
            guard removedHere > 0 else {
                continue
            }
            removed += removedHere
            if remaining.isEmpty {
                hooks.removeValue(forKey: key)
            } else {
                hooks[key] = remaining
            }
        }
        guard removed > 0 else {
            return TransformResult(
                before: before,
                after: before,
                changed: false,
                added: 0,
                removed: 0
            )
        }
        updatedRoot["hooks"] = hooks
        return TransformResult(
            before: before,
            after: try serializeJSON(updatedRoot),
            changed: true,
            added: 0,
            removed: removed
        )
    }

    private static func validateCursorEntries(_ entries: [Any]) throws {
        for entry in entries {
            guard entry is [String: Any] else {
                throw AgentMonitorHookConfigError.unsupportedConfigShape
            }
        }
    }

    private static func containsManagedCursorHook(
        in entries: [Any],
        source: AgentMonitorSource
    ) -> Bool {
        for entry in entries {
            guard let entry = entry as? [String: Any],
                  let command = entry["command"] as? String else {
                continue
            }
            if isManagedCommand(command, for: source) {
                return true
            }
        }
        return false
    }

    private static func containsManagedCursorHook(
        in hooks: [String: Any],
        source: AgentMonitorSource
    ) -> Bool {
        for value in hooks.values {
            guard let entries = value as? [Any] else {
                continue
            }
            if containsManagedCursorHook(
                in: entries,
                source: source
            ) {
                return true
            }
        }
        return false
    }

    private struct TomlLine {
        let range: Range<String.Index>
        let body: String
    }

    private struct TomlHookBlock {
        let startLine: Int
        let endLine: Int
    }

    private struct TomlBlockFields {
        var event: String?
        var command: String?
        var invalid = false
    }

    private static func kimiInstall(
        before: Data?
    ) throws -> TransformResult {
        let existingText: String
        if let before {
            guard let text = String(data: before, encoding: .utf8) else {
                throw AgentMonitorHookConfigError.unsupportedConfigShape
            }
            existingText = text
        } else {
            existingText = ""
        }
        let lines = tomlLines(existingText)
        let blocks = tomlHookBlocks(in: lines)
        var satisfied = Set<String>()
        for block in blocks {
            let fields = parseTomlBlock(
                lines: lines,
                block: block
            )
            guard !fields.invalid,
                  let event = fields.event,
                  let command = fields.command else {
                continue
            }
            if kimiEvents.contains(event),
               isManagedCommand(command, for: .kimiCode) {
                satisfied.insert(event)
            }
        }
        let missing = kimiEvents.filter { !satisfied.contains($0) }
        guard !missing.isEmpty else {
            return TransformResult(
                before: before,
                after: before ?? Data(),
                changed: false,
                added: 0,
                removed: 0
            )
        }

        let command = currentCommand(for: .kimiCode)
        var output = existingText
        if !output.isEmpty, !output.hasSuffix("\n") {
            output += "\n"
        }
        for event in missing {
            output += "[[hooks]]\n"
            output += "event = \(tomlBasicString(event))\n"
            output += "command = \(tomlBasicString(command))\n"
            output += "timeout = 5\n"
        }
        return TransformResult(
            before: before,
            after: Data(output.utf8),
            changed: true,
            added: missing.count,
            removed: 0
        )
    }

    private static func kimiUninstall(
        before: Data?
    ) throws -> TransformResult {
        guard let before else {
            return TransformResult(
                before: nil,
                after: Data(),
                changed: false,
                added: 0,
                removed: 0
            )
        }
        guard let text = String(data: before, encoding: .utf8) else {
            throw AgentMonitorHookConfigError.unsupportedConfigShape
        }
        let lines = tomlLines(text)
        let blocks = tomlHookBlocks(in: lines)
        var ranges: [Range<String.Index>] = []
        for block in blocks {
            let fields = parseTomlBlock(
                lines: lines,
                block: block
            )
            guard let command = fields.command,
                  isManagedCommand(command, for: .kimiCode) else {
                continue
            }
            var removalEnd = block.endLine
            while removalEnd > block.startLine + 1 {
                let body = normalizedTomlLine(lines[removalEnd - 1].body)
                let trimmed = body.trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
                if trimmed.isEmpty || trimmed.hasPrefix("#") {
                    removalEnd -= 1
                } else {
                    break
                }
            }
            let lower = lines[block.startLine].range.lowerBound
            let upper = lines[removalEnd - 1].range.upperBound
            ranges.append(lower..<upper)
        }
        guard !ranges.isEmpty else {
            return TransformResult(
                before: before,
                after: before,
                changed: false,
                added: 0,
                removed: 0
            )
        }

        var output = ""
        var cursor = text.startIndex
        for range in ranges {
            if range.lowerBound > cursor {
                output += text[cursor..<range.lowerBound]
            }
            if range.upperBound > cursor {
                cursor = range.upperBound
            }
        }
        if cursor < text.endIndex {
            output += text[cursor...]
        }
        return TransformResult(
            before: before,
            after: Data(output.utf8),
            changed: true,
            added: 0,
            removed: ranges.count
        )
    }

    private static func kimiManagedBlockCount(
        in text: String
    ) -> Int {
        let lines = tomlLines(text)
        let blocks = tomlHookBlocks(in: lines)
        var count = 0
        for block in blocks {
            let fields = parseTomlBlock(
                lines: lines,
                block: block
            )
            if let command = fields.command,
               isManagedCommand(command, for: .kimiCode) {
                count += 1
            }
        }
        return count
    }

    private static func tomlLines(_ text: String) -> [TomlLine] {
        var lines: [TomlLine] = []
        var index = text.startIndex
        while index < text.endIndex {
            let start = index
            let newline = text[index...].firstIndex(of: "\n")
            let bodyEnd = newline ?? text.endIndex
            let lineEnd = newline.map { text.index(after: $0) }
                ?? text.endIndex
            lines.append(
                TomlLine(
                    range: start..<lineEnd,
                    body: String(text[start..<bodyEnd])
                )
            )
            index = lineEnd
        }
        return lines
    }

    private static func normalizedTomlLine(
        _ body: String
    ) -> String {
        body.hasSuffix("\r")
            ? String(body.dropLast())
            : body
    }

    private static func isTomlTableHeader(
        _ body: String
    ) -> Bool {
        let normalized = normalizedTomlLine(body)
        let trimmed = normalized.drop(while: {
            $0 == " " || $0 == "\t"
        })
        return trimmed.first == "["
    }

    private static func isTomlHooksHeader(
        _ body: String
    ) -> Bool {
        let normalized = normalizedTomlLine(body)
        let trimmed = normalized.drop(while: {
            $0 == " " || $0 == "\t"
        })
        guard trimmed.hasPrefix("[[") else {
            return false
        }
        let rest = trimmed.dropFirst(2)
        guard let close = rest.range(of: "]]") else {
            return false
        }
        let name = rest[..<close.lowerBound]
            .trimmingCharacters(in: .whitespaces)
        guard name == "hooks" else {
            return false
        }
        let tail = rest[close.upperBound...]
            .trimmingCharacters(in: .whitespaces)
        return tail.isEmpty || tail.hasPrefix("#")
    }

    private static func tomlHookBlocks(
        in lines: [TomlLine]
    ) -> [TomlHookBlock] {
        var headerLines: [(index: Int, hooks: Bool)] = []
        for (index, line) in lines.enumerated() {
            guard isTomlTableHeader(line.body) else {
                continue
            }
            headerLines.append(
                (index, isTomlHooksHeader(line.body))
            )
        }
        var blocks: [TomlHookBlock] = []
        for (position, header) in headerLines.enumerated() {
            guard header.hooks else {
                continue
            }
            let end = position + 1 < headerLines.count
                ? headerLines[position + 1].index
                : lines.count
            blocks.append(
                TomlHookBlock(
                    startLine: header.index,
                    endLine: end
                )
            )
        }
        return blocks
    }

    private static func parseTomlBlock(
        lines: [TomlLine],
        block: TomlHookBlock
    ) -> TomlBlockFields {
        var fields = TomlBlockFields()
        var sawEvent = false
        var sawCommand = false
        for index in (block.startLine + 1)..<block.endLine {
            let body = normalizedTomlLine(lines[index].body)
            let trimmed = body.drop(while: {
                $0 == " " || $0 == "\t"
            })
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                continue
            }
            guard let equals = trimmed.firstIndex(of: "=") else {
                continue
            }
            let rawKey = trimmed[..<equals]
                .trimmingCharacters(in: .whitespaces)
            let key = unquotedTomlKey(rawKey)
            let rawValue = String(trimmed[trimmed.index(after: equals)...])
            if key == "event" {
                if sawEvent {
                    fields.invalid = true
                    continue
                }
                sawEvent = true
                guard let parsed = parseTomlStringValue(rawValue) else {
                    fields.invalid = true
                    continue
                }
                fields.event = parsed
            } else if key == "command" {
                if sawCommand {
                    fields.invalid = true
                    continue
                }
                sawCommand = true
                guard let parsed = parseTomlStringValue(rawValue) else {
                    fields.invalid = true
                    continue
                }
                fields.command = parsed
            }
        }
        return fields
    }

    private static func unquotedTomlKey(
        _ raw: String
    ) -> String {
        guard raw.count >= 2,
              let first = raw.first,
              let last = raw.last,
              (first == "\"" && last == "\"")
                || (first == "'" && last == "'") else {
            return raw
        }
        return String(raw.dropFirst().dropLast())
    }

    private static func parseTomlStringValue(
        _ raw: String
    ) -> String? {
        let trimmed = raw.drop(while: {
            $0 == " " || $0 == "\t"
        })
        guard let first = trimmed.first else {
            return nil
        }
        if first == "\"" {
            return parseTomlBasicString(String(trimmed))
        }
        if first == "'" {
            return parseTomlLiteralString(String(trimmed))
        }
        return nil
    }

    private static func parseTomlBasicString(
        _ raw: String
    ) -> String? {
        let scalars = Array(raw.unicodeScalars)
        guard scalars.first == "\"" else {
            return nil
        }
        var index = 1
        var output = ""
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "\"" {
                let rest = unicodeString(
                    scalars,
                    from: index + 1
                )
                guard isTomlTrailingCommentOrWhitespace(rest) else {
                    return nil
                }
                return output
            }
            if scalar == "\\" {
                index += 1
                guard index < scalars.count else {
                    return nil
                }
                let escape = scalars[index]
                switch escape {
                case "b":
                    output.unicodeScalars.append("\u{08}")
                case "t":
                    output.unicodeScalars.append("\t")
                case "n":
                    output.unicodeScalars.append("\n")
                case "f":
                    output.unicodeScalars.append("\u{0C}")
                case "r":
                    output.unicodeScalars.append("\r")
                case "\"":
                    output.unicodeScalars.append("\"")
                case "\\":
                    output.unicodeScalars.append("\\")
                case "u", "U":
                    let digits = escape == "u" ? 4 : 8
                    guard index + digits < scalars.count else {
                        return nil
                    }
                    var value: UInt32 = 0
                    for offset in 1...digits {
                        guard let digit = hexValue(
                            scalars[index + offset]
                        ) else {
                            return nil
                        }
                        value = (value << 4) | digit
                    }
                    guard let decoded = Unicode.Scalar(value) else {
                        return nil
                    }
                    output.unicodeScalars.append(decoded)
                    index += digits
                default:
                    return nil
                }
                index += 1
                continue
            }
            output.unicodeScalars.append(scalar)
            index += 1
        }
        return nil
    }

    private static func parseTomlLiteralString(
        _ raw: String
    ) -> String? {
        let scalars = Array(raw.unicodeScalars)
        guard scalars.first == "'" else {
            return nil
        }
        var index = 1
        var output = ""
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "'" {
                let rest = unicodeString(
                    scalars,
                    from: index + 1
                )
                guard isTomlTrailingCommentOrWhitespace(rest) else {
                    return nil
                }
                return output
            }
            output.unicodeScalars.append(scalar)
            index += 1
        }
        return nil
    }

    private static func unicodeString(
        _ scalars: [Unicode.Scalar],
        from start: Int
    ) -> String {
        var output = ""
        if start < scalars.count {
            for scalar in scalars[start...] {
                output.unicodeScalars.append(scalar)
            }
        }
        return output
    }

    private static func isTomlTrailingCommentOrWhitespace(
        _ raw: String
    ) -> Bool {
        let trimmed = raw.drop(while: {
            $0 == " " || $0 == "\t" || $0 == "\r"
        })
        return trimmed.isEmpty || trimmed.first == "#"
    }

    private static func hexValue(
        _ scalar: Unicode.Scalar
    ) -> UInt32? {
        switch scalar.value {
        case 48...57:
            return scalar.value - 48
        case 65...70:
            return scalar.value - 55
        case 97...102:
            return scalar.value - 87
        default:
            return nil
        }
    }

    private static func tomlBasicString(
        _ raw: String
    ) -> String {
        var output = "\""
        for scalar in raw.unicodeScalars {
            switch scalar {
            case "\\":
                output += "\\\\"
            case "\"":
                output += "\\\""
            case "\u{08}":
                output += "\\b"
            case "\t":
                output += "\\t"
            case "\n":
                output += "\\n"
            case "\u{0C}":
                output += "\\f"
            case "\r":
                output += "\\r"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    output += String(
                        format: "\\u%04X",
                        scalar.value
                    )
                } else {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        output += "\""
        return output
    }

    private static func enabledState(
        inHooks hooks: [String: Any]
    ) -> HookEnabledState {
        guard let raw = hooks["enabled"] else {
            return .missing
        }
        guard let value = jsonBool(raw) else {
            return .invalid
        }
        return .value(value)
    }

    private static func enabledState(
        inRoot root: [String: Any]?
    ) -> HookEnabledState {
        guard let root else {
            return .missing
        }
        guard let rawHooks = root["hooks"] else {
            return .missing
        }
        guard let hooks = rawHooks as? [String: Any] else {
            return .invalid
        }
        return enabledState(inHooks: hooks)
    }

    private static func syncInstallStateIfNeeded(
        targetURL: URL,
        before: Data?,
        after: Data
    ) throws {
        let beforeRoot: [String: Any]?
        if let before {
            guard let parsed = try? parseJSONObject(before) else {
                return
            }
            beforeRoot = parsed
        } else {
            beforeRoot = nil
        }
        guard let afterRoot = try? parseJSONObject(after) else {
            return
        }
        let beforeState = enabledState(inRoot: beforeRoot)
        let afterState = enabledState(inRoot: afterRoot)
        let key = stateKey(targetURL)
        var state = readInstallState()
        var stateChanged = false

        if let restore = state.zcodeEnabledRestore[key] {
            let restoreState: HookEnabledState = restore.existed
                ? .value(restore.value ?? false)
                : .missing
            if afterState == restoreState {
                state.zcodeEnabledRestore.removeValue(forKey: key)
                stateChanged = true
            }
        } else if afterState == .value(true),
                  beforeState == .missing
                    || beforeState == .value(false) {
            let restore: ZCodeEnabledRestore
            switch beforeState {
            case .missing:
                restore = ZCodeEnabledRestore(
                    existed: false,
                    value: nil
                )
            case .value(let value):
                restore = ZCodeEnabledRestore(
                    existed: true,
                    value: value
                )
            default:
                restore = ZCodeEnabledRestore(
                    existed: false,
                    value: nil
                )
            }
            state.zcodeEnabledRestore[key] = restore
            stateChanged = true
        }

        guard stateChanged else {
            return
        }
        let stateURL = installStateURL
        if state.zcodeEnabledRestore.isEmpty {
            if FileManager.default.fileExists(atPath: stateURL.path) {
                try FileManager.default.removeItem(at: stateURL)
            }
            return
        }
        try ensureDirectory700(stateURL.deletingLastPathComponent())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state) + Data([0x0A])
        try writeAtomic(
            data,
            to: stateURL,
            permissions: 0o600
        )
    }

    private static func readInstallState() -> HookInstallState {
        let url = installStateURL
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(
                  HookInstallState.self,
                  from: data
              ) else {
            return HookInstallState()
        }
        return state
    }

    private static var installStateURL: URL {
        AgentMonitorApprovalPaths.configDirectory
            .appendingPathComponent("agent-monitor", isDirectory: true)
            .appendingPathComponent("hook-install-state.json")
    }

    private static func stateKey(_ targetURL: URL) -> String {
        sha256Hex(Data(targetURL.standardizedFileURL.path.utf8))
    }

    private static func makePreview(
        source: AgentMonitorSource,
        targetURL: URL,
        result: TransformResult,
        now: Date
    ) -> AgentMonitorHookConfigPreview {
        let backupURL: URL?
        if result.changed, result.before != nil {
            backupURL = hookBackupURL(
                source: source,
                targetURL: targetURL,
                now: now
            )
        } else {
            backupURL = nil
        }
        return AgentMonitorHookConfigPreview(
            targetURL: targetURL,
            changed: result.changed,
            beforeSHA256: result.before.map(sha256Hex),
            afterSHA256: sha256Hex(result.after),
            backupURL: backupURL,
            diff: result.changed
                ? renderDiff(
                    targetURL: targetURL,
                    before: result.before,
                    after: result.after
                )
                : "",
            addedCount: result.added,
            removedCount: result.removed,
            afterData: result.after
        )
    }

    private static func hookBackupURL(
        source: AgentMonitorSource,
        targetURL: URL,
        now: Date
    ) -> URL {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [
            .withInternetDateTime,
            .withFractionalSeconds,
        ]
        let timestamp = formatter.string(from: now)
            .replacingOccurrences(of: ":", with: "-")
        let filename = "\(timestamp)-\(source.rawValue)-\(targetURL.lastPathComponent).bak"
        return AgentMonitorApprovalPaths.configDirectory
            .appendingPathComponent(
                "agent-monitor-hook-backups",
                isDirectory: true
            )
            .appendingPathComponent(filename)
    }

    private static func parseJSONObject(
        _ data: Data
    ) throws -> [String: Any]? {
        guard !data.isEmpty else {
            throw AgentMonitorHookConfigError.invalidJSON
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(
                with: data,
                options: []
            )
        } catch {
            throw AgentMonitorHookConfigError.invalidJSON
        }
        guard let root = object as? [String: Any] else {
            throw AgentMonitorHookConfigError.unsupportedConfigShape
        }
        return root
    }

    private static func serializeJSON(
        _ root: [String: Any]
    ) throws -> Data {
        guard JSONSerialization.isValidJSONObject(root) else {
            throw AgentMonitorHookConfigError.invalidJSON
        }
        do {
            return try JSONSerialization.data(
                withJSONObject: root,
                options: [.prettyPrinted, .sortedKeys]
            ) + Data([0x0A])
        } catch {
            throw AgentMonitorHookConfigError.invalidJSON
        }
    }

    private static func jsonBool(
        _ raw: Any?
    ) -> Bool? {
        guard let raw,
              let number = raw as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else {
            return nil
        }
        return number.boolValue
    }

    private static func jsonIntegerIsOne(
        _ raw: Any?
    ) -> Bool {
        guard let raw,
              let number = raw as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return false
        }
        let value = number.doubleValue
        return value.isFinite
            && value == 1
            && value.rounded() == value
    }

    private static func readExistingData(
        at url: URL
    ) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        do {
            return try Data(contentsOf: url)
        } catch {
            throw AgentMonitorHookConfigError.invalidJSON
        }
    }

    private static func ensureDirectory700(
        _ url: URL
    ) throws {
        let manager = FileManager.default
        let target = url.standardizedFileURL
        var cursor = target
        var missing: [URL] = []
        while true {
            var isDirectory: ObjCBool = false
            if manager.fileExists(
                atPath: cursor.path,
                isDirectory: &isDirectory
            ) {
                guard isDirectory.boolValue else {
                    throw AgentMonitorHookConfigError.writeFailed
                }
                break
            }
            missing.append(cursor)
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path {
                break
            }
            cursor = parent
        }
        for directory in missing.reversed() {
            do {
                try manager.createDirectory(
                    at: directory,
                    withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700]
                )
                try manager.setAttributes(
                    [.posixPermissions: 0o700],
                    ofItemAtPath: directory.path
                )
            } catch {
                var isDirectory: ObjCBool = false
                if !manager.fileExists(
                    atPath: directory.path,
                    isDirectory: &isDirectory
                ) || !isDirectory.boolValue {
                    throw error
                }
            }
        }
    }

    private static func existingPermissions(
        at url: URL
    ) -> Int? {
        guard let attributes = try? FileManager.default
            .attributesOfItem(atPath: url.path),
              let number = attributes[.posixPermissions] as? NSNumber else {
            return nil
        }
        return number.intValue
    }

    private static func writeAtomic(
        _ data: Data,
        to url: URL,
        permissions: Int
    ) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: permissions],
            ofItemAtPath: url.path
        )
    }

    private static func renderDiff(
        targetURL: URL,
        before: Data?,
        after: Data
    ) -> String {
        let beforeText = before.map {
            String(decoding: $0, as: UTF8.self)
        } ?? ""
        let afterText = String(decoding: after, as: UTF8.self)
        if beforeText == afterText {
            return ""
        }
        let beforeLines = beforeText.split(
            separator: "\n",
            omittingEmptySubsequences: false
        ).map(String.init)
        let afterLines = afterText.split(
            separator: "\n",
            omittingEmptySubsequences: false
        ).map(String.init)

        var prefix = 0
        while prefix < beforeLines.count,
              prefix < afterLines.count,
              beforeLines[prefix] == afterLines[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < beforeLines.count - prefix,
              suffix < afterLines.count - prefix,
              beforeLines[beforeLines.count - 1 - suffix]
                == afterLines[afterLines.count - 1 - suffix] {
            suffix += 1
        }

        var lines = [
            "--- a/\(targetURL.lastPathComponent)",
            "+++ b/\(targetURL.lastPathComponent)",
        ]
        let oldEnd = beforeLines.count - suffix
        if prefix < oldEnd {
            for index in prefix..<oldEnd where lines.count < 82 {
                lines.append("-" + beforeLines[index])
            }
        }
        let newEnd = afterLines.count - suffix
        if prefix < newEnd {
            for index in prefix..<newEnd where lines.count < 82 {
                lines.append("+" + afterLines[index])
            }
        }
        if prefix < oldEnd || prefix < newEnd,
           lines.count >= 82 {
            lines.append("…（预览已截断）")
        }
        return lines.joined(separator: "\n")
    }

    private static func shellQuote(
        _ value: String
    ) -> String {
        let safe = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-"
        )
        if value.unicodeScalars.allSatisfy({ safe.contains($0) }) {
            return value
        }
        return "'" + value.replacingOccurrences(
            of: "'",
            with: "'\"'\"'"
        ) + "'"
    }

    private static func sha256Hex(
        _ data: Data
    ) -> String {
        SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
    }
}
