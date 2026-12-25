import AppKit
import SwiftUI

struct AgentMonitorTasksSection: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    private var currentHost: AgentMonitorHostSummary? {
        guard let hostKey = model.selectedHostKey else {
            return nil
        }
        return model.controlledHostSummaries.first(where: { $0.hostKey == hostKey })
    }

    private var currentAgent: AgentMonitorAgentSummary? {
        guard let hostKey = model.selectedHostKey,
              let source = model.selectedAgentSource else {
            return nil
        }
        return model.agentSummary(hostKey: hostKey, source: source)
    }

    private var isAtTaskList: Bool {
        currentHost != nil && currentAgent != nil
    }

    var body: some View {
        VStack(spacing: 8) {
            AgentMonitorTaskFilterBar(model: model, palette: palette)
            AgentMonitorHierarchyHeader(
                model: model,
                host: currentHost,
                agent: currentAgent,
                palette: palette,
                reduceMotion: reduceMotion
            )
            if isAtTaskList {
                AgentMonitorGroupTabs(
                    model: model,
                    palette: palette,
                    reduceMotion: reduceMotion
                )
            }

            GeometryReader { proxy in
                if proxy.size.width >= 540 {
                    HStack(alignment: .top, spacing: 12) {
                        AgentMonitorHierarchyListPane(
                            model: model,
                            host: currentHost,
                            agent: currentAgent,
                            palette: palette,
                            reduceMotion: reduceMotion
                        )
                        .frame(width: 240)

                        AgentMonitorHierarchyDetailPane(
                            model: model,
                            host: currentHost,
                            agent: currentAgent,
                            palette: palette
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                } else {
                    VStack(spacing: 10) {
                        AgentMonitorHierarchyListPane(
                            model: model,
                            host: currentHost,
                            agent: currentAgent,
                            palette: palette,
                            reduceMotion: reduceMotion
                        )
                        .frame(height: min(240, max(150, proxy.size.height * 0.40)))

                        AgentMonitorHierarchyDetailPane(
                            model: model,
                            host: currentHost,
                            agent: currentAgent,
                            palette: palette
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
    }
}

struct AgentMonitorHierarchyHeader: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let host: AgentMonitorHostSummary?
    let agent: AgentMonitorAgentSummary?
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    var body: some View {
        HStack(spacing: 6) {
            if host != nil {
                Button {
                    withOptionalMotion(reduceMotion) {
                        if agent != nil {
                            model.navigateToHostAgents()
                        } else {
                            model.navigateToControlledHosts()
                        }
                    }
                } label: {
                    Label("返回", systemImage: "chevron.left")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.accent)
                .help(agent != nil ? "返回 Coding Agent 列表" : "返回被控主机列表")
                .accessibilityLabel(agent != nil ? "返回该主机的 Coding Agent 列表" : "返回被控主机列表")
            }

            Button {
                withOptionalMotion(reduceMotion) {
                    model.navigateToControlledHosts()
                }
            } label: {
                Text("被控主机")
                    .font(.system(size: 11.5, weight: host == nil ? .semibold : .medium))
                    .foregroundStyle(host == nil ? Color.primary : palette.accent)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .disabled(host == nil)
            .accessibilityLabel("被控主机列表")

            if let host {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Button {
                    withOptionalMotion(reduceMotion) {
                        model.navigateToHostAgents()
                    }
                } label: {
                    Text(host.displayName)
                        .font(.system(size: 11.5, weight: agent == nil ? .semibold : .medium))
                        .foregroundStyle(agent == nil ? Color.primary : palette.accent)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .disabled(agent == nil)
                .accessibilityLabel("\(host.displayName) 的 Coding Agent 列表")

                if agent == nil {
                    AgentMonitorCompactActionButton(
                        title: "连接整台电脑",
                        systemImage: "desktopcomputer",
                        palette: palette,
                        accessibilityLabel: "连接整台电脑：\(host.displayName)",
                        help: "通过 OpenUU 连接 \(host.displayName) 并打开整台电脑桌面"
                    ) {
                        _ = model.openRemoteDesktop(for: host)
                    }
                    .padding(.leading, 2)
                }
            }

            if let host, let agent {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(agent.displayName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                AgentMonitorCompactActionButton(
                    title: "打开此应用",
                    systemImage: "arrow.up.forward.app",
                    palette: palette,
                    accessibilityLabel: "打开此应用：\(agent.displayName) @ \(host.displayName)",
                    help: "通过 OpenUU 直接打开 \(host.displayName) 上正在运行的 \(agent.displayName)"
                ) {
                    _ = model.openRemoteApp(for: agent, host: host)
                }
                .padding(.leading, 2)
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                ForEach(AgentMonitorTaskHighlight.allCases, id: \.rawValue) { highlight in
                    HStack(spacing: 3) {
                        Circle()
                            .fill(agentHighlightColor(highlight, palette: palette))
                            .frame(width: 6, height: 6)
                            .overlay(
                                Circle()
                                    .stroke(Color.black.opacity(0.18), lineWidth: 0.5)
                            )
                        Text(highlight.displayName)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("亮点图例：待处理黄色，进行中绿色，已结束红色")
        }
        .frame(minHeight: 18)
    }
}

struct AgentMonitorHierarchyListPane: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let host: AgentMonitorHostSummary?
    let agent: AgentMonitorAgentSummary?
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    var body: some View {
        Group {
            if let host, let agent {
                AgentMonitorHierarchyTaskList(
                    model: model,
                    host: host,
                    agent: agent,
                    palette: palette,
                    reduceMotion: reduceMotion
                )
            } else if let host {
                AgentMonitorHierarchyAgentList(
                    model: model,
                    host: host,
                    palette: palette,
                    reduceMotion: reduceMotion
                )
            } else {
                AgentMonitorHierarchyHostList(
                    model: model,
                    palette: palette,
                    reduceMotion: reduceMotion
                )
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

struct AgentMonitorHierarchyDetailPane: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let host: AgentMonitorHostSummary?
    let agent: AgentMonitorAgentSummary?
    let palette: AgentMonitorSurfacePalette

    private var contextTask: AgentMonitorTask? {
        guard let host, let agent, let task = model.selectedTask,
              task.hostAlias == host.hostKey,
              task.source == agent.source else {
            return nil
        }
        return task
    }

    var body: some View {
        Group {
            if let task = contextTask {
                AgentMonitorTaskDetailContent(
                    model: model,
                    task: task,
                    palette: palette
                )
            } else if let host, let agent {
                AgentMonitorAgentOverview(
                    model: model,
                    host: host,
                    agent: agent,
                    palette: palette
                )
            } else if let host {
                AgentMonitorHostOverview(
                    model: model,
                    host: host,
                    palette: palette
                )
            } else {
                AgentMonitorEmptyStateView(
                    icon: "desktopcomputer",
                    title: "选择被控主机",
                    message: "默认展示当前被控主机列表；GUI 工具按 OpenUU 运行应用列表判定已启动，CLI 工具按最近 15 分钟活跃会话判定“已启动（活跃会话）”；未启动的不显示。进入主机后可继续查看 Coding Agent 与任务列表。",
                    palette: palette
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(palette.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(palette.border, lineWidth: palette.borderWidth)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct AgentMonitorHierarchyHostList: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    private var hosts: [AgentMonitorHostSummary] {
        model.filteredHostSummaries
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                if hosts.isEmpty {
                    AgentMonitorEmptyStateView(
                        icon: model.hasActiveTaskFilters
                            ? "line.3.horizontal.decrease.circle"
                            : "desktopcomputer",
                        title: model.hasActiveTaskFilters
                            ? "没有符合条件的被控主机"
                            : "暂无被控主机",
                        message: model.hasActiveTaskFilters
                            ? "调整搜索、来源或未读筛选后再试。"
                            : "连接被控设备并按 Coding 模式授权后，这里会显示被控主机与已启动的 Coding Agent。",
                        palette: palette
                    )
                } else {
                    ForEach(hosts) { host in
                        AgentMonitorHostRow(
                            model: model,
                            host: host,
                            palette: palette,
                            reduceMotion: reduceMotion
                        )
                    }
                }
            }
            .padding(.vertical, 2)
            .padding(.trailing, 4)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

struct AgentMonitorCompactActionButton: View {
    let title: String
    let systemImage: String
    let palette: AgentMonitorSurfacePalette
    var accessibilityLabel: String? = nil
    var help: String? = nil
    var expandsWidth: Bool = false
    let action: () -> Void

    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    @Environment(\.agentMonitorShowsKeyboardFocus) private var showsKeyboardFocus

    private var showsFocusRing: Bool {
        showsKeyboardFocus && isFocused
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .frame(
                maxWidth: expandsWidth ? .infinity : nil,
                alignment: expandsWidth ? .center : .leading
            )
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovered ? palette.selectedFill : palette.subtleFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(
                        showsFocusRing ? palette.accent : palette.border,
                        lineWidth: showsFocusRing
                            ? (palette.increaseContrast ? 2.5 : 1.5)
                            : palette.borderWidth
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .focusable()
        .focused($isFocused)
        .onHover { isHovered = $0 }
        .accessibilityLabel(Text(accessibilityLabel ?? title))
        .help(help ?? title)
    }
}

struct AgentMonitorHostRow: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let host: AgentMonitorHostSummary
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    @Environment(\.agentMonitorShowsKeyboardFocus) private var showsKeyboardFocus

    private var showsFocusRing: Bool {
        showsKeyboardFocus && isFocused
    }

    private var accessibilityText: String {
        let agentsText = host.agents.isEmpty
            ? "暂无已启动的 Coding Agent"
            : "\(host.agents.count) 个已启动的 Coding Agent：\(host.agents.map(\.displayName).joined(separator: "、"))"
        return "\(host.displayName)，\(agentsText)，\(host.highlights.accessibilityText)"
    }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                withOptionalMotion(reduceMotion) {
                    model.openHost(host.hostKey)
                }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.accent)
                            .accessibilityHidden(true)
                        Text(host.displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 2)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    HStack(spacing: 5) {
                        Text(
                            host.agents.isEmpty
                                ? "暂无已启动的 Coding Agent"
                                : "\(host.agents.count) 个已启动的 Coding Agent"
                        )
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        Spacer(minLength: 0)
                        AgentMonitorHighlightDots(
                            counts: host.highlights,
                            palette: palette
                        )
                    }
                    if !host.agents.isEmpty {
                        Text(host.agents.map(\.displayName).joined(separator: " · "))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable()
            .focused($isFocused)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(accessibilityText))
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(Text("进入该主机的 Coding Agent 列表"))

            AgentMonitorCompactActionButton(
                title: "连接整台桌面",
                systemImage: "desktopcomputer",
                palette: palette,
                accessibilityLabel: "连接整台桌面：\(host.displayName)",
                help: "通过 OpenUU 连接 \(host.displayName) 并打开整台电脑桌面",
                expandsWidth: true
            ) {
                _ = model.openRemoteDesktop(for: host)
            }
            .padding(.horizontal, 9)
            .padding(.bottom, 9)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovered ? palette.subtleFill : palette.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(
                    showsFocusRing
                        ? palette.accent
                        : palette.border,
                    lineWidth: showsFocusRing
                        ? (palette.increaseContrast ? 3 : 2)
                        : palette.borderWidth
                )
        )
        .onHover { isHovered = $0 }
    }
}

struct AgentMonitorHierarchyAgentList: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let host: AgentMonitorHostSummary
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    private var agents: [AgentMonitorAgentSummary] {
        model.filteredHostSummaries
            .first(where: { $0.hostKey == host.hostKey })?
            .agents ?? []
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                if agents.isEmpty {
                    AgentMonitorEmptyStateView(
                        icon: model.hasActiveTaskFilters
                            ? "line.3.horizontal.decrease.circle"
                            : "play.circle",
                        title: model.hasActiveTaskFilters
                            ? "没有符合条件的 Coding Agent"
                            : "该主机暂无已启动的 Coding Agent",
                        message: model.hasActiveTaskFilters
                            ? "调整搜索、来源或未读筛选后再试。"
                            : "仅显示被控端当前运行中的 Coding Agent；未打开或已关闭的应用不会显示。请确认远端已开启 Coding 模式。",
                        palette: palette
                    )
                } else {
                    ForEach(agents) { agent in
                        AgentMonitorAgentRow(
                            model: model,
                            host: host,
                            agent: agent,
                            palette: palette,
                            reduceMotion: reduceMotion
                        )
                    }
                }
            }
            .padding(.vertical, 2)
            .padding(.trailing, 4)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

struct AgentMonitorAgentRow: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let host: AgentMonitorHostSummary
    let agent: AgentMonitorAgentSummary
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    @Environment(\.agentMonitorShowsKeyboardFocus) private var showsKeyboardFocus

    private var showsFocusRing: Bool {
        showsKeyboardFocus && isFocused
    }

    private var accessibilityText: String {
        "\(agent.displayName)，\(agent.taskCount) 个任务，\(agent.highlights.accessibilityText)"
    }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                withOptionalMotion(reduceMotion) {
                    model.openAgent(hostKey: agent.hostKey, source: agent.source)
                }
            } label: {
                let runningApp = model.runningApp(for: agent.source, preferredHostKey: agent.hostKey)
                HStack(spacing: 8) {
                    AgentMonitorSourceIconView(
                        source: agent.source,
                        iconPNGBase64: runningApp?.iconPNGBase64,
                        bundleID: runningApp?.bundleID,
                        size: 24,
                        fallbackFontSize: 13,
                        accentColor: palette.accent
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(agent.displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("\(agent.taskCount) 个任务")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    AgentMonitorHighlightDots(
                        counts: agent.highlights,
                        palette: palette
                    )
                }
                .padding(.vertical, 9)
                .padding(.leading, 9)
                .padding(.trailing, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable()
            .focused($isFocused)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(accessibilityText))
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(Text("进入该 Coding Agent 的任务列表"))

            AgentMonitorCompactActionButton(
                title: "打开此应用",
                systemImage: "arrow.up.forward.app",
                palette: palette,
                accessibilityLabel: "打开此应用：\(agent.displayName) @ \(host.displayName)",
                help: "通过 OpenUU 直接打开 \(host.displayName) 上正在运行的 \(agent.displayName)"
            ) {
                _ = model.openRemoteApp(for: agent, host: host)
            }
            .padding(.trailing, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovered ? palette.subtleFill : palette.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(
                    showsFocusRing ? palette.accent : palette.border,
                    lineWidth: showsFocusRing
                        ? (palette.increaseContrast ? 3 : 2)
                        : palette.borderWidth
                )
        )
        .onHover { isHovered = $0 }
    }
}

struct AgentMonitorHierarchyTaskList: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let host: AgentMonitorHostSummary
    let agent: AgentMonitorAgentSummary
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    @State private var collapsedProjectIDs: Set<String> = []

    private var tasks: [AgentMonitorTask] {
        model.hierarchyTasks(hostKey: host.hostKey, source: agent.source)
    }

    private var projects: [AgentMonitorTaskProjectNode] {
        AgentMonitorTaskTreeBuilder.build(
            tasks: tasks,
            hostKey: host.hostKey,
            source: agent.source
        )
    }

    private var emptyMessage: String {
        if model.hasActiveTaskFilters {
            return "调整搜索、来源或未读筛选后再试；不会显示样例或虚构任务。"
        }
        switch model.selectedGroup {
        case .all:
            return "该 Coding Agent 当前没有已同步的编码任务。"
        case .pending:
            return "该 Coding Agent 当前没有等待批准或等待回复的任务。"
        case .abnormal:
            return "该 Coding Agent 当前没有异常、失败或受限任务。"
        case .running:
            return "该 Coding Agent 当前没有进行中的任务。"
        case .ended:
            return "该 Coding Agent 当前没有已结束的任务。"
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                if tasks.isEmpty {
                    AgentMonitorEmptyStateView(
                        icon: model.selectedGroup == .pending
                            ? "bell.badge"
                            : "tray",
                        title: "当前分组暂无任务",
                        message: emptyMessage,
                        palette: palette
                    )
                } else {
                    ForEach(projects) { project in
                        AgentMonitorTaskProjectGroupView(
                            model: model,
                            project: project,
                            palette: palette,
                            reduceMotion: reduceMotion,
                            collapsedProjectIDs: $collapsedProjectIDs
                        )
                    }
                }
            }
            .padding(.vertical, 2)
            .padding(.trailing, 4)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

struct AgentMonitorTaskProjectGroupView: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let project: AgentMonitorTaskProjectNode
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool
    @Binding var collapsedProjectIDs: Set<String>

    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    @Environment(\.agentMonitorShowsKeyboardFocus) private var showsKeyboardFocus

    private var isCollapsed: Bool {
        collapsedProjectIDs.contains(project.id)
    }

    private var showsFocusRing: Bool {
        showsKeyboardFocus && isFocused
    }

    private var highlights: AgentMonitorHighlightCounts {
        model.highlightCounts(for: project.tasks)
    }

    private var isFallbackProject: Bool {
        project.title.hasPrefix("Codex 项目 #")
    }

    var body: some View {
        VStack(spacing: 1) {
            HStack(spacing: 2) {
                Button {
                    withOptionalMotion(reduceMotion) {
                        if isCollapsed {
                            collapsedProjectIDs.remove(project.id)
                        } else {
                            collapsedProjectIDs.insert(project.id)
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 8)
                            .accessibilityHidden(true)
                        Image(systemName: isFallbackProject ? "folder" : "folder.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(isFallbackProject ? .secondary : palette.accent)
                            .accessibilityHidden(true)
                        Text(project.title)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 2)
                        AgentMonitorHighlightDots(
                            counts: highlights,
                            palette: palette
                        )
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(
                                showsFocusRing ? palette.accent : Color.clear,
                                lineWidth: showsFocusRing
                                    ? (palette.increaseContrast ? 2.5 : 1.5)
                                    : 0
                            )
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable()
                .focused($isFocused)
                .onHover { isHovered = $0 }
                .accessibilityLabel(
                    Text(
                        "项目 \(project.title)，\(project.sessions.count) 个会话，\(project.tasks.count) 个任务，\(highlights.accessibilityText)，\(isCollapsed ? "已折叠" : "已展开")"
                    )
                )
                .accessibilityHint(Text(isCollapsed ? "展开项目会话列表" : "折叠项目会话列表"))
                .help(isCollapsed ? "展开项目" : "折叠项目")

                Button {
                    let firstTask = project.tasks.first
                    let hostKey = firstTask?.hostAlias ?? model.selectedHostKey ?? ""
                    let hostDeviceID = model.controlledHostSummaries.first(where: { $0.hostKey == hostKey })?.hostDeviceID
                    withOptionalMotion(reduceMotion) {
                        model.openNoteComposer(
                            scope: .project,
                            hostKey: hostKey,
                            hostDeviceID: hostDeviceID,
                            hostDisplayName: hostKey.isEmpty ? "本机" : model.displayHostName(forHostAlias: hostKey),
                            source: firstTask?.source ?? model.selectedAgentSource,
                            projectName: project.title
                        )
                    }
                } label: {
                    Image(systemName: "note.text.badge.plus")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("为项目「\(project.title)」创建记事本")
                .accessibilityLabel(Text("为项目 \(project.title) 创建记事本"))
            }

            if !isCollapsed {
                ForEach(project.sessions) { session in
                    AgentMonitorTaskSessionGroupView(
                        model: model,
                        session: session,
                        palette: palette,
                        reduceMotion: reduceMotion
                    )
                }
            }
        }
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(palette.subtleFill.opacity(0.28))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(
                    palette.increaseContrast ? palette.border : Color.clear,
                    lineWidth: palette.borderWidth
                )
        )
    }
}

struct AgentMonitorTaskSessionGroupView: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let session: AgentMonitorTaskSessionNode
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    @Environment(\.agentMonitorShowsKeyboardFocus) private var showsKeyboardFocus

    private var primaryTask: AgentMonitorTask? {
        if let selectedID = model.selectedTaskID,
           let selected = session.tasks.first(where: { $0.id == selectedID }) {
            return selected
        }
        return session.tasks.first
    }

    private var showsFocusRing: Bool {
        showsKeyboardFocus && isFocused
    }

    private var isSelected: Bool {
        guard let selectedTaskID = model.selectedTaskID else {
            return false
        }
        return session.tasks.contains(where: { $0.id == selectedTaskID })
    }

    private var relativeTime: String {
        guard let task = primaryTask else {
            return ""
        }
        return AgentMonitorRelativeTime.string(
            from: task.updatedAt,
            to: model.referenceTime
        )
    }

    private var statusSubtitle: String {
        guard let task = primaryTask else {
            return ""
        }
        if task.needsReview(at: model.referenceTime) {
            return "\(task.phase.displayName) · \(relativeTime) · 需复查"
        }
        return "\(task.phase.displayName) · \(relativeTime)"
    }

    private var accessibilityText: String {
        guard let task = primaryTask else {
            return "会话 \(session.title)"
        }
        var parts: [String] = [
            "会话 \(session.title)",
            task.phase.displayName,
            relativeTime,
        ]
        for highlight in model.highlights(for: task) {
            parts.append("\(highlight.displayName)亮点")
        }
        if task.needsReview(at: model.referenceTime) {
            parts.append("需要复查")
        }
        if model.isTaskUnread(task.id) {
            parts.append("未读")
        }
        if model.isTaskMuted(task.id) {
            parts.append("已静音")
        }
        return parts.joined(separator: "，")
    }

    var body: some View {
        if let task = primaryTask {
            Button {
                withOptionalMotion(reduceMotion) {
                    model.selectTask(task.id)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: task.phase.symbolName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(agentPhaseColor(task.phase, palette: palette))
                        .frame(width: 12)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(session.title)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(statusSubtitle)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 2)
                    if model.isTaskUnread(task.id) {
                        Circle()
                            .fill(palette.accent)
                            .frame(width: 5, height: 5)
                            .accessibilityHidden(true)
                    }
                    if model.isTaskMuted(task.id) {
                        Image(systemName: "speaker.slash.fill")
                            .font(.system(size: 8.5))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    ForEach(model.highlights(for: task), id: \.rawValue) { highlight in
                        Circle()
                            .fill(agentHighlightColor(highlight, palette: palette))
                            .frame(width: 6.5, height: 6.5)
                            .overlay(
                                Circle()
                                    .stroke(Color.black.opacity(0.18), lineWidth: 0.5)
                            )
                            .accessibilityHidden(true)
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            isSelected
                                ? palette.selectedFill
                                : (isHovered ? palette.subtleFill.opacity(0.75) : Color.clear)
                        )
                        .padding(.horizontal, 4)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(
                            showsFocusRing
                                ? palette.accent
                                : (isSelected ? palette.accent.opacity(0.7) : Color.clear),
                            lineWidth: showsFocusRing
                                ? (palette.increaseContrast ? 2.5 : 1.5)
                                : 1
                        )
                        .padding(.horizontal, 4)
                        .allowsHitTesting(false)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable()
            .focused($isFocused)
            .onHover { isHovered = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(accessibilityText))
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityHint(Text("查看该会话的状态、详情与时间线"))
            .help("查看会话详情")
        }
    }
}

struct AgentMonitorHostOverview: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let host: AgentMonitorHostSummary
    let palette: AgentMonitorSurfacePalette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 8) {
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(palette.accent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(host.displayName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text(host.isAuthorized ? "已建立 Agent 监控授权" : "任务投影来源")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    AgentMonitorHighlightDots(
                        counts: host.highlights,
                        palette: palette
                    )
                }

                HStack(spacing: 8) {
                    AgentMonitorSummaryPill(
                        icon: "app.badge",
                        text: "\(host.agents.count) 个已启动的 Coding Agent",
                        tone: host.agents.isEmpty ? .neutral : .accent,
                        palette: palette
                    )
                    AgentMonitorSummaryPill(
                        icon: "checklist",
                        text: "\(host.agents.reduce(0) { $0 + $1.taskCount }) 个任务",
                        tone: .neutral,
                        palette: palette
                    )
                }

                if host.agents.isEmpty {
                    Text("该主机当前没有已启动的 Coding Agent；未启动的来源不展示。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        AgentMonitorDetailSectionHeader(
                            title: "已启动的 Coding Agent",
                            count: host.agents.count,
                            palette: palette
                        )
                        ForEach(host.agents) { agent in
                            let runningApp = model.runningApp(for: agent.source, preferredHostKey: host.hostKey)
                            HStack(spacing: 7) {
                                AgentMonitorSourceIconView(
                                    source: agent.source,
                                    iconPNGBase64: runningApp?.iconPNGBase64,
                                    bundleID: runningApp?.bundleID,
                                    size: 18,
                                    fallbackFontSize: 11,
                                    accentColor: palette.accent
                                )
                                Text(agent.displayName)
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text("\(agent.taskCount) 个任务")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 0)
                                AgentMonitorHighlightDots(
                                    counts: agent.highlights,
                                    palette: palette
                                )
                            }
                            .padding(.vertical, 5)
                            .padding(.horizontal, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(palette.subtleFill.opacity(0.7))
                            )
                        }
                    }
                }

                Text("点击左侧 Coding Agent 可查看它的任务列表。亮点：待处理黄色、进行中绿色、已结束红色；未启动的 Agent 不显示。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct AgentMonitorAgentOverview: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let host: AgentMonitorHostSummary
    let agent: AgentMonitorAgentSummary
    let palette: AgentMonitorSurfacePalette

    private var health: AgentMonitorSourceHealth {
        model.sourceHealth(for: agent.source)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                let runningApp = model.runningApp(for: agent.source, preferredHostKey: host.hostKey)
                HStack(spacing: 8) {
                    AgentMonitorSourceIconView(
                        source: agent.source,
                        iconPNGBase64: runningApp?.iconPNGBase64,
                        bundleID: runningApp?.bundleID,
                        size: 26,
                        fallbackFontSize: 16,
                        accentColor: palette.accent
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(agent.displayName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text(host.displayName)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    AgentMonitorStatusChip(
                        text: health.status.displayName,
                        color: agentSourceStatusColor(health.status, palette: palette),
                        palette: palette
                    )
                }

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), alignment: .leading),
                        GridItem(.flexible(), alignment: .leading),
                    ],
                    alignment: .leading,
                    spacing: 6
                ) {
                    AgentMonitorSummaryPill(
                        icon: "checklist",
                        text: "\(agent.taskCount) 个任务",
                        tone: .neutral,
                        palette: palette
                    )
                    AgentMonitorSummaryPill(
                        icon: "bell.badge",
                        text: "待处理 \(agent.highlights.pending)",
                        tone: agent.highlights.pending > 0 ? .attention : .neutral,
                        palette: palette
                    )
                    AgentMonitorSummaryPill(
                        icon: "play.circle",
                        text: "进行中 \(agent.highlights.running)",
                        tone: agent.highlights.running > 0 ? .success : .neutral,
                        palette: palette
                    )
                    AgentMonitorSummaryPill(
                        icon: "checkmark.circle",
                        text: "已结束 \(agent.highlights.ended)",
                        tone: .neutral,
                        palette: palette
                    )
                }

                Text("从左侧任务列表选择一个任务查看详情。查看已结束任务后，该任务的红色亮点与各层级对应计数会消除；待处理任务处理完成后，黄色亮点会消除。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("仅展示任务状态、项目/任务名、阶段与时间线；不读取提示词、回复、完整会话或文件路径。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct AgentMonitorTaskFilterBar: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette

    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField(
                    "搜索来源、主机、项目/任务名或别名",
                    text: Binding(
                        get: { model.searchText },
                        set: { model.setSearchText($0) }
                    )
                )
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($searchFocused)
                    .accessibilityLabel("搜索任务")
                    .accessibilityHint("只搜索已授权项目/任务名、安全别名、来源、主机和状态，不搜索正文")
                if !model.searchText.isEmpty {
                    Button {
                        model.setSearchText("")
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.subtleFill)
            )
            .overlay(
                Group {
                    if searchFocused {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(palette.accent, lineWidth: 2)
                    } else {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(palette.specularBorderGradient, lineWidth: palette.borderWidth)
                    }
                }
            )
            .frame(maxWidth: .infinity)

            Menu {
                Button("全部来源") {
                    model.setSourceFilter(nil)
                }
                Divider()
                ForEach(AgentMonitorSource.allCases) { source in
                    Button {
                        model.setSourceFilter(source)
                    } label: {
                        if model.sourceFilter == source {
                            Label(source.displayName, systemImage: "checkmark")
                        } else {
                            Text(source.displayName)
                        }
                    }
                }
            } label: {
                Label(
                    model.sourceFilter?.displayName ?? "全部来源",
                    systemImage: "line.3.horizontal.decrease.circle"
                )
                .font(.system(size: 11.5))
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .agentLiquidGlassCapsule(
                    palette: palette,
                    interactive: true,
                    tint: model.sourceFilter != nil ? palette.accent.opacity(0.20) : nil,
                    fallbackFill: palette.cardFill,
                    fallbackBorder: palette.border
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("按来源筛选")
            .accessibilityValue(Text(model.sourceFilter?.displayName ?? "全部来源"))

            Button {
                model.toggleUnreadOnly()
            } label: {
                Label(
                    "仅未读",
                    systemImage: model.unreadOnly ? "checkmark.circle.fill" : "circle"
                )
                .font(.system(size: 11.5))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .agentLiquidGlassCapsule(
                    palette: palette,
                    interactive: true,
                    tint: model.unreadOnly ? palette.accent.opacity(0.24) : nil,
                    fallbackFill: model.unreadOnly ? palette.selectedFill : palette.cardFill,
                    fallbackBorder: model.unreadOnly ? palette.accent : palette.border
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("仅显示未读任务")
            .accessibilityValue(Text(model.unreadOnly ? "已开启" : "已关闭"))
            .accessibilityAddTraits(model.unreadOnly ? .isSelected : [])
        }
    }
}

struct AgentMonitorGroupTabs: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    private var hasFilters: Bool {
        !model.searchText.isEmpty || model.sourceFilter != nil || model.unreadOnly
    }

    var body: some View {
        AgentMonitorGlassControlGroup(
            spacing: 6,
            reduceTransparency: palette.reduceTransparency
        ) {
            HStack(spacing: 6) {
                ForEach(AgentMonitorTaskGroup.allCases) { group in
                    AgentMonitorGroupTabButton(
                        group: group,
                        count: model.count(for: group),
                        isSelected: model.selectedGroup == group,
                        palette: palette
                    ) {
                        withOptionalMotion(reduceMotion) {
                            model.selectGroup(group)
                        }
                    }
                }
                Spacer(minLength: 0)
                if hasFilters {
                    Button("清除筛选") {
                        model.clearTaskFilters()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                    .accessibilityLabel("清除任务筛选")
                }
            }
        }
    }
}

struct AgentMonitorGroupTabButton: View {
    let group: AgentMonitorTaskGroup
    let count: Int
    let isSelected: Bool
    let palette: AgentMonitorSurfacePalette
    let action: () -> Void

    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    @Environment(\.agentMonitorShowsKeyboardFocus) private var showsKeyboardFocus

    private var showsFocusRing: Bool {
        showsKeyboardFocus && isFocused
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: group.symbolName)
                    .font(.system(size: 10, weight: .semibold))
                    .accessibilityHidden(true)
                Text(group.displayName)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                Text("\(count)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(palette.subtleFill))
            }
            .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.85))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .agentLiquidGlassCapsule(
                palette: palette,
                interactive: true,
                tint: isSelected ? palette.accent.opacity(0.24) : nil,
                fallbackFill: isSelected
                    ? palette.selectedFill
                    : (isHovered ? palette.subtleFill : palette.cardFill),
                fallbackBorder: showsFocusRing
                    ? palette.accent
                    : (isSelected ? palette.accent.opacity(0.85) : palette.border)
            )
            .overlay(
                Group {
                    if showsFocusRing {
                        Capsule()
                            .stroke(
                                palette.accent,
                                lineWidth: palette.increaseContrast ? 3 : 2
                            )
                    }
                }
            )
        }
        .buttonStyle(.plain)
        .focusable()
        .focused($isFocused)
        .onHover { isHovered = $0 }
        .accessibilityLabel(Text("\(group.displayName)，\(count) 项"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct AgentMonitorTaskListView: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    private var tasks: [AgentMonitorTask] {
        model.visibleTasks(for: model.selectedGroup)
    }

    private var hasFilters: Bool {
        !model.searchText.isEmpty || model.sourceFilter != nil || model.unreadOnly
    }

    private var hostReady: Bool {
        guard let status = model.hostRuntimeObservation?.status else {
            return false
        }
        return status.connected
            && status.logicalOpen
            && status.authorized
            && status.grantState == "active"
    }

    private var observerReady: Bool {
        guard let status = model.observerRuntimeObservation?.status else {
            return false
        }
        return status.connected
            && status.logicalOpen
            && status.authorized
            && status.grantState == "active"
    }

    private var emptyMessage: String {
        AgentMonitorProjectionCopy.taskEmptyStateMessage(
            AgentMonitorProjectionCopy.TaskEmptyStateContext(
                hasFilters: hasFilters,
                hasRuntimeObservation: model.hostRuntimeObservation != nil
                    || model.observerRuntimeObservation != nil,
                hostReady: hostReady,
                observerReady: observerReady,
                hasProjectionStream: !model.snapshot.streamID.isEmpty,
                hasTasks: !model.snapshot.tasks.isEmpty
            )
        )
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                if tasks.isEmpty {
                    AgentMonitorEmptyStateView(
                        icon: hasFilters ? "line.3.horizontal.decrease.circle" : "tray",
                        title: hasFilters ? "没有符合条件的任务" : "此分组暂无任务",
                        message: emptyMessage,
                        palette: palette
                    )
                } else {
                    ForEach(tasks) { task in
                        AgentMonitorTaskRow(
                            model: model,
                            task: task,
                            palette: palette,
                            reduceMotion: reduceMotion
                        )
                    }
                }
            }
            .padding(.vertical, 2)
            .padding(.trailing, 4)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

struct AgentMonitorTaskRow: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let task: AgentMonitorTask
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    @Environment(\.agentMonitorShowsKeyboardFocus) private var showsKeyboardFocus

    private var showsFocusRing: Bool {
        showsKeyboardFocus && isFocused
    }

    private var isSelected: Bool {
        model.selectedTaskID == task.id
    }

    private var reviewNeeded: Bool {
        task.needsReview(at: model.referenceTime)
    }

    private var accessibilityText: String {
        var parts: [String] = [
            task.title,
            task.source.displayName,
            model.displayHostName(forHostAlias: task.hostAlias),
            task.phase.displayName,
            AgentMonitorRelativeTime.string(from: task.updatedAt, to: model.referenceTime),
        ]
        for highlight in model.highlights(for: task) {
            parts.append("\(highlight.displayName)亮点")
        }
        if model.isTaskUnread(task.id) {
            parts.append("未读")
        }
        if model.isTaskMuted(task.id) {
            parts.append("已静音")
        }
        if reviewNeeded {
            parts.append("需要复查")
        }
        if task.resolution != .active {
            parts.append(task.resolution.displayName)
        }
        return parts.joined(separator: "，")
    }

    var body: some View {
        Button {
            withOptionalMotion(reduceMotion) {
                model.selectTask(task.id)
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                let runningApp = model.runningApp(for: task.source, preferredHostKey: task.hostAlias)
                HStack(spacing: 6) {
                    AgentMonitorSourceIconView(
                        source: task.source,
                        iconPNGBase64: runningApp?.iconPNGBase64,
                        bundleID: runningApp?.bundleID,
                        size: 15,
                        fallbackFontSize: 11,
                        accentColor: palette.accent
                    )
                    Text(task.source.displayName)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("· \(task.confidence.displayName)")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    ForEach(
                        model.highlights(for: task),
                        id: \.rawValue
                    ) { highlight in
                        Circle()
                            .fill(
                                agentHighlightColor(
                                    highlight,
                                    palette: palette
                                )
                            )
                            .frame(width: 7, height: 7)
                            .overlay(
                                Circle()
                                    .stroke(
                                        Color.black.opacity(0.18),
                                        lineWidth: 0.5
                                    )
                            )
                            .accessibilityHidden(true)
                    }
                    if model.isTaskUnread(task.id) {
                        Circle()
                            .fill(palette.accent)
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                    }
                    if model.isTaskMuted(task.id) {
                        Image(systemName: "speaker.slash.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }

                Text(task.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 5) {
                    AgentMonitorStatusChip(
                        text: task.phase.displayName,
                        color: agentPhaseColor(task.phase, palette: palette),
                        palette: palette
                    )
                    if reviewNeeded {
                        AgentMonitorStatusChip(
                            text: "需复查",
                            color: palette.statusAttention,
                            palette: palette
                        )
                    }
                    if task.resolution != .active {
                        AgentMonitorStatusChip(
                            text: task.resolution.displayName,
                            color: palette.statusNeutral,
                            palette: palette
                        )
                    }
                }

                HStack(spacing: 4) {
                    Text(model.displayHostName(forHostAlias: task.hostAlias))
                        .lineLimit(1)
                    Text("·")
                    Text(AgentMonitorRelativeTime.string(from: task.updatedAt, to: model.referenceTime))
                        .lineLimit(1)
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        isSelected
                            ? palette.selectedFill
                            : (isHovered ? palette.subtleFill : palette.cardFill)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(
                        showsFocusRing
                            ? palette.accent
                            : (isSelected ? palette.accent.opacity(0.8) : palette.border),
                        lineWidth: showsFocusRing
                            ? (palette.increaseContrast ? 3 : 2)
                            : (isSelected ? 1.5 : palette.borderWidth)
                    )
            )
        }
        .buttonStyle(.plain)
        .focusable()
        .focused($isFocused)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityText))
        .accessibilityValue(Text(task.confidence.displayName))
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(Text("按下可查看项目/任务名、阶段、轮次与时间线"))
        .help("查看任务安全别名、阶段、轮次与时间线")
    }
}

struct AgentMonitorTaskDetailView: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette

    var body: some View {
        Group {
            if let task = model.selectedTask {
                AgentMonitorTaskDetailContent(
                    model: model,
                    task: task,
                    palette: palette
                )
            } else {
                AgentMonitorEmptyStateView(
                    icon: "rectangle.text.magnifyingglass",
                    title: "未选择任务",
                    message: "从左侧列表选择一个任务，查看来源、主机、轮次与时间线；这里不会显示提示词、回复、命令或路径。",
                    palette: palette
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(palette.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(palette.border, lineWidth: palette.borderWidth)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct AgentMonitorTaskDetailContent: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let task: AgentMonitorTask
    let palette: AgentMonitorSurfacePalette

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var sourceHealth: AgentMonitorSourceHealth {
        model.sourceHealth(for: task.source)
    }

    private var supportedActions: [AgentMonitorTaskLocalAction] {
        model.supportedLocalActions(for: task)
    }

    private func actionTitle(_ action: AgentMonitorTaskLocalAction) -> String {
        switch action {
        case .muteTask:
            return model.isTaskMuted(task.id) ? "取消静音" : "静音此任务"
        case .markRead:
            return "标为已读"
        }
    }

    private func actionSymbol(_ action: AgentMonitorTaskLocalAction) -> String {
        switch action {
        case .muteTask:
            return model.isTaskMuted(task.id) ? "speaker.wave.2" : "speaker.slash"
        case .markRead:
            return "envelope.open"
        }
    }

    var body: some View {
        let taskApprovals = model.approvalItems(for: task)
        let waitingDetail = model.cleanedWaitingDetailSummary(task.coverage)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if !taskApprovals.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(taskApprovals) { item in
                            AgentMonitorApprovalRequestCard(
                                model: model,
                                item: item,
                                palette: palette
                            )
                        }
                    }
                } else if task.resolution == .active
                    && (task.phase == .waitingApproval || task.phase == .waitingInput) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: task.phase == .waitingApproval ? "hand.raised.fill" : "questionmark.bubble.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.statusAttention)
                            Text(task.phase == .waitingApproval ? "待审批提示（只读提醒）" : "待回复提示（只读提醒）")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 4)
                            if let host = model.controlledHostSummaries.first(where: { $0.hostKey == task.hostAlias }),
                               let agent = host.agents.first(where: { $0.source == task.source }),
                               model.runningApp(hostKey: host.hostKey, source: task.source) != nil {
                                AgentMonitorCompactActionButton(
                                    title: "打开此应用",
                                    systemImage: "arrow.up.forward.app",
                                    palette: palette,
                                    accessibilityLabel: "打开此应用：\(agent.displayName)",
                                    help: "前往 \(host.displayName) 的 \(agent.displayName) 查看并处理"
                                ) {
                                    _ = model.openRemoteApp(for: agent, host: host)
                                }
                            }
                        }
                        Text(waitingDetail ?? "无法获取待审批内容，请前往查看。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("仅做状态提醒与内容摘要展示，不拦截或修改工具运行；请前往对应应用确认。")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(palette.statusAttention.opacity(0.12))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(palette.statusAttention.opacity(0.4), lineWidth: 1.1)
                    )
                }

                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(task.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 5) {
                                AgentMonitorStatusChip(
                                    text: task.phase.displayName,
                                    color: agentPhaseColor(task.phase, palette: palette),
                                    palette: palette
                                )
                                if task.needsReview(at: model.referenceTime) {
                                    AgentMonitorStatusChip(
                                        text: "需要复查",
                                        color: palette.statusAttention,
                                        palette: palette
                                    )
                                }
                                if task.resolution != .active {
                                    AgentMonitorStatusChip(
                                        text: task.resolution.displayName,
                                        color: palette.statusNeutral,
                                        palette: palette
                                    )
                                }
                            }
                        }
                        Spacer(minLength: 4)
                        Text(task.confidence.displayName)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    if task.resolution != .active {
                        Text("该任务已\(task.resolution.displayName)，仅保留只读状态，不提供操作。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }

                let linkedNotes = model.notes(forTask: task)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(supportedActions, id: \.rawValue) { action in
                            Button {
                                withOptionalMotion(reduceMotion) {
                                    _ = model.performLocalAction(action, taskID: task.id)
                                }
                            } label: {
                                Label(actionTitle(action), systemImage: actionSymbol(action))
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel(Text(actionTitle(action)))
                        }
                        Button {
                            let hostDeviceID = model.controlledHostSummaries
                                .first(where: { $0.hostKey == task.hostAlias })?.hostDeviceID
                            withOptionalMotion(reduceMotion) {
                                model.openNoteComposer(
                                    scope: .session,
                                    hostKey: task.hostAlias,
                                    hostDeviceID: hostDeviceID,
                                    hostDisplayName: model.displayHostName(forHostAlias: task.hostAlias),
                                    source: task.source,
                                    projectName: task.displayProjectName,
                                    sessionName: task.displayTaskName,
                                    taskID: task.id
                                )
                            }
                        } label: {
                            Label(
                                linkedNotes.isEmpty ? "记事本" : "记事本 (\(linkedNotes.count))",
                                systemImage: "note.text.badge.plus"
                            )
                            .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("针对该会话创建记事本并同步至被控端")
                        Spacer(minLength: 0)
                    }
                    Text(
                        taskApprovals.isEmpty
                            ? "只读监控：仅支持本地静音/已读；无正文与路径数据。"
                            : "当前会话有待处理审批请求，请在顶部按请求提供的选项操作。"
                    )
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()
                    .overlay(palette.border)

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), alignment: .topLeading),
                        GridItem(.flexible(), alignment: .topLeading),
                    ],
                    alignment: .leading,
                    spacing: 8
                ) {
                    AgentMonitorMetadataItem(label: "来源", value: task.source.displayName)
                    AgentMonitorMetadataItem(
                        label: "主机",
                        value: model.displayHostName(forHostAlias: task.hostAlias)
                    )
                    AgentMonitorMetadataItem(label: "项目", value: task.displayProjectName)
                    AgentMonitorMetadataItem(label: "任务", value: task.displayTaskName)
                    AgentMonitorMetadataItem(label: "会话安全别名", value: task.sessionAlias)
                    AgentMonitorMetadataItem(
                        label: "等待/中断分类",
                        value: task.waitReason?.displayName ?? "—"
                    )
                    AgentMonitorMetadataItem(
                        label: "可信度 / 覆盖",
                        value: "\(task.confidence.displayName) · \(task.coverage)"
                    )
                    AgentMonitorMetadataItem(
                        label: "最近观测",
                        value: AgentMonitorRelativeTime.string(from: task.observedAt, to: model.referenceTime)
                    )
                    AgentMonitorMetadataItem(
                        label: "最后进展",
                        value: AgentMonitorRelativeTime.string(from: task.lastProgressAt, to: model.referenceTime)
                    )
                    AgentMonitorMetadataItem(
                        label: "授权修订",
                        value: "r\(task.authorizationRevision)"
                    )
                    AgentMonitorMetadataItem(
                        label: "任务引用",
                        value: task.id
                    )
                }

                VStack(alignment: .leading, spacing: 6) {
                    AgentMonitorDetailSectionHeader(
                        title: "来源健康",
                        count: nil,
                        palette: palette
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        let runningApp = model.runningApp(for: task.source, preferredHostKey: task.hostAlias)
                        HStack(spacing: 6) {
                            AgentMonitorSourceIconView(
                                source: task.source,
                                iconPNGBase64: runningApp?.iconPNGBase64,
                                bundleID: runningApp?.bundleID,
                                size: 16,
                                fallbackFontSize: 11,
                                accentColor: palette.accent
                            )
                            Text(task.source.displayName)
                                .font(.system(size: 11.5, weight: .semibold))
                            Spacer(minLength: 4)
                            AgentMonitorStatusChip(
                                text: sourceHealth.status.displayName,
                                color: agentSourceStatusColor(sourceHealth.status, palette: palette),
                                palette: palette
                            )
                        }
                        Text(sourceHealth.coverage)
                            .font(.system(size: 11))
                            .foregroundStyle(.primary)
                        Text("\(sourceHealth.confidence.displayName) · 报告于 \(AgentMonitorRelativeTime.string(from: sourceHealth.observedAt, to: model.referenceTime))")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        if task.needsReview(at: model.referenceTime) {
                            Text("超过 20 分钟无明确进展，仅标注“需要复查”，不会擅自判定失败或完成。")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(9)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(palette.subtleFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(palette.border, lineWidth: palette.borderWidth)
                    )
                }

                let sessionTurns = model.sessionTurns(for: task)
                let reportedTurnTotal = max(sessionTurns.count, sessionTurns.map(\.number).max() ?? 0)
                VStack(alignment: .leading, spacing: 7) {
                    AgentMonitorDetailSectionHeader(
                        title: "轮次",
                        count: reportedTurnTotal,
                        palette: palette
                    )
                    if sessionTurns.isEmpty {
                        Text("来源未报告轮次；保持未知，不推断内容。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(sessionTurns.reversed()) { turn in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text("第 \(turn.number) 轮")
                                        .font(.system(size: 11.5, weight: .semibold))
                                    AgentMonitorStatusChip(
                                        text: turn.phase.displayName,
                                        color: agentPhaseColor(turn.phase, palette: palette),
                                        palette: palette
                                    )
                                    Spacer(minLength: 4)
                                    Text("\(AgentMonitorRelativeTime.string(from: turn.startedAt, to: model.referenceTime)) · \(AgentMonitorRelativeTime.durationString(turn.duration(at: model.referenceTime)))")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                HStack(spacing: 6) {
                                    Text("等待分类：\(turn.waitReason?.displayName ?? "无")")
                                    Text("·")
                                    Text("可信度：\(turn.confidence.displayName)")
                                }
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(palette.subtleFill.opacity(0.7))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(palette.border, lineWidth: palette.borderWidth)
                            )
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel(Text("第 \(turn.number) 轮，\(turn.phase.displayName)，等待分类\(turn.waitReason?.displayName ?? "无")，可信度\(turn.confidence.displayName)"))
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 7) {
                    AgentMonitorDetailSectionHeader(
                        title: "时间线",
                        count: task.timeline.count,
                        palette: palette
                    )
                    if task.timeline.isEmpty {
                        Text("暂无来源报告的状态变化。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(task.timeline.sorted { $0.timestamp > $1.timestamp }) { event in
                            HStack(alignment: .top, spacing: 8) {
                                Circle()
                                    .fill(agentPhaseColor(event.phase ?? .unknown, palette: palette))
                                    .frame(width: 6, height: 6)
                                    .padding(.top, 4)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(event.title)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(.primary)
                                    Text("\(AgentMonitorRelativeTime.string(from: event.timestamp, to: model.referenceTime)) · \(event.timestamp.formatted(date: .omitted, time: .shortened)) · \(event.confidence.displayName)")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel(Text("\(event.title)，\(AgentMonitorRelativeTime.string(from: event.timestamp, to: model.referenceTime))，\(event.confidence.displayName)"))
                        }
                    }
                }
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
