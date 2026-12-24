import AppKit
import SwiftUI

struct AgentMonitorTasksSection: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    var body: some View {
        VStack(spacing: 9) {
            AgentMonitorTaskFilterBar(model: model, palette: palette)
            AgentMonitorGroupTabs(
                model: model,
                palette: palette,
                reduceMotion: reduceMotion
            )

            GeometryReader { proxy in
                if proxy.size.width >= 540 {
                    HStack(alignment: .top, spacing: 12) {
                        AgentMonitorTaskListView(
                            model: model,
                            palette: palette,
                            reduceMotion: reduceMotion
                        )
                        .frame(width: 228)

                        AgentMonitorTaskDetailView(
                            model: model,
                            palette: palette
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                } else {
                    VStack(spacing: 10) {
                        AgentMonitorTaskListView(
                            model: model,
                            palette: palette,
                            reduceMotion: reduceMotion
                        )
                        .frame(height: min(220, max(140, proxy.size.height * 0.38)))

                        AgentMonitorTaskDetailView(
                            model: model,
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
                    "搜索来源、主机或安全别名",
                    text: Binding(
                        get: { model.searchText },
                        set: { model.setSearchText($0) }
                    )
                )
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($searchFocused)
                    .accessibilityLabel("搜索任务")
                    .accessibilityHint("只搜索脱敏安全别名、来源、主机和状态，不搜索正文")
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
                    .fill(palette.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(
                        searchFocused ? palette.accent : palette.border,
                        lineWidth: searchFocused ? 2 : palette.borderWidth
                    )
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
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.cardFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(palette.border, lineWidth: palette.borderWidth)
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
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(model.unreadOnly ? palette.selectedFill : palette.cardFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(
                            model.unreadOnly ? palette.accent : palette.border,
                            lineWidth: palette.borderWidth
                        )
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
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isSelected
                            ? palette.selectedFill
                            : (isHovered ? palette.subtleFill : palette.cardFill)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(
                        showsFocusRing
                            ? palette.accent
                            : (isSelected ? palette.accent.opacity(0.85) : palette.border),
                        lineWidth: showsFocusRing
                            ? (palette.increaseContrast ? 3 : 2)
                            : (isSelected ? 1.4 : palette.borderWidth)
                    )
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
            task.hostAlias,
            task.phase.displayName,
            AgentMonitorRelativeTime.string(from: task.updatedAt, to: model.referenceTime),
        ]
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
                HStack(spacing: 6) {
                    Image(systemName: task.source.symbolName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.accent)
                        .accessibilityHidden(true)
                    Text(task.source.displayName)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("· \(task.confidence.displayName)")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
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
                    Text(task.hostAlias)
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
        .accessibilityHint(Text("按下可查看脱敏详情"))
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
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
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
                        Spacer(minLength: 0)
                    }
                    Text("只读监控：仅支持本地静音/已读，不提供审批、回复、命令或文件操作；无正文与路径数据。")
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
                    AgentMonitorMetadataItem(label: "主机", value: task.hostAlias)
                    AgentMonitorMetadataItem(label: "项目安全别名", value: task.projectAlias)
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
                        HStack(spacing: 6) {
                            Image(systemName: task.source.symbolName)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(palette.accent)
                                .accessibilityHidden(true)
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

                VStack(alignment: .leading, spacing: 7) {
                    AgentMonitorDetailSectionHeader(
                        title: "轮次",
                        count: task.turns.count,
                        palette: palette
                    )
                    if task.turns.isEmpty {
                        Text("来源未报告轮次；保持未知，不推断内容。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(task.turns) { turn in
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
