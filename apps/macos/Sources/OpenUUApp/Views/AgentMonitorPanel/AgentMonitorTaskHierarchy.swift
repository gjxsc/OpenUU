import Foundation

struct AgentMonitorRunningApp: Equatable, Sendable {
    let bundleID: String
    let name: String
    let isInstalledOnly: Bool
    let iconPNGBase64: String?

    init(
        bundleID: String,
        name: String,
        isInstalledOnly: Bool = false,
        iconPNGBase64: String? = nil
    ) {
        self.bundleID = bundleID
        self.name = name
        self.isInstalledOnly = isInstalledOnly
        self.iconPNGBase64 = iconPNGBase64
    }
}

enum AgentMonitorRunningAppClassifier {
    static func source(for app: AgentMonitorRunningApp) -> AgentMonitorSource? {
        guard !app.isInstalledOnly else {
            return nil
        }
        let bundle = app.bundleID
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let name = app.name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        if bundle == "com.openai.codex"
            || bundle.hasPrefix("com.openai.codex.")
            || name == "codex"
            || name.hasPrefix("codex ") {
            return .codex
        }
        if bundle == "com.google.antigravity"
            || bundle.hasPrefix("com.google.antigravity.")
            || name == "antigravity"
            || name.hasPrefix("antigravity ") {
            return .antigravity
        }
        if bundle == "com.stablyai.orca"
            || bundle.hasPrefix("com.stablyai.orca.")
            || name == "orca"
            || name.hasPrefix("orca ") {
            return .orca
        }
        if bundle == "com.anthropic.claudefordesktop"
            || bundle == "ai.usemagpie.claude-desktop"
            || bundle.contains("claudecode")
            || bundle.contains("claude.code")
            || bundle.contains("claude-code")
            || name == "claude"
            || name == "claude magpie"
            || name.contains("claude code")
            || name.contains("claude-code") {
            return .claudeCode
        }
        if bundle == "dev.zcode.app"
            || bundle.hasPrefix("dev.zcode.app.")
            || name == "zcode"
            || name.hasPrefix("zcode ") {
            return .zcode
        }
        if bundle == "com.minimax.agent.cn"
            || bundle.hasPrefix("com.minimax.agent.")
            || name == "minimax code"
            || name.hasPrefix("minimax code ") {
            return .minimaxCode
        }
        if bundle == "com.todesktop.230313mzl4w4u92"
            || bundle.hasPrefix("com.todesktop.230313mzl4w4u92.")
            || name == "cursor"
            || name.hasPrefix("cursor ")
            || name == "grok build"
            || name.hasPrefix("grok build ") {
            return .cursor
        }
        if bundle == "com.tencent.workbuddy.mac"
            || bundle.hasPrefix("com.tencent.workbuddy.")
            || name == "workbuddy"
            || name.hasPrefix("workbuddy ") {
            return .workbuddy
        }
        if bundle == "com.trae.app"
            || bundle == "cn.trae.solo.app"
            || bundle.hasPrefix("com.trae.")
            || bundle.hasPrefix("cn.trae.")
            || name == "trae"
            || name.hasPrefix("trae ")
            || name == "trae cn"
            || name == "trae solo" {
            return .trae
        }
        if bundle == "com.google.geminimacos"
            || name == "gemini" {
            return .gemini
        }
        return nil
    }

    static func canonicalBundleIDs(
        for source: AgentMonitorSource
    ) -> [String] {
        switch source {
        case .codex:
            return ["com.openai.codex"]
        case .antigravity:
            return ["com.google.antigravity"]
        case .orca:
            return ["com.stablyai.orca"]
        case .claudeCode:
            return [
                "com.anthropic.claudefordesktop",
                "ai.usemagpie.claude-desktop",
            ]
        case .zcode:
            return ["dev.zcode.app"]
        case .minimaxCode:
            return ["com.minimax.agent.cn"]
        case .cursor:
            return ["com.todesktop.230313mzl4w4u92"]
        case .workbuddy:
            return ["com.tencent.workbuddy.mac"]
        case .trae:
            return [
                "com.trae.app",
                "cn.trae.solo.app",
            ]
        case .gemini:
            return ["com.google.GeminiMacOS"]
        case .kimiCode, .deepseekHarness, .codebuddy, .t3Code:
            return []
        }
    }

    static func preferredApp(
        for source: AgentMonitorSource,
        among apps: [AgentMonitorRunningApp]
    ) -> AgentMonitorRunningApp? {
        let matches = apps.filter { self.source(for: $0) == source }
        guard !matches.isEmpty else {
            return nil
        }
        let canonicalBundleIDs = canonicalBundleIDs(for: source)
        for bundleID in canonicalBundleIDs {
            if let preferred = matches.first(where: {
                $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame
            }) {
                return preferred
            }
        }
        return matches.sorted { lhs, rhs in
            let leftName = lhs.name.lowercased()
            let rightName = rhs.name.lowercased()
            if leftName != rightName {
                return leftName < rightName
            }
            return lhs.bundleID.lowercased() < rhs.bundleID.lowercased()
        }.first
    }
}

enum AgentMonitorTaskHighlight: String, CaseIterable, Sendable {
    case pending
    case running
    case ended

    var displayName: String {
        switch self {
        case .pending: return "待处理"
        case .running: return "进行中"
        case .ended: return "已结束"
        }
    }
}

struct AgentMonitorHighlightCounts: Equatable, Sendable {
    var pending: Int = 0
    var running: Int = 0
    var ended: Int = 0

    var total: Int {
        pending + running + ended
    }

    var hasAny: Bool {
        total > 0
    }

    var ordered: [(highlight: AgentMonitorTaskHighlight, count: Int)] {
        [
            (.pending, pending),
            (.running, running),
            (.ended, ended),
        ].filter { $0.count > 0 }
    }

    mutating func add(_ highlight: AgentMonitorTaskHighlight) {
        switch highlight {
        case .pending:
            pending += 1
        case .running:
            running += 1
        case .ended:
            ended += 1
        }
    }

    static func + (lhs: AgentMonitorHighlightCounts, rhs: AgentMonitorHighlightCounts) -> AgentMonitorHighlightCounts {
        AgentMonitorHighlightCounts(
            pending: lhs.pending + rhs.pending,
            running: lhs.running + rhs.running,
            ended: lhs.ended + rhs.ended
        )
    }

    var accessibilityText: String {
        let parts = ordered.map { "\($0.highlight.displayName) \($0.count)" }
        return parts.isEmpty ? "无状态提示" : parts.joined(separator: "，")
    }
}

struct AgentMonitorAgentSummary: Identifiable, Equatable, Sendable {
    let hostKey: String
    let hostDisplayName: String
    let source: AgentMonitorSource
    let taskCount: Int
    let highlights: AgentMonitorHighlightCounts
    let latestUpdatedAt: Date

    var id: String {
        "\(hostKey)|\(source.rawValue)"
    }

    var displayName: String {
        source.displayName
    }
}

struct AgentMonitorHostSummary: Identifiable, Equatable, Sendable {
    let hostKey: String
    let hostDeviceID: String?
    let displayName: String
    let agents: [AgentMonitorAgentSummary]
    let highlights: AgentMonitorHighlightCounts
    let latestUpdatedAt: Date?
    let isAuthorized: Bool

    var id: String {
        hostKey
    }

    var hasStartedAgents: Bool {
        !agents.isEmpty
    }
}
