import AppKit
import SwiftUI

// MARK: - Notes Section (Optional Coding Agent / Project / Session Ideas, Host-Synced)

struct AgentMonitorNotesSection: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    private var availableFilterSources: [AgentMonitorSource] {
        var seen: Set<AgentMonitorSource> = []
        var ordered: [AgentMonitorSource] = []
        for note in model.notes {
            if let source = note.source, seen.insert(source).inserted {
                ordered.append(source)
            }
        }
        for source in AgentMonitorSource.allCases where seen.insert(source).inserted {
            ordered.append(source)
        }
        return ordered
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("搜索记事本标题、内容、Agent、项目或会话", text: $model.noteSearchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                    if !model.noteSearchText.isEmpty {
                        Button {
                            model.noteSearchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.subtleFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.specularBorderGradient, lineWidth: palette.borderWidth)
                )

                Button {
                    withOptionalMotion(reduceMotion) {
                        model.openNoteComposer()
                    }
                } label: {
                    Label("新建记事本", systemImage: "square.and.pencil")
                        .font(.system(size: 11, weight: .semibold))
                }
                .agentLiquidGlassButtonStyle(prominent: true, palette: palette)
                .controlSize(.small)
            }
            .padding(.horizontal, 14)

            HStack(spacing: 6) {
                AgentMonitorGlassControlGroup(
                    spacing: 6,
                    reduceTransparency: palette.reduceTransparency
                ) {
                    HStack(spacing: 6) {
                        ForEach(AgentMonitorNoteFilter.allCases) { filter in
                            let isSelected = model.noteFilter == filter
                            Button {
                                withOptionalMotion(reduceMotion) {
                                    model.noteFilter = filter
                                }
                            } label: {
                                Text(filterLabel(filter))
                                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                    .monospacedDigit()
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .agentLiquidGlassCapsule(
                                        palette: palette,
                                        interactive: true,
                                        tint: isSelected ? palette.accent.opacity(0.24) : nil,
                                        fallbackFill: isSelected ? palette.accent.opacity(0.18) : palette.subtleFill,
                                        fallbackBorder: isSelected ? palette.accent : palette.border
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Spacer(minLength: 4)

                Picker("Agent", selection: $model.noteSourceFilter) {
                    Text("全部 Agent").tag(AgentMonitorSource?.none)
                    ForEach(availableFilterSources) { source in
                        Text(source.displayName).tag(AgentMonitorSource?.some(source))
                    }
                }
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(width: 112)

                Picker("范围", selection: $model.noteScopeFilter) {
                    Text("全部范围").tag(AgentMonitorNoteScope?.none)
                    ForEach(AgentMonitorNoteScope.allCases) { scope in
                        Text(scope.displayName).tag(AgentMonitorNoteScope?.some(scope))
                    }
                }
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(width: 88)
            }
            .padding(.horizontal, 14)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    if let draft = model.noteDraft {
                        AgentMonitorNoteComposerCard(
                            model: model,
                            initialDraft: draft,
                            palette: palette,
                            reduceMotion: reduceMotion
                        )
                        .id(draftIdentity(draft))
                    }

                    let items = model.filteredNotes
                    if items.isEmpty && model.noteDraft == nil {
                        AgentMonitorEmptyStateView(
                            icon: "note.text",
                            title: model.notes.isEmpty ? "暂无记事本" : "没有符合条件的记事本",
                            message: model.notes.isEmpty
                                ? "可自由创建记事本，选择同步至指定被控端，并按需关联 Coding Agent、项目或会话（也可全部不关联）；支持一键复制正文与标记已完成。"
                                : "调整筛选条件或清空搜索后再试。",
                            palette: palette
                        )
                    } else {
                        ForEach(items) { note in
                            AgentMonitorNoteCard(
                                model: model,
                                note: note,
                                palette: palette,
                                reduceMotion: reduceMotion
                            )
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
        }
        .padding(.top, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func draftIdentity(_ draft: AgentMonitorNoteDraft) -> String {
        [
            draft.editingNoteID ?? "new",
            draft.hostKey,
            draft.hostDeviceID ?? "",
            draft.source?.rawValue ?? "",
            draft.projectName,
            draft.sessionName,
            draft.taskID ?? "",
        ].joined(separator: "|")
    }

    private func filterLabel(_ filter: AgentMonitorNoteFilter) -> String {
        switch filter {
        case .all:
            return "全部 \(model.notes.count)"
        case .active:
            return "进行中 \(model.activeNoteCount)"
        case .completed:
            return "已完成 \(model.notes.count - model.activeNoteCount)"
        }
    }
}

private struct AgentMonitorNoteComposerCard: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let initialDraft: AgentMonitorNoteDraft
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    @State private var hostKey: String
    @State private var hostDeviceID: String?
    @State private var hostDisplayName: String
    @State private var hasConfirmedHostSelection: Bool
    @State private var source: AgentMonitorSource?
    @State private var projectName: String
    @State private var sessionName: String
    @State private var taskID: String?
    @State private var title: String
    @State private var content: String
    @State private var justCopied = false

    init(
        model: AgentMonitorPanelModel,
        initialDraft: AgentMonitorNoteDraft,
        palette: AgentMonitorSurfacePalette,
        reduceMotion: Bool
    ) {
        self.model = model
        self.initialDraft = initialDraft
        self.palette = palette
        self.reduceMotion = reduceMotion
        _hostKey = State(initialValue: initialDraft.hostKey)
        _hostDeviceID = State(initialValue: initialDraft.hostDeviceID)
        _hostDisplayName = State(initialValue: initialDraft.hostDisplayName)
        _hasConfirmedHostSelection = State(initialValue: !initialDraft.requiresHostSelection)
        _source = State(initialValue: initialDraft.source)
        _projectName = State(initialValue: initialDraft.projectName)
        _sessionName = State(initialValue: initialDraft.sessionName)
        _taskID = State(initialValue: initialDraft.taskID)
        _title = State(initialValue: initialDraft.title)
        _content = State(initialValue: initialDraft.content)
    }

    private var availableHosts: [AgentMonitorNoteSyncTargetHost] {
        model.availableNoteSyncTargetHosts
    }

    private var hasSelectedTargetHost: Bool {
        !hostKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !(hostDeviceID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    private var needsHostSelection: Bool {
        initialDraft.requiresHostSelection && !hasConfirmedHostSelection
    }

    private var selectedTargetHostIsConnected: Bool? {
        guard hasSelectedTargetHost else { return nil }
        return availableHosts.first(where: { matchesHost($0) })?.isConnected
    }

    private func matchesHost(_ host: AgentMonitorNoteSyncTargetHost) -> Bool {
        if let devID = hostDeviceID, !devID.isEmpty, host.hostDeviceID == devID {
            return true
        }
        return !hostKey.isEmpty && host.hostKey == hostKey
    }

    private var scopedTasksForHost: [AgentMonitorTask] {
        let tasks = model.snapshot.tasks
        guard hasSelectedTargetHost else {
            return tasks
        }
        let hostFiltered = tasks.filter { $0.hostAlias == hostKey }
        return hostFiltered.isEmpty ? tasks : hostFiltered
    }

    private var activeAgentsForSelectedHost: [AgentMonitorSource] {
        var seen: Set<AgentMonitorSource> = []
        var result: [AgentMonitorSource] = []

        if hasSelectedTargetHost,
           let hostSummary = model.controlledHostSummaries.first(where: {
               (hostDeviceID != nil && $0.hostDeviceID == hostDeviceID) || $0.hostKey == hostKey
           }) {
            for agent in hostSummary.agents where seen.insert(agent.source).inserted {
                result.append(agent.source)
            }
        } else {
            for host in model.controlledHostSummaries {
                for agent in host.agents where seen.insert(agent.source).inserted {
                    result.append(agent.source)
                }
            }
        }

        for task in scopedTasksForHost where seen.insert(task.source).inserted {
            result.append(task.source)
        }
        return result
    }

    private var otherAgents: [AgentMonitorSource] {
        let activeSet = Set(activeAgentsForSelectedHost)
        return AgentMonitorSource.allCases.filter { !activeSet.contains($0) }
    }

    private var tasksForSelectedAgent: [AgentMonitorTask] {
        let base = scopedTasksForHost
        guard let source else {
            return base
        }
        return base.filter { $0.source == source }
    }

    private var availableProjects: [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for task in tasksForSelectedAgent {
            let name = task.displayProjectName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, seen.insert(name.lowercased()).inserted {
                result.append(name)
            }
        }
        return result
    }

    private var availableSessions: [AgentMonitorTask] {
        let cleanProject = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates: [AgentMonitorTask]
        if cleanProject.isEmpty {
            candidates = tasksForSelectedAgent
        } else {
            candidates = tasksForSelectedAgent.filter {
                $0.displayProjectName.caseInsensitiveCompare(cleanProject) == .orderedSame
            }
        }

        var seen: Set<String> = []
        var result: [AgentMonitorTask] = []
        for task in candidates {
            let key = "\(task.source.rawValue)|\(task.displayProjectName.lowercased())|\(task.displayTaskName.lowercased())"
            if seen.insert(key).inserted {
                result.append(task)
            }
        }
        return result
    }

    private var canSave: Bool {
        let hasText = !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasText && !needsHostSelection
    }

    private var canCopyContent: Bool {
        !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var syncTargetMenuTitle: String {
        if needsHostSelection {
            return "请选择同步被控端"
        }
        if hasSelectedTargetHost {
            return hostDisplayName.isEmpty
                ? model.displayHostName(forHostAlias: hostKey)
                : hostDisplayName
        }
        return "仅本机（不同步）"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.accent)
                Text(initialDraft.editingNoteID == nil ? "新建记事本" : "编辑记事本")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    Text("同步至")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    Menu {
                        if !availableHosts.isEmpty {
                            ForEach(availableHosts) { target in
                                Button {
                                    selectTargetHost(target)
                                } label: {
                                    let statusSuffix = target.isConnected ? "（在线）" : "（离线）"
                                    if matchesHost(target) && hasConfirmedHostSelection {
                                        Label("\(target.displayName)\(statusSuffix)", systemImage: "checkmark")
                                    } else {
                                        Text("\(target.displayName)\(statusSuffix)")
                                    }
                                }
                            }
                            Divider()
                        }
                        Button {
                            selectLocalOnlyHost()
                        } label: {
                            if !hasSelectedTargetHost && hasConfirmedHostSelection {
                                Label("仅本机（不同步）", systemImage: "checkmark")
                            } else {
                                Text("仅本机（不同步）")
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if let isConnected = selectedTargetHostIsConnected {
                                Circle()
                                    .fill(isConnected ? palette.statusSuccess : palette.statusAttention)
                                    .frame(width: 6, height: 6)
                            } else {
                                Image(systemName: needsHostSelection ? "exclamationmark.circle" : "laptopcomputer")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(needsHostSelection ? palette.statusAttention : .secondary)
                            }
                            Text(syncTargetMenuTitle)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(needsHostSelection ? palette.statusAttention : .primary)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .agentLiquidGlassCapsule(
                            palette: palette,
                            interactive: true,
                            tint: needsHostSelection ? palette.statusAttention.opacity(0.20) : nil,
                            fallbackFill: palette.subtleFill,
                            fallbackBorder: needsHostSelection ? palette.statusAttention : palette.border
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }

            if needsHostSelection {
                Text("当前已连接多台被控端，请先选择要同步的被控端，或选择「仅本机（不同步）」。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.statusAttention)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    Text("关联上下文（可选，支持全部不关联）")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    if source != nil || !projectName.isEmpty || !sessionName.isEmpty {
                        Button("清空关联") {
                            source = nil
                            projectName = ""
                            sessionName = ""
                            taskID = nil
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 10))
                    }
                }

                HStack(alignment: .top, spacing: 8) {
                    // 1. Coding Agent (Optional)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Coding Agent")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        Menu {
                            Button {
                                applySourceSelection(nil)
                            } label: {
                                if source == nil {
                                    Label("不关联", systemImage: "checkmark")
                                } else {
                                    Text("不关联")
                                }
                            }
                            if !activeAgentsForSelectedHost.isEmpty {
                                Divider()
                                ForEach(activeAgentsForSelectedHost) { item in
                                    Button {
                                        applySourceSelection(item)
                                    } label: {
                                        if source == item {
                                            Label(item.displayName, systemImage: "checkmark")
                                        } else {
                                            Text(item.displayName)
                                        }
                                    }
                                }
                            }
                            if !otherAgents.isEmpty {
                                Divider()
                                Menu("其他 Coding Agent") {
                                    ForEach(otherAgents) { item in
                                        Button {
                                            applySourceSelection(item)
                                        } label: {
                                            if source == item {
                                                Label(item.displayName, systemImage: "checkmark")
                                            } else {
                                                Text(item.displayName)
                                            }
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                if let source {
                                    let runningApp = model.runningApp(
                                        for: source,
                                        preferredHostKey: hasSelectedTargetHost ? hostKey : nil
                                    )
                                    AgentMonitorSourceIconView(
                                        source: source,
                                        iconPNGBase64: runningApp?.iconPNGBase64,
                                        bundleID: runningApp?.bundleID,
                                        size: 14,
                                        fallbackFontSize: 9,
                                        accentColor: palette.accent
                                    )
                                }
                                Text(source?.displayName ?? "不关联")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(source == nil ? .secondary : .primary)
                                    .lineLimit(1)
                                Spacer(minLength: 2)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(palette.subtleFill.opacity(0.9))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(palette.border, lineWidth: palette.borderWidth)
                            )
                        }
                        .menuStyle(.borderlessButton)
                    }
                    .frame(width: 136)

                    // 2. Project (Optional, filtered by Coding Agent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("关联项目")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            TextField("不关联（可选）", text: $projectName)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5))
                                .onChange(of: projectName) { _, newValue in
                                    if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        taskID = nil
                                    }
                                }
                            if !availableProjects.isEmpty || !projectName.isEmpty {
                                Menu {
                                    Button("不关联") {
                                        applyProjectSelection("")
                                    }
                                    if !availableProjects.isEmpty {
                                        Divider()
                                        ForEach(availableProjects, id: \.self) { proj in
                                            Button {
                                                applyProjectSelection(proj)
                                            } label: {
                                                if projectName.caseInsensitiveCompare(proj) == .orderedSame {
                                                    Label(proj, systemImage: "checkmark")
                                                } else {
                                                    Text(proj)
                                                }
                                            }
                                        }
                                    }
                                } label: {
                                    Image(systemName: "chevron.down.circle")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }
                                .menuStyle(.borderlessButton)
                                .frame(width: 18)
                            }
                        }
                    }

                    // 3. Session (Optional, filtered by Coding Agent + Project)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("关联会话")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            TextField("不关联（可选）", text: $sessionName)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5))
                                .onChange(of: sessionName) { _, newValue in
                                    if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        taskID = nil
                                    }
                                }
                            if !availableSessions.isEmpty || !sessionName.isEmpty {
                                Menu {
                                    Button("不关联") {
                                        sessionName = ""
                                        taskID = nil
                                    }
                                    if !availableSessions.isEmpty {
                                        Divider()
                                        ForEach(availableSessions) { task in
                                            Button {
                                                applySessionSelection(task)
                                            } label: {
                                                let label = sessionOptionLabel(for: task)
                                                if taskID == task.id || (
                                                    sessionName.caseInsensitiveCompare(task.displayTaskName) == .orderedSame
                                                        && projectName.caseInsensitiveCompare(task.displayProjectName) == .orderedSame
                                                ) {
                                                    Label(label, systemImage: "checkmark")
                                                } else {
                                                    Text(label)
                                                }
                                            }
                                        }
                                    }
                                } label: {
                                    Image(systemName: "chevron.down.circle")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }
                                .menuStyle(.borderlessButton)
                                .frame(width: 18)
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("标题（可选）")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("简短概括想法或待办主题", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5))
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("想法内容")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                TextEditor(text: $content)
                    .font(.system(size: 11.5))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(minHeight: 88, maxHeight: 150)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(palette.subtleFill.opacity(0.9))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(palette.border, lineWidth: palette.borderWidth)
                    )
            }

            HStack(spacing: 8) {
                Button {
                    let copyText = buildCopyText()
                    guard !copyText.isEmpty else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(copyText, forType: .string)
                    justCopied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        justCopied = false
                    }
                } label: {
                    Label(justCopied ? "已复制" : "一键复制", systemImage: justCopied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11, weight: .medium))
                }
                .agentLiquidGlassButtonStyle(prominent: false, palette: palette)
                .controlSize(.small)
                .disabled(!canCopyContent)

                Spacer(minLength: 4)

                Button("取消") {
                    withOptionalMotion(reduceMotion) {
                        model.cancelNoteComposer()
                    }
                }
                .agentLiquidGlassButtonStyle(prominent: false, palette: palette)
                .controlSize(.small)

                Button {
                    let cleanProject = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanSession = sessionName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolvedScope: AgentMonitorNoteScope = !cleanSession.isEmpty
                        ? .session
                        : (!cleanProject.isEmpty ? .project : .general)
                    withOptionalMotion(reduceMotion) {
                        _ = model.saveNote(
                            editingNoteID: initialDraft.editingNoteID,
                            scope: resolvedScope,
                            hostKey: hostKey,
                            hostDeviceID: hostDeviceID,
                            hostDisplayName: hostDisplayName,
                            source: source,
                            projectName: cleanProject,
                            sessionName: cleanSession.isEmpty ? nil : cleanSession,
                            taskID: cleanSession.isEmpty ? nil : taskID,
                            title: title,
                            content: content
                        )
                    }
                } label: {
                    Label(
                        hasSelectedTargetHost ? "确定保存并同步" : "保存至本机",
                        systemImage: "checkmark.circle.fill"
                    )
                    .font(.system(size: 11, weight: .semibold))
                }
                .agentLiquidGlassButtonStyle(prominent: true, palette: palette)
                .controlSize(.small)
                .disabled(!canSave)
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(palette.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(palette.accent.opacity(0.55), lineWidth: 1.2)
        )
    }

    private func selectTargetHost(_ target: AgentMonitorNoteSyncTargetHost) {
        hostKey = target.hostKey
        hostDeviceID = target.hostDeviceID
        hostDisplayName = target.displayName
        hasConfirmedHostSelection = true
    }

    private func selectLocalOnlyHost() {
        hostKey = ""
        hostDeviceID = nil
        hostDisplayName = ""
        hasConfirmedHostSelection = true
    }

    private func applySourceSelection(_ nextSource: AgentMonitorSource?) {
        let previousSource = source
        source = nextSource
        guard previousSource != nextSource else { return }
        taskID = nil
        guard let nextSource else { return }

        let nextTasks = scopedTasksForHost.filter { $0.source == nextSource }
        let cleanProject = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanProject.isEmpty,
           !nextTasks.contains(where: { $0.displayProjectName.caseInsensitiveCompare(cleanProject) == .orderedSame }),
           let previousSource,
           scopedTasksForHost.contains(where: {
               $0.source == previousSource
                   && $0.displayProjectName.caseInsensitiveCompare(cleanProject) == .orderedSame
           }) {
            projectName = ""
        }

        let cleanSession = sessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSession.isEmpty,
           !nextTasks.contains(where: { $0.displayTaskName.caseInsensitiveCompare(cleanSession) == .orderedSame }) {
            sessionName = ""
        }
    }

    private func applyProjectSelection(_ nextProject: String) {
        projectName = nextProject
        let cleanProject = nextProject.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSession = sessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSession.isEmpty else {
            taskID = nil
            return
        }
        if cleanProject.isEmpty {
            taskID = nil
        } else if !tasksForSelectedAgent.contains(where: {
            $0.displayProjectName.caseInsensitiveCompare(cleanProject) == .orderedSame
                && $0.displayTaskName.caseInsensitiveCompare(cleanSession) == .orderedSame
        }) {
            sessionName = ""
            taskID = nil
        }
    }

    private func applySessionSelection(_ task: AgentMonitorTask) {
        source = task.source
        projectName = task.displayProjectName
        sessionName = task.displayTaskName
        taskID = task.id
        if !hasSelectedTargetHost && !needsHostSelection,
           let matchedHost = availableHosts.first(where: { $0.hostKey == task.hostAlias }) {
            selectTargetHost(matchedHost)
        }
    }

    private func sessionOptionLabel(for task: AgentMonitorTask) -> String {
        let cleanProject = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts: [String] = []
        if source == nil {
            parts.append(task.source.displayName)
        }
        if cleanProject.isEmpty {
            parts.append(task.displayProjectName)
        }
        parts.append(task.displayTaskName)
        return parts.joined(separator: " · ")
    }

    private func buildCopyText() -> String {
        content.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct AgentMonitorNoteCard: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let note: AgentMonitorNote
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    @State private var justCopied = false

    private var cleanProjectName: String {
        note.projectName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var cleanSessionName: String {
        note.sessionName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var syncHostDisplayLabel: String {
        if !note.hostDisplayName.isEmpty {
            return note.hostDisplayName
        }
        if !note.hostKey.isEmpty {
            return model.displayHostName(forHostAlias: note.hostKey)
        }
        return ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        if let source = note.source {
                            let runningApp = model.runningApp(for: source, preferredHostKey: note.hostKey)
                            AgentMonitorSourceIconView(
                                source: source,
                                iconPNGBase64: runningApp?.iconPNGBase64,
                                bundleID: runningApp?.bundleID,
                                size: 16,
                                fallbackFontSize: 10,
                                accentColor: palette.accent
                            )
                        }
                        Text(note.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(note.isCompleted ? .secondary : .primary)
                            .strikethrough(note.isCompleted, color: .secondary)
                            .lineLimit(2)
                    }

                    HStack(spacing: 5) {
                        if note.associationSummaryParts.isEmpty {
                            Label("未关联", systemImage: "note.text")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                        } else {
                            if let source = note.source {
                                Text(source.displayName)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                                    .lineLimit(1)
                            }
                            if !cleanProjectName.isEmpty {
                                if note.source != nil {
                                    Text("·")
                                        .foregroundStyle(.secondary)
                                }
                                Label(cleanProjectName, systemImage: "folder")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            if !cleanSessionName.isEmpty {
                                if note.source != nil || !cleanProjectName.isEmpty {
                                    Text("·")
                                        .foregroundStyle(.secondary)
                                }
                                Label(cleanSessionName, systemImage: "bubble.left.and.text.bubble.right")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    if note.isCompleted {
                        AgentMonitorStatusChip(
                            text: "已完成",
                            color: palette.statusSuccess,
                            palette: palette
                        )
                    }
                    if note.hasSyncTargetHost {
                        let hostSuffix = syncHostDisplayLabel.isEmpty ? "" : " · \(syncHostDisplayLabel)"
                        AgentMonitorStatusChip(
                            text: (note.syncedToHostAt != nil ? "已同步" : "待同步") + hostSuffix,
                            color: note.syncedToHostAt != nil ? palette.statusInfo : palette.statusAttention,
                            palette: palette
                        )
                    } else {
                        AgentMonitorStatusChip(
                            text: "仅本机",
                            color: palette.statusNeutral,
                            palette: palette
                        )
                    }
                }
            }

            if !note.content.isEmpty {
                Text(note.content)
                    .font(.system(size: 11.5))
                    .foregroundStyle(note.isCompleted ? .secondary : .primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(palette.subtleFill.opacity(0.75))
                    )
            }

            HStack(spacing: 7) {
                let copyText = note.copyableText
                Button {
                    guard !copyText.isEmpty else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(copyText, forType: .string)
                    justCopied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        justCopied = false
                    }
                } label: {
                    Label(
                        justCopied ? "已复制" : "一键复制",
                        systemImage: justCopied ? "checkmark" : "doc.on.doc"
                    )
                    .font(.system(size: 10.5, weight: .medium))
                }
                .agentLiquidGlassButtonStyle(prominent: false, palette: palette)
                .controlSize(.small)
                .disabled(copyText.isEmpty)

                Button {
                    withOptionalMotion(reduceMotion) {
                        _ = model.toggleNoteCompleted(note.id)
                    }
                } label: {
                    Label(
                        note.isCompleted ? "标记未完成" : "完成",
                        systemImage: note.isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle.fill"
                    )
                    .font(.system(size: 10.5, weight: .medium))
                }
                .agentLiquidGlassButtonStyle(prominent: false, palette: palette)
                .controlSize(.small)

                Button {
                    withOptionalMotion(reduceMotion) {
                        model.openNoteComposer(scope: note.scope, editing: note)
                    }
                } label: {
                    Label("编辑", systemImage: "pencil")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .agentLiquidGlassButtonStyle(prominent: false, palette: palette)
                .controlSize(.small)

                Spacer(minLength: 4)

                Text(AgentMonitorRelativeTime.string(from: note.updatedAt, to: model.referenceTime))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)

                Button(role: .destructive) {
                    withOptionalMotion(reduceMotion) {
                        _ = model.deleteNote(note.id)
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("删除该记事本")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(palette.cardFill)
        )
        .overlay(
            Group {
                if note.isCompleted {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(
                            palette.statusSuccess.opacity(0.42),
                            lineWidth: palette.borderWidth
                        )
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            palette.specularBorderGradient,
                            lineWidth: palette.borderWidth
                        )
                }
            }
        )
    }
}
