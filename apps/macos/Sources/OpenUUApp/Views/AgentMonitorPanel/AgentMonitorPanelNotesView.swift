import AppKit
import SwiftUI

// MARK: - Notes Section (Project & Session Scoped Ideas, Synced to Controlled Host)

struct AgentMonitorNotesSection: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("搜索记事本标题、内容、项目或会话", text: $model.noteSearchText)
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
                        .stroke(palette.border, lineWidth: palette.borderWidth)
                )

                Button {
                    withOptionalMotion(reduceMotion) {
                        model.openNoteComposer(scope: .project)
                    }
                } label: {
                    Label("新建记事本", systemImage: "square.and.pencil")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 14)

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
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isSelected ? palette.accent.opacity(0.18) : palette.subtleFill)
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .stroke(
                                        isSelected ? palette.accent : palette.border,
                                        lineWidth: palette.borderWidth
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 4)

                Picker("范围", selection: $model.noteScopeFilter) {
                    Text("全部范围").tag(AgentMonitorNoteScope?.none)
                    ForEach(AgentMonitorNoteScope.allCases) { scope in
                        Text(scope.displayName).tag(AgentMonitorNoteScope?.some(scope))
                    }
                }
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(width: 96)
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
                    }

                    let items = model.filteredNotes
                    if items.isEmpty && model.noteDraft == nil {
                        AgentMonitorEmptyStateView(
                            icon: "note.text",
                            title: model.notes.isEmpty ? "暂无记事本" : "没有符合条件的记事本",
                            message: model.notes.isEmpty
                                ? "可针对任意项目或会话创建记事本记录想法；确定保存后会自动同步到被控端，支持一键复制与标记已完成。"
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

    @State private var scope: AgentMonitorNoteScope
    @State private var hostKey: String
    @State private var hostDeviceID: String?
    @State private var hostDisplayName: String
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
        _scope = State(initialValue: initialDraft.scope)
        _hostKey = State(initialValue: initialDraft.hostKey)
        _hostDeviceID = State(initialValue: initialDraft.hostDeviceID)
        _hostDisplayName = State(initialValue: initialDraft.hostDisplayName)
        _source = State(initialValue: initialDraft.source)
        _projectName = State(initialValue: initialDraft.projectName)
        _sessionName = State(initialValue: initialDraft.sessionName)
        _taskID = State(initialValue: initialDraft.taskID)
        _title = State(initialValue: initialDraft.title)
        _content = State(initialValue: initialDraft.content)
    }

    private var availableProjects: [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for task in model.snapshot.tasks {
            let name = task.displayProjectName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, seen.insert(name).inserted {
                result.append(name)
            }
        }
        return result
    }

    private var availableSessions: [AgentMonitorTask] {
        var seen: Set<String> = []
        var result: [AgentMonitorTask] = []
        for task in model.snapshot.tasks {
            let key = "\(task.displayProjectName)|\(task.displayTaskName)"
            if seen.insert(key).inserted {
                result.append(task)
            }
        }
        return result
    }

    private var canSave: Bool {
        !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
                Picker("记事本范围", selection: $scope) {
                    ForEach(AgentMonitorNoteScope.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 128)
            }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("关联项目")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        TextField("输入或选择项目名", text: $projectName)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5))
                        if !availableProjects.isEmpty {
                            Menu {
                                ForEach(availableProjects, id: \.self) { proj in
                                    Button(proj) {
                                        projectName = proj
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

                if scope == .session {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("关联会话")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            TextField("输入或选择会话名", text: $sessionName)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5))
                            if !availableSessions.isEmpty {
                                Menu {
                                    ForEach(availableSessions) { task in
                                        Button("\(task.displayProjectName) · \(task.displayTaskName)") {
                                            projectName = task.displayProjectName
                                            sessionName = task.displayTaskName
                                            taskID = task.id
                                            source = task.source
                                            hostKey = task.hostAlias
                                            hostDisplayName = model.displayHostName(forHostAlias: task.hostAlias)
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
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!canSave)

                Spacer(minLength: 4)

                Button("取消") {
                    withOptionalMotion(reduceMotion) {
                        model.cancelNoteComposer()
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    withOptionalMotion(reduceMotion) {
                        _ = model.saveNote(
                            editingNoteID: initialDraft.editingNoteID,
                            scope: scope,
                            hostKey: hostKey,
                            hostDeviceID: hostDeviceID,
                            hostDisplayName: hostDisplayName,
                            source: source,
                            projectName: projectName,
                            sessionName: scope == .session ? sessionName : nil,
                            taskID: scope == .session ? taskID : nil,
                            title: title,
                            content: content
                        )
                    }
                } label: {
                    Label("确定保存并同步", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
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

    private func buildCopyText() -> String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let c = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return c }
        if c.isEmpty { return t }
        return "\(t)\n\n\(c)"
    }
}

private struct AgentMonitorNoteCard: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let note: AgentMonitorNote
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    @State private var justCopied = false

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
                        Label(note.scope.displayName, systemImage: note.scope.symbolName)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(palette.accent)
                        Text("·")
                            .foregroundStyle(.secondary)
                        Text(note.targetDisplayLabel)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if !note.hostDisplayName.isEmpty {
                            Text("· \(note.hostDisplayName)")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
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
                    AgentMonitorStatusChip(
                        text: note.syncedToHostAt != nil ? "已同步被控端" : "待同步",
                        color: note.syncedToHostAt != nil ? palette.statusInfo : palette.statusAttention,
                        palette: palette
                    )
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
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(note.copyableText, forType: .string)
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
                .buttonStyle(.bordered)
                .controlSize(.small)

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
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    withOptionalMotion(reduceMotion) {
                        model.openNoteComposer(scope: note.scope, editing: note)
                    }
                } label: {
                    Label("编辑", systemImage: "pencil")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .buttonStyle(.bordered)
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
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(
                    note.isCompleted ? palette.statusSuccess.opacity(0.35) : palette.border,
                    lineWidth: palette.borderWidth
                )
        )
    }
}
