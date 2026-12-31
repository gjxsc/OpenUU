import AppKit
import SwiftUI

// MARK: - Sources

struct AgentMonitorSourcesSection: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    private var hosts: [AgentMonitorHostSummary] {
        model.controlledHostSummaries
    }

    private var startedAgentCount: Int {
        hosts.reduce(0) { $0 + $1.agents.count }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("被控端与已启动的 Coding Agent")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("列表为当前被控端；每台设备下方只展示已启动的 Coding Agent，未启动的不展示。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    AgentMonitorSummaryPill(
                        icon: "desktopcomputer",
                        text: "\(hosts.count) 台被控端",
                        tone: hosts.isEmpty ? .neutral : .accent,
                        palette: palette
                    )
                    AgentMonitorSummaryPill(
                        icon: "app.badge",
                        text: "\(startedAgentCount) 个已启动 Agent",
                        tone: startedAgentCount > 0 ? .success : .neutral,
                        palette: palette
                    )
                }

                if hosts.isEmpty {
                    AgentMonitorEmptyStateView(
                        icon: "desktopcomputer",
                        title: "暂无被控端",
                        message: "连接设备并开启 Coding 模式后，这里会按被控端展示当前已启动的 Coding Agent；未启动的不展示。",
                        palette: palette
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.top, 12)
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(hosts) { host in
                            AgentMonitorControlledHostCard(
                                host: host,
                                model: model,
                                palette: palette,
                                reduceMotion: reduceMotion
                            )
                        }
                    }
                }

                Text("GUI 工具按被控端 OpenUU 运行应用列表判定已启动；CLI 工具按最近 15 分钟活跃会话显示为已启动（活跃会话）。点击任一已启动的 Coding Agent 可查看来源健康与覆盖详情；缺失报告保持未知，不会推断任务完成或失败。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 14)
        }
    }
}

struct AgentMonitorControlledHostCard: View {
    let host: AgentMonitorHostSummary
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(host.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(
                        host.agents.isEmpty
                            ? "当前没有已启动的 Coding Agent"
                            : "\(host.agents.count) 个已启动的 Coding Agent"
                    )
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Spacer(minLength: 4)
                AgentMonitorHighlightDots(
                    counts: host.highlights,
                    palette: palette
                )
                Text(host.isAuthorized ? "已授权" : "任务投影来源")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            if !host.agents.isEmpty {
                VStack(spacing: 5) {
                    ForEach(host.agents) { agent in
                        AgentMonitorSourceAgentRow(
                            agent: agent,
                            model: model,
                            palette: palette,
                            reduceMotion: reduceMotion
                        )
                    }
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(palette.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(palette.border, lineWidth: palette.borderWidth)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            Text("\(host.displayName)，\(host.agents.count) 个已启动的 Coding Agent，\(host.highlights.accessibilityText)")
        )
    }
}

struct AgentMonitorSourceAgentRow: View {
    let agent: AgentMonitorAgentSummary
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    @Environment(\.agentMonitorShowsKeyboardFocus) private var showsKeyboardFocus

    private var showsFocusRing: Bool {
        showsKeyboardFocus && isFocused
    }

    private var health: AgentMonitorSourceHealth {
        model.sourceHealth(for: agent.source)
    }

    private var accessibilityText: String {
        "\(agent.displayName)，\(agent.taskCount) 个任务，来源\(health.status.displayName)，\(agent.highlights.accessibilityText)"
    }

    var body: some View {
        Button {
            withOptionalMotion(reduceMotion) {
                model.openOverlay(.sourceDetail(agent.source))
            }
        } label: {
            let runningApp = model.runningApp(for: agent.source, preferredHostKey: agent.hostKey)
            HStack(spacing: 8) {
                AgentMonitorSourceIconView(
                    source: agent.source,
                    iconPNGBase64: runningApp?.iconPNGBase64,
                    bundleID: runningApp?.bundleID,
                    size: 20,
                    fallbackFontSize: 12,
                    accentColor: palette.accent
                )
                VStack(alignment: .leading, spacing: 1) {
                    Text(agent.displayName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(agent.taskCount) 个任务 · 来源\(health.status.displayName)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                AgentMonitorHighlightDots(
                    counts: agent.highlights,
                    palette: palette
                )
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovered ? palette.subtleFill : palette.subtleFill.opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(
                        showsFocusRing ? palette.accent : palette.border,
                        lineWidth: showsFocusRing
                            ? (palette.increaseContrast ? 3 : 2)
                            : palette.borderWidth
                    )
            )
        }
        .buttonStyle(.plain)
        .focusable()
        .focused($isFocused)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityText))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text("打开该来源的健康与覆盖详情"))
    }
}

struct AgentMonitorSourceHealthCard: View {
    let health: AgentMonitorSourceHealth
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    @Environment(\.agentMonitorShowsKeyboardFocus) private var showsKeyboardFocus

    private var showsFocusRing: Bool {
        showsKeyboardFocus && isFocused
    }

    private var observedText: String {
        AgentMonitorRelativeTime.string(from: health.observedAt, to: model.referenceTime)
    }

    var body: some View {
        Button {
            withOptionalMotion(reduceMotion) {
                model.openOverlay(.sourceDetail(health.source))
            }
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                let runningApp = model.runningApp(for: health.source)
                HStack(spacing: 7) {
                    AgentMonitorSourceIconView(
                        source: health.source,
                        iconPNGBase64: runningApp?.iconPNGBase64,
                        bundleID: runningApp?.bundleID,
                        size: 18,
                        fallbackFontSize: 12,
                        accentColor: palette.accent
                    )
                    Text(health.source.displayName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    AgentMonitorStatusChip(
                        text: health.status.displayName,
                        color: agentSourceStatusColor(health.status, palette: palette),
                        palette: palette
                    )
                }

                Text(health.coverage)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("版本 \(health.hostVersion) · \(health.confidence.displayName)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("报告于 \(observedText)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 4) {
                    Text("查看来源详情")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.accent)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(palette.accent)
                        .accessibilityHidden(true)
                }
            }
            .padding(11)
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
        }
        .buttonStyle(.plain)
        .focusable()
        .focused($isFocused)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(health.source.displayName)，\(health.status.displayName)，\(health.coverage)，版本 \(health.hostVersion)，可信度 \(health.confidence.displayName)，报告于 \(observedText)"))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text("打开来源健康详情"))
    }
}

// MARK: - Remote Approval

private func agentMonitorApprovalExpiryText(
    until date: Date?,
    now: Date
) -> String {
    guard let date else {
        return "无到期时间"
    }
    let remaining = Int(ceil(date.timeIntervalSince(now)))
    if remaining <= 0 {
        return "已过期"
    }
    if remaining < 60 {
        return "\(remaining) 秒后到期"
    }
    return "\(Int(ceil(Double(remaining) / 60))) 分钟后到期"
}

struct AgentMonitorApprovalGrantCard: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let grant: AgentMonitorPendingApprovalGrant
    let palette: AgentMonitorSurfacePalette

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("观察端申请远程审批授权")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("主体：\(grant.subjectAlias) · Host 代次 \(grant.hostGeneration)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                AgentMonitorStatusChip(
                    text: "待批准",
                    color: Color(nsColor: .systemYellow),
                    palette: palette
                )
            }

            Text("范围：\(grant.scopes.joined(separator: "、"))")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            Text("仅授权审批标题、脱敏摘要与单次批准/拒绝决定；不传输提示词、完整会话、路径或工具输出。批准时将安装本机 Codex PermissionRequest Hook 并保留既有第三方 Hook。\(agentMonitorApprovalExpiryText(until: grant.expiryDate, now: model.referenceTime))。")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    _ = model.approvePendingApprovalGrant()
                } label: {
                    Label("批准审批授权", systemImage: "checkmark.shield")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    _ = model.rejectPendingApprovalGrant()
                } label: {
                    Label("拒绝", systemImage: "xmark.shield")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer(minLength: 0)
            }
        }
        .agentCard(palette: palette, elevated: true)
        .accessibilityElement(children: .contain)
    }
}

struct AgentMonitorApprovalAccessCard: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let active = model.activeApprovalGrant {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("远程审批授权有效")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("仅用于单次审批决定；\(agentMonitorApprovalExpiryText(until: active.expiresAt, now: model.referenceTime))，到期自动失效。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    AgentMonitorStatusChip(
                        text: "有效",
                        color: Color(nsColor: .systemGreen),
                        palette: palette
                    )
                }
            } else if model.canRequestObserverApprovalGrant {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("远程审批尚未授权")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("观察端已协商审批桥接；需 Host 明确批准 NativeAction 授权后，才会显示远端审批请求。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                }

                Button {
                    _ = model.requestObserverApprovalGrant()
                } label: {
                    Label("申请远程审批授权（4 分钟）", systemImage: "lock.open.shield")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Text("当前观察端连接未协商审批桥接，或没有有效的 NativeAction 授权；远程审批保持不可用。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .agentCard(palette: palette)
        .accessibilityElement(children: .contain)
    }
}

struct AgentMonitorApprovalRequestCard: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let item: AgentMonitorApprovalItem
    let palette: AgentMonitorSurfacePalette

    private var expiryText: String {
        agentMonitorApprovalExpiryText(
            until: item.request.expiresAt,
            now: model.referenceTime
        )
    }

    private var stateText: String {
        switch item.state {
        case .pending:
            return item.request.isExpired(at: model.referenceTime)
                ? "已过期"
                : "等待决定"
        case .confirming(let choice):
            let label = item.selectedOptionLabel ?? choice.displayName
            return "待确认「\(label)」"
        case .sending(let choice):
            let label = item.selectedOptionLabel ?? choice.displayName
            return "发送「\(label)」中"
        case .resolved(_, let status):
            return status.displayName
        case .localFailure:
            return "未完成"
        }
    }

    private var stateColor: Color {
        switch item.state {
        case .pending:
            return item.request.isExpired(at: model.referenceTime)
                ? Color(nsColor: .systemRed)
                : Color(nsColor: .systemYellow)
        case .confirming:
            return Color(nsColor: .systemYellow)
        case .sending:
            return palette.accent
        case .resolved(_, let status):
            return status == .applied
                ? Color(nsColor: .systemGreen)
                : Color(nsColor: .systemRed)
        case .localFailure:
            return Color(nsColor: .systemRed)
        }
    }

    var body: some View {
        let contentText = item.request.displayContent
        let isPending = item.state == .pending && !item.request.isExpired(at: model.referenceTime)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: item.request.kind.symbolName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isPending ? palette.statusAttention : palette.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("待审批请求 · \(item.request.title)")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text("\(item.request.kind.displayName) · \(expiryText)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                AgentMonitorStatusChip(
                    text: stateText,
                    color: stateColor,
                    palette: palette
                )
            }

            Text(contentText.isEmpty ? "无法获取待审批内容，请前往查看。" : contentText)
                .font(.system(size: 11.5))
                .foregroundStyle(.primary)
                .textSelection(.disabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.subtleFill.opacity(0.85))
                )

            approvalActions
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isPending ? palette.statusAttention.opacity(0.11) : palette.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isPending ? palette.statusAttention.opacity(0.45) : palette.border,
                    lineWidth: isPending ? 1.2 : palette.borderWidth
                )
        )
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var approvalActions: some View {
        let options = item.request.resolvedOptions
        let isExpired = item.request.isExpired(at: model.referenceTime)
        switch item.state {
        case .pending:
            let executableOptions = options.filter { $0.choice != nil }
            let infoOnlyOptions = options.filter { $0.choice == nil }
            VStack(alignment: .leading, spacing: 6) {
                if !executableOptions.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(executableOptions) { option in
                            if let choice = option.choice {
                                if choice == .approve {
                                    Button {
                                        _ = model.beginApprovalDecision(
                                            item.id,
                                            choice: choice,
                                            optionLabel: option.label
                                        )
                                    } label: {
                                        Label(option.label, systemImage: "checkmark")
                                            .font(.system(size: 11, weight: .medium))
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    .disabled(!model.hasActiveApprovalGrant || isExpired)
                                } else {
                                    Button {
                                        _ = model.beginApprovalDecision(
                                            item.id,
                                            choice: choice,
                                            optionLabel: option.label
                                        )
                                    } label: {
                                        Label(option.label, systemImage: "xmark")
                                            .font(.system(size: 11, weight: .medium))
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(!model.hasActiveApprovalGrant || isExpired)
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
                if !infoOnlyOptions.isEmpty {
                    HStack(spacing: 6) {
                        Text("请求选项：")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        ForEach(infoOnlyOptions) { option in
                            Text(option.label)
                                .font(.system(size: 10.5, weight: .medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(palette.subtleFill)
                                )
                        }
                    }
                }
                if !model.hasActiveApprovalGrant {
                    Text("当前设备未开启远程审批授权，可在「授权」页为该设备开启后操作。")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
        case .confirming(let choice):
            let selectedLabel = item.selectedOptionLabel ?? choice.displayName
            VStack(alignment: .leading, spacing: 6) {
                Text("确认选择「\(selectedLabel)」？发送后不会自动重试。")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button {
                        _ = model.confirmApprovalDecision(item.id)
                    } label: {
                        Text("确认「\(selectedLabel)」")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button("取消") {
                        model.cancelApprovalDecision(item.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Spacer(minLength: 0)
                }
            }
        case .sending:
            Text("已发送，等待 Host 回执；失败不会自动重试。")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .resolved:
            HStack(spacing: 8) {
                Button("关闭提示") {
                    model.dismissApprovalItem(item.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Spacer(minLength: 0)
            }
        case .localFailure(let message):
            VStack(alignment: .leading, spacing: 6) {
                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("关闭提示") {
                    model.dismissApprovalItem(item.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }
}

// MARK: - Authorizations

struct AgentMonitorAuthorizationsSection: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("逐设备监控授权")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("同一台设备仅展示一条当前连接中的授权记录，状态与有效期跟随 OpenUU 连接；远程审批开关按设备单独确认并持久化保存，具体审批请求请在对应会话详情顶部操作。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                let deviceItems = model.deviceAuthorizations
                if deviceItems.isEmpty {
                    AgentMonitorEmptyStateView(
                        icon: "checkmark.shield",
                        title: "暂无在线监控授权",
                        message: "授权连接跟随 OpenUU 连接状态；在 OpenUU 中连接设备并开启监控后，这里会为每台设备展示一条授权记录。",
                        palette: palette
                    )
                } else {
                    ForEach(deviceItems) { item in
                        AgentMonitorDeviceAuthorizationCard(
                            model: model,
                            item: item,
                            palette: palette,
                            reduceMotion: reduceMotion
                        )
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 14)
        }
    }
}

struct AgentMonitorDeviceAuthorizationCard: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let item: AgentMonitorDeviceAuthorizationSummary
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    private var authorization: AgentMonitorAuthorization {
        item.primaryAuthorization
    }

    private var statusText: String {
        if item.isMuted {
            return "已静音"
        }
        return item.isConnected ? "已连接 · 有效" : "有效"
    }

    private var statusColor: Color {
        if item.isMuted {
            return Color(nsColor: .systemOrange)
        }
        return Color(nsColor: .systemGreen)
    }

    private var approvalStatusLabel: String {
        if item.isRemoteApprovalActive {
            return "已开启 · 跟随 OpenUU 连接"
        }
        if item.isRemoteApprovalPersistedEnabled {
            return "已记录开启 · 等待通道就绪"
        }
        return "未开启（主控端单独确认后生效）"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(item.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                AgentMonitorStatusChip(
                    text: statusText,
                    color: statusColor,
                    palette: palette
                )
            }

            HStack(alignment: .top, spacing: 12) {
                AgentMonitorMetadataItem(label: "有效期", value: "跟随 OpenUU 连接状态")
                AgentMonitorMetadataItem(label: "范围", value: item.scopeSummary)
            }

            HStack(alignment: .top, spacing: 12) {
                AgentMonitorMetadataItem(label: "关联任务", value: "\(item.taskCount) 个活动任务")
                if item.canManageRemoteApproval {
                    AgentMonitorMetadataItem(label: "远程审批", value: approvalStatusLabel)
                }
            }

            HStack(spacing: 8) {
                if item.canManageRemoteApproval, let deviceID = item.deviceID {
                    if item.isRemoteApprovalPersistedEnabled {
                        Button {
                            model.disableRemoteApproval(for: deviceID)
                        } label: {
                            Label("关闭远程审批", systemImage: "lock.shield")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Button {
                            model.requestEnableRemoteApproval(
                                deviceID: deviceID,
                                deviceName: item.displayName
                            )
                        } label: {
                            Label("开启远程审批…", systemImage: "lock.open.shield")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                Button {
                    model.toggleMuteAuthorization(authorization.id)
                } label: {
                    Label(
                        item.isMuted ? "取消静音" : "静音该设备",
                        systemImage: item.isMuted ? "speaker.wave.2" : "speaker.slash"
                    )
                    .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(authorization.isRevoked)
                .accessibilityLabel(Text(item.isMuted ? "取消静音该设备授权" : "静音该设备授权"))

                Button(role: .destructive) {
                    model.requestRevokeAuthorization(authorization.id)
                } label: {
                    Label("撤销授权", systemImage: "xmark.shield")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(authorization.isRevoked)
                .accessibilityLabel(Text("撤销该设备的监控授权"))
                .accessibilityHint(Text("会先显示确认框；不影响原配对、远控与 Host"))

                Spacer(minLength: 0)
            }

            if item.isMuted {
                Text("该设备已静音本地提醒；待处理计数与未读仍保留。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
        .agentCard(palette: palette)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Connection & Cost

struct AgentMonitorConnectionSection: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    private var effectiveStatus: AgentMonitorSyncStatus {
        model.effectiveSyncStatus
    }

    private var relayBytesText: String {
        guard model.connection.isAgentRelayByteCountMeasured else {
            return "尚未计量"
        }
        let bytes = model.connection.agentRelayBytes
        let clamped = Int64(min(bytes, UInt64(Int64.max)))
        return ByteCountFormatter.string(fromByteCount: clamped, countStyle: .file)
    }

    private var usesRuntimeObservation: Bool {
        model.connection.runtimeObservation != nil
    }

    private var pathTimeLabel: String {
        usesRuntimeObservation ? "状态采样时间" : "路径核验时间"
    }

    private var heartbeatLabel: String {
        usesRuntimeObservation ? "心跳 ACK 时间" : "最近心跳确认"
    }

    private var heartbeatValue: String {
        if usesRuntimeObservation {
            return "运行时未提供"
        }
        return model.connection.heartbeatAckAt.map {
            AgentMonitorRelativeTime.string(from: $0, to: model.referenceTime)
        } ?? "尚未收到"
    }

    private var projectionWatermarkText: String {
        if model.snapshot.streamID.isEmpty {
            return AgentMonitorProjectionCopy.projectionWaitingWatermark
        }
        return "#\(model.snapshot.watermark) · 可重放起点 #\(model.snapshot.earliestReplayable)"
    }

    private var queuedLabel: String {
        usesRuntimeObservation ? "Agent outbox 待发" : "暂存待发投影"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("连接与成本")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("默认 follow_openuu 复用 OpenUU 现有连接与路径。严格直连需在发送时确认直连路径，目前暂未开放，仅保留状态说明。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Agent 发送模式")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)

                    ForEach(AgentMonitorConnectionMode.allCases) { mode in
                        AgentMonitorConnectionModeRow(
                            mode: mode,
                            isSelected: model.connection.mode == mode,
                            isEnabled: mode == .followOpenUU || model.isDirectOnlySelectable,
                            unavailableReason: mode == .directOnly && !model.isDirectOnlySelectable
                                ? AgentMonitorDirectOnlyCapability.unavailableSummary
                                : nil,
                            palette: palette
                        ) {
                            withOptionalMotion(reduceMotion) {
                                _ = model.requestConnectionMode(mode)
                            }
                        }
                    }

                    Text("当前结论：上游共用控制流无法在发送时原子确认并隔离真实直连路径，因此 direct_only 保持未开放并禁用，仅显示说明；不会把中继或未知路径当直连。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .agentCard(palette: palette)

                VStack(alignment: .leading, spacing: 9) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("同步状态")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                        if let role = model.connection.runtimeObservation?.role {
                            AgentMonitorSummaryPill(
                                icon: role == .host ? "server.rack" : "eye",
                                text: role.displayName,
                                tone: .accent,
                                palette: palette
                            )
                        }
                        Spacer(minLength: 4)
                        AgentMonitorStatusChip(
                            text: effectiveStatus.displayName,
                            color: agentSyncStatusColor(effectiveStatus, palette: palette),
                            palette: palette
                        )
                    }

                    if let reason = model.effectiveUnavailableReason {
                        Text(reason)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(alignment: .top, spacing: 12) {
                        AgentMonitorMetadataItem(
                            label: "当前模式",
                            value: "\(model.connection.mode.displayName) (\(model.connection.mode.rawValue))"
                        )
                        AgentMonitorMetadataItem(
                            label: "最近核验路径",
                            value: model.connection.verifiedPath.displayName
                        )
                    }

                    HStack(alignment: .top, spacing: 12) {
                        AgentMonitorMetadataItem(
                            label: pathTimeLabel,
                            value: model.connection.lastVerifiedAt.map {
                                AgentMonitorRelativeTime.string(from: $0, to: model.referenceTime)
                            } ?? (usesRuntimeObservation ? "尚未采样" : "尚未核验")
                        )
                        AgentMonitorMetadataItem(
                            label: heartbeatLabel,
                            value: heartbeatValue
                        )
                    }

                    HStack(alignment: .top, spacing: 12) {
                        AgentMonitorMetadataItem(
                            label: "投影水位",
                            value: projectionWatermarkText
                        )
                        AgentMonitorMetadataItem(
                            label: queuedLabel,
                            value: "\(model.connection.queuedProjectionCount) 项"
                        )
                        AgentMonitorMetadataItem(
                            label: "Agent 经中继字节",
                            value: relayBytesText
                        )
                    }

                    Text(model.connection.upstreamPathSummary)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Divider()
                        .overlay(palette.border)

                    HStack(spacing: 8) {
                        Button {
                            _ = model.retrySync()
                        } label: {
                            Label(
                                usesRuntimeObservation ? "刷新状态" : "重试连接",
                                systemImage: "arrow.clockwise"
                            )
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel(usesRuntimeObservation ? "刷新真实 Agent 运行时状态" : "重试监控连接")
                        .accessibilityHint("不会用本地状态伪装连接已恢复")

                        if model.connection.mode == .directOnly {
                            Button {
                                withOptionalMotion(reduceMotion) {
                                    _ = model.requestConnectionMode(.followOpenUU)
                                }
                            } label: {
                                Label("切回跟随 OpenUU", systemImage: "arrow.uturn.backward")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel("切回 follow_openuu 模式")
                        }

                        Spacer(minLength: 0)

                        if let retryAt = model.connection.lastRetryAt {
                            Text("上次重试 \(AgentMonitorRelativeTime.string(from: retryAt, to: model.referenceTime))")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .agentCard(palette: palette)

                AgentMonitorHostRuntimeCard(
                    model: model,
                    palette: palette
                )

                AgentMonitorObserverConnectionCard(
                    model: model,
                    palette: palette
                )

                Text("原远控继续按上游规则并行直连升级、失败回退与中继；切换 Agent 模式不会断开原远控、剪贴板、文件传输或设备发现，也不会改变 Host 状态。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(AgentMonitorProjectionCopy.capabilitySummary)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 14)
        }
    }
}

struct AgentMonitorHostRuntimeCard: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette

    private var observation: AgentMonitorRuntimeObservation? {
        model.hostRuntimeObservation
    }

    private var enabledText: String {
        guard let status = observation?.status else {
            return "未读取"
        }
        return status.hostAgentEnabled ? "已启用" : "未启用"
    }

    private var enabledColor: Color {
        guard let status = observation?.status else {
            return palette.statusNeutral
        }
        return status.hostAgentEnabled ? palette.statusSuccess : palette.statusCritical
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("本机 Host Agent 运行时")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                AgentMonitorStatusChip(
                    text: enabledText,
                    color: enabledColor,
                    palette: palette
                )
            }

            if let observation {
                let status = observation.status
                HStack(alignment: .top, spacing: 12) {
                    AgentMonitorMetadataItem(
                        label: "连接 / 逻辑会话",
                        value: "\(status.connected ? "已连接" : "未连接") · \(status.logicalOpen ? "打开" : "关闭")"
                    )
                    AgentMonitorMetadataItem(
                        label: "Hello / 待审批",
                        value: "\(status.helloReceived ? "已收到" : "未收到") · \(status.pendingSubscription ? "有请求" : "无")"
                    )
                    AgentMonitorMetadataItem(
                        label: "Host 代次",
                        value: status.hostGeneration > 0 ? "\(status.hostGeneration)" : "未报告"
                    )
                }
                HStack(alignment: .top, spacing: 12) {
                    AgentMonitorMetadataItem(
                        label: "授权状态",
                        value: status.authorized
                            ? "已授权（\(status.grantState)）"
                            : "未授权（\(status.grantState)）"
                    )
                    AgentMonitorMetadataItem(
                        label: "协商能力",
                        value: status.negotiatedVersion.map { version in
                            "v\(version) · features \(status.negotiatedFeatures ?? 0)"
                        } ?? "尚未协商"
                    )
                    AgentMonitorMetadataItem(
                        label: "Outbox 待发",
                        value: "\(status.outboxPending) 帧"
                    )
                }
                Text("状态采样于 \(AgentMonitorRelativeTime.string(from: observation.observedAt, to: model.referenceTime))；未连接时不会推断已授权或已同步。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("尚未读取 Host Agent 状态。监控关闭时不会调用任何 Agent FFI。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
                .overlay(palette.border)

            if let pending = model.pendingHostSubscription {
                AgentMonitorPendingSubscriptionCard(
                    pending: pending,
                    model: model,
                    palette: palette
                )
            } else {
                Text("当前没有待审批的观察端订阅请求。观察端必须先通过 OpenUU 握手，再由本机明确批准。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .agentCard(palette: palette)
        .accessibilityElement(children: .contain)
    }
}

struct AgentMonitorPendingSubscriptionCard: View {
    let pending: AgentMonitorPendingSubscription
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette

    private var isExpired: Bool {
        pending.isExpired(at: model.referenceTime)
    }

    private var directionText: String {
        pending.direction == "host_to_observer" ? "主机 → 观察端" : pending.direction
    }

    private var purposeText: String {
        pending.purpose == "status_projection" ? "任务状态投影（只读）" : pending.purpose
    }

    private var expiryText: String {
        guard let expiresAt = pending.expiresAt else {
            return "未报告"
        }
        if isExpired {
            return "已过期"
        }
        let remaining = AgentMonitorRelativeTime.durationString(
            expiresAt.timeIntervalSince(model.referenceTime)
        )
        return "\(expiresAt.formatted(date: .abbreviated, time: .shortened))（约 \(remaining)后）"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label("待审批观察端订阅", systemImage: "person.badge.shield.checkmark")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                AgentMonitorStatusChip(
                    text: isExpired ? "已过期" : "等待批准",
                    color: isExpired ? palette.statusCritical : palette.statusAttention,
                    palette: palette
                )
            }

            Text("请求设备：\(pending.subjectAlias)")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)

            HStack(alignment: .top, spacing: 12) {
                AgentMonitorMetadataItem(label: "方向", value: directionText)
                AgentMonitorMetadataItem(label: "用途", value: purposeText)
                AgentMonitorMetadataItem(
                    label: "期望修订",
                    value: "r\(pending.expectedRevision)"
                )
            }
            HStack(alignment: .top, spacing: 12) {
                AgentMonitorMetadataItem(label: "来源", value: pending.sourceSummary)
                AgentMonitorMetadataItem(label: "范围", value: pending.scopeSummary)
            }
            AgentMonitorMetadataItem(label: "请求到期", value: expiryText)

            Text(
                pending.codingMode
                    ? "该请求来自 Coding 模式，但未通过“原远控 Viewer 同设备身份”自动授权（Viewer 已断开或身份不一致）。仍可由本机明确批准或拒绝，均不会断开原 OpenUU 远控。"
                    : "批准会写入核心授权库并发送 SubscriptionGrant；拒绝只返回拒绝原因，不创建授权。两者都不会断开原 OpenUU 远控。"
            )
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    _ = model.rejectPendingSubscription()
                } label: {
                    Label("拒绝请求", systemImage: "xmark")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("拒绝观察端订阅请求")

                Spacer(minLength: 0)

                Button {
                    _ = model.approvePendingSubscription()
                } label: {
                    Label("批准并授权", systemImage: "checkmark.shield")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isExpired)
                .accessibilityLabel("批准观察端订阅请求")
                .accessibilityHint("授权会被核心校验并持久化，不会由界面本地伪造")
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(palette.elevatedFill.opacity(0.75))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(
                    isExpired ? palette.statusCritical.opacity(0.55) : palette.border,
                    lineWidth: palette.borderWidth
                )
        )
        .accessibilityElement(children: .contain)
    }
}

struct AgentMonitorObserverConnectionCard: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette

    private var observation: AgentMonitorRuntimeObservation? {
        model.observerRuntimeObservation
    }

    private var headerText: String {
        guard let status = observation?.status else {
            return model.observerConnectionRequestedAt == nil ? "未连接" : "连接请求中"
        }
        if status.authorized {
            return "已授权"
        }
        if status.connected {
            return status.pendingSubscription ? "待 Host 审批" : "已连接"
        }
        return "未连接"
    }

    private var headerColor: Color {
        guard let status = observation?.status else {
            return model.observerConnectionRequestedAt == nil
                ? palette.statusNeutral
                : palette.statusInfo
        }
        if status.authorized {
            return palette.statusSuccess
        }
        if status.connected {
            return palette.statusAttention
        }
        return palette.statusNeutral
    }

    private var hasObserverRuntime: Bool {
        observation != nil || model.observerConnectionRequestedAt != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("观察端连接")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                AgentMonitorStatusChip(
                    text: headerText,
                    color: headerColor,
                    palette: palette
                )
            }

            Text("使用独立 Agent 逻辑会话连接另一台 OpenUU Host，不占用原 Viewer、剪贴板或远控会话。")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let observation {
                let status = observation.status
                HStack(alignment: .top, spacing: 12) {
                    AgentMonitorMetadataItem(
                        label: "连接 / 会话",
                        value: "\(status.connected ? "已连接" : "未连接") · \(status.logicalOpen ? "打开" : "关闭")"
                    )
                    AgentMonitorMetadataItem(
                        label: "握手 / 授权",
                        value: "\(status.helloAckAccepted ? "已接受" : "未接受") · \(status.authorized ? "已授权" : "未授权")"
                    )
                    AgentMonitorMetadataItem(
                        label: "授权状态",
                        value: status.grantState
                    )
                }
                HStack(alignment: .top, spacing: 12) {
                    AgentMonitorMetadataItem(
                        label: "链路 / 传输",
                        value: "\(status.linkMode ?? "未报告") · \(status.linkTransport ?? "未报告")"
                    )
                    AgentMonitorMetadataItem(
                        label: "RTT / 物理局域网",
                        value: "\(status.rttMS.map { "\($0) ms" } ?? "未报告") · \(status.physicalLAN.map { $0 ? "是" : "否" } ?? "未报告")"
                    )
                    AgentMonitorMetadataItem(
                        label: "订阅 ID",
                        value: status.subscriptionID.isEmpty ? "未报告" : status.subscriptionID
                    )
                }
                if !status.connected, model.observerConnectionRequestedAt != nil {
                    Text("连接请求已提交；正在等待运行时回报握手结果，不会假定已经连接。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Text("状态采样于 \(AgentMonitorRelativeTime.string(from: observation.observedAt, to: model.referenceTime))；核心未提供心跳 ACK 时间与中继字节计量。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
                .overlay(palette.border)

            VStack(alignment: .leading, spacing: 5) {
                Text("Host 地址、设备码或 openuu:// 票据")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField(
                    "例如 192.168.1.20、9 位设备码或 openuu:// 票据",
                    text: $model.observerTarget
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5))
                .accessibilityLabel("远端 Host 地址、设备码或票据")
            }

            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("端口")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("39481", text: $model.observerPortText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(width: 76)
                        .accessibilityLabel("远端 Host 端口")
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("订阅 ID（仅字母、数字与 - _ . :）")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("订阅 ID", text: $model.observerSubscriptionID)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                        .accessibilityLabel("Agent 订阅 ID")
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("连接 PIN（仅本次使用，不写入磁盘）")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                SecureField("PIN", text: $model.observerPIN)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5, design: .monospaced))
                    .accessibilityLabel("本次连接 PIN")
                    .accessibilityHint("PIN 提交后立即清空，不会保存")
            }

            Text("申请来源 mask=16383：全部 14 个 Coding Agent 来源（Codex、Orca、Claude Code、Antigravity、ZCode、MiniMax Code、Kimi Code、Cursor、DeepSeek Harness、WorkBuddy、CodeBuddy、TRAE、T3 Code、Gemini）；host_generation=1；默认请求 24 小时只读订阅，实际授权由 Host 批准。")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    _ = model.requestObserverConnection()
                } label: {
                    Label("连接并请求订阅", systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!model.canRequestObserverConnection)
                .accessibilityLabel("连接 Host 并请求只读订阅")
                .accessibilityHint("需要非空 Host、有效端口、PIN 与合法订阅 ID")

                Button {
                    _ = model.disconnectObserver()
                } label: {
                    Label("断开观察端", systemImage: "xmark.circle")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!hasObserverRuntime)
                .accessibilityLabel("断开 Agent 观察端")

                Spacer(minLength: 0)
            }

            if model.observerPIN.isEmpty, model.observerConnectionRequestedAt != nil {
                Text("PIN 已在提交后清空；重连时需重新输入。")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .agentCard(palette: palette)
        .accessibilityElement(children: .contain)
    }
}

struct AgentMonitorConnectionModeRow: View {
    let mode: AgentMonitorConnectionMode
    let isSelected: Bool
    let isEnabled: Bool
    let unavailableReason: String?
    let palette: AgentMonitorSurfacePalette
    let action: () -> Void

    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    @Environment(\.agentMonitorShowsKeyboardFocus) private var showsKeyboardFocus

    private var showsFocusRing: Bool {
        showsKeyboardFocus && isFocused
    }

    private var accessibilityValue: String {
        if isSelected {
            return "已选择"
        }
        return isEnabled ? "未选择" : "不可用，\(unavailableReason ?? "当前不可用")"
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected ? palette.accent : (isEnabled ? Color.secondary : Color.secondary.opacity(0.5)))
                    .padding(.top, 1)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(mode.displayName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(isEnabled ? Color.primary : Color.primary.opacity(0.55))
                        Text(mode.rawValue)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                        if !isEnabled {
                            Text("暂未开放")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(palette.subtleFill))
                        }
                    }
                    Text(unavailableReason ?? mode.detail)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isSelected
                            ? palette.selectedFill
                            : (isHovered && isEnabled ? palette.subtleFill : palette.elevatedFill.opacity(0.6))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(
                        showsFocusRing
                            ? palette.accent
                            : (isSelected ? palette.accent.opacity(0.8) : palette.border),
                        lineWidth: showsFocusRing
                            ? (palette.increaseContrast ? 3 : 2)
                            : palette.borderWidth
                    )
            )
        }
        .buttonStyle(.plain)
        .focusable(isEnabled)
        .focused($isFocused)
        .onHover { isHovered = $0 }
        .disabled(!isEnabled)
        .accessibilityLabel(Text("\(mode.displayName)，\(mode.detail)"))
        .accessibilityValue(Text(accessibilityValue))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Child Overlays

struct AgentMonitorChildOverlayHost: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool

    var body: some View {
        ZStack {
            palette.overlayDim
                .ignoresSafeArea()
                .onTapGesture {
                    // Outside clicks never implicitly submit or dismiss a guarded child interaction.
                }
                .accessibilityHidden(true)

            if let confirmation = model.pendingConfirmation {
                AgentMonitorConfirmationCard(
                    confirmation: confirmation,
                    model: model,
                    palette: palette
                )
            } else if let overlay = model.activeOverlay {
                switch overlay {
                case .settings:
                    AgentMonitorSettingsOverlay(
                        model: model,
                        palette: palette
                    )
                case .hookConfig:
                    AgentMonitorHookConfigOverlay(
                        model: model,
                        palette: palette
                    )
                case .sourceDetail(let source):
                    AgentMonitorSourceDetailOverlay(
                        source: source,
                        model: model,
                        palette: palette
                    )
                }
            }
        }
        .transition(reduceMotion ? .identity : .opacity)
        .accessibilityElement(children: .contain)
    }
}

struct AgentMonitorConfirmationCard: View {
    enum FocusTarget: Hashable {
        case cancel
        case confirm
    }

    let confirmation: AgentMonitorConfirmation
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette

    @FocusState private var focusedButton: FocusTarget?

    private var title: String {
        switch confirmation {
        case .revokeAuthorization:
            return "撤销监控授权？"
        case .disableMonitoring:
            return "关闭 Agent 监控？"
        case .installHook(let source):
            return "写入 \(source.displayName) 只读 Hook？"
        case .uninstallHook(let source):
            return "移除 \(source.displayName) 只读 Hook？"
        case .enableRemoteApproval(_, let deviceName):
            return "为“\(deviceName)”开启远程审批？"
        }
    }

    private var message: String {
        switch confirmation {
        case .revokeAuthorization(_, let deviceAlias):
            return "将立即撤销“\(deviceAlias)”的 Agent 监控授权，停止该设备的新投影与待办，并让旧通知失效。原设备配对、远控、剪贴板与 Host 不受影响；已失效通知不会重新弹出。"
        case .disableMonitoring:
            return "关闭后，唯一状态图标恢复上游左键原菜单与原图标，不再显示 Agent 徽标。原 Host、远控、剪贴板与设备发现保持运行。"
        case .installHook(let source):
            return "OpenUU 将先备份现有配置，再合并写入 \(hookConfigDisplayPath(for: source)) 的只读状态 Hook。Hook 仅回传事件与会话白名单元数据，不回传提示词或正文，并始终保持 stdout/stderr 为空；可随时卸载还原。"
        case .uninstallHook(let source):
            return "OpenUU 仅移除自己写入 \(hookConfigDisplayPath(for: source)) 的只读 Hook，并保留工具原有配置、其他 Hook 与会话数据。"
        case .enableRemoteApproval(_, let deviceName):
            return "确认为“\(deviceName)”单独开启远程审批？授权将持久化记录在本机该设备配置中，有效期跟随 OpenUU 连接状态，无需被控端再次同意；其他设备仍需单独确认。"
        }
    }

    private var confirmLabel: String {
        switch confirmation {
        case .revokeAuthorization:
            return "撤销授权"
        case .disableMonitoring:
            return "关闭监控"
        case .installHook:
            return "确认写入"
        case .uninstallHook:
            return "确认移除"
        case .enableRemoteApproval:
            return "确认开启"
        }
    }

    private var confirmSymbol: String {
        switch confirmation {
        case .revokeAuthorization:
            return "xmark.shield.fill"
        case .disableMonitoring:
            return "power"
        case .installHook:
            return "doc.badge.plus"
        case .uninstallHook:
            return "arrow.uturn.backward"
        case .enableRemoteApproval:
            return "lock.open.shield"
        }
    }

    private var confirmTint: Color {
        switch confirmation {
        case .installHook, .enableRemoteApproval:
            return palette.accent
        case .revokeAuthorization, .disableMonitoring, .uninstallHook:
            return palette.statusCritical
        }
    }

    private func hookConfigDisplayPath(
        for source: AgentMonitorSource
    ) -> String {
        guard let url = AgentMonitorHookConfigInstaller.configURL(
            for: source
        ) else {
            return "对应工具配置"
        }
        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        let configPath = url.path
        if configPath.hasPrefix(homePath + "/") {
            return "~" + configPath.dropFirst(homePath.count)
        }
        return url.lastPathComponent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: confirmSymbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(confirmTint)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }

            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("取消") {
                    model.cancelPendingAction()
                }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
                .focused($focusedButton, equals: .cancel)
                .accessibilityLabel("取消该操作")

                Button {
                    _ = model.confirmPendingAction()
                } label: {
                    Label(confirmLabel, systemImage: confirmSymbol)
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(confirmTint)
                .focused($focusedButton, equals: .confirm)
                .accessibilityLabel(Text(confirmLabel))
            }
        }
        .padding(16)
        .frame(maxWidth: 420)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(palette.elevatedFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(palette.strongBorder, lineWidth: palette.borderWidth + 0.5)
        )
        .shadow(color: Color.black.opacity(0.26), radius: 18, y: 8)
        .onAppear {
            focusedButton = .cancel
        }
        .accessibilityElement(children: .contain)
    }
}

struct AgentMonitorSettingsOverlay: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette

    private var leftClickBinding: Binding<Bool> {
        Binding(
            get: { model.leftClickOpensMenuPreference },
            set: { model.leftClickOpensMenuPreference = $0 }
        )
    }

    private var allowToolTitlesBinding: Binding<Bool> {
        Binding(
            get: { model.allowToolDisplayTitlesPreference },
            set: { model.allowToolDisplayTitlesPreference = $0 }
        )
    }

    private var hideSessionTitlesBinding: Binding<Bool> {
        Binding(
            get: { model.hideSessionTitlesPreference },
            set: { model.hideSessionTitlesPreference = $0 }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("监控面板设置")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    model.closeOverlay()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭监控面板设置")
            }

            Toggle(isOn: leftClickBinding) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("左键打开原菜单")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("开启后，左键恢复上游原菜单；仍可右键，或通过菜单中的“Agent 监控面板”打开面板。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            .accessibilityLabel("左键打开原菜单")
            .accessibilityValue(Text(model.leftClickOpensMenuPreference ? "已开启" : "已关闭"))
            .accessibilityHint(Text("恢复完全上游左键手势，仅影响启用监控时的左键行为"))

            Toggle(isOn: allowToolTitlesBinding) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("读取工具显示标题")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("授权后仅读取各工具界面已显示的会话标题字段（可能由首条 prompt 自动生成），不读取正文、提示词或工具内容。未授权时仅显示用户显式命名的标题。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            .accessibilityLabel("读取工具显示标题")
            .accessibilityValue(Text(model.allowToolDisplayTitlesPreference ? "已授权" : "未授权"))

            Toggle(isOn: hideSessionTitlesBinding) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("隐藏会话标题")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("开启后所有会话标题在投影与面板中替换为匿名会话别名，不显示显式或自动标题。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            .accessibilityLabel("隐藏会话标题")
            .accessibilityValue(Text(model.hideSessionTitlesPreference ? "已开启" : "已关闭"))

            Divider()
                .overlay(palette.border)

            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("只读 Hook 配置")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("支持 \(AgentMonitorHookConfigInstaller.supportedSources.count) 个工具；仅在逐项确认后备份、合并写入或卸载还原，不修改 Claude 配置。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button("管理…") {
                    model.openOverlay(.hookConfig)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("管理只读 Hook 配置")
            }

            Divider()
                .overlay(palette.border)

            Text("关闭 Agent 监控只隐藏新入口与面板，不停止原 Host、远控、剪贴板或文件传输。关闭后重新打开面板会保留当前视图状态。")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("如需重新启用监控，请使用启动参数 --enable-agent-monitor 或环境变量 OPENUU_AGENT_MONITOR=1 启动 OpenUU。")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button(role: .destructive) {
                    model.requestDisableMonitoring()
                } label: {
                    Label("关闭 Agent 监控…", systemImage: "power")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("关闭 Agent 监控，需要确认")

                Spacer(minLength: 0)

                Button("完成") {
                    model.closeOverlay()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityLabel("完成并关闭监控面板设置")
            }
        }
        .padding(16)
        .frame(maxWidth: 420)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(palette.elevatedFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(palette.strongBorder, lineWidth: palette.borderWidth + 0.5)
        )
        .shadow(color: Color.black.opacity(0.26), radius: 18, y: 8)
        .accessibilityElement(children: .contain)
    }
}

struct AgentMonitorHookConfigOverlay: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette

    private let sources = AgentMonitorHookConfigInstaller.supportedSources

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "doc.badge.gearshape")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
                Text("只读 Hook 配置")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    model.closeOverlay()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭只读 Hook 配置")
            }

            Text("仅在确认后备份并合并写入对应工具的只读状态 Hook；不写入 Claude/Codex 配置，不接管权限决定，不发送提示词或会话正文。")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                LazyVStack(spacing: 7) {
                    ForEach(sources, id: \.rawValue) { source in
                        hookRow(for: source)
                    }
                }
                .padding(.vertical, 1)
            }
            .frame(height: 350)
            .accessibilityLabel("只读 Hook 来源列表")

            HStack(spacing: 8) {
                Text("已安装 \(model.installedHookCount) / \(sources.count)")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("返回设置") {
                    model.openOverlay(.settings)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("返回监控面板设置")
            }
        }
        .padding(16)
        .frame(maxWidth: 500)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(palette.elevatedFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(palette.strongBorder, lineWidth: palette.borderWidth + 0.5)
        )
        .shadow(color: Color.black.opacity(0.26), radius: 18, y: 8)
        .onAppear {
            model.refreshHookConfigStatuses()
        }
        .accessibilityElement(children: .contain)
    }

    private func hookRow(
        for source: AgentMonitorSource
    ) -> some View {
        let status = model.hookConfigStatuses[source]
        let isInstalled = status?.isInstalled == true
        let runningApp = model.runningApp(for: source)
        return HStack(spacing: 9) {
            AgentMonitorSourceIconView(
                source: source,
                iconPNGBase64: runningApp?.iconPNGBase64,
                bundleID: runningApp?.bundleID,
                size: 20,
                fallbackFontSize: 12,
                accentColor: palette.accent
            )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(source.displayName)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    AgentMonitorStatusChip(
                        text: status == nil ? "检查中" : (isInstalled ? "已安装" : "未安装"),
                        color: isInstalled ? palette.statusSuccess : palette.statusNeutral,
                        palette: palette
                    )
                }
                Text(hookConfigPath(status))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 6)

            Button(isInstalled ? "卸载" : "安装") {
                model.requestHookConfigChange(
                    source: source,
                    install: !isInstalled
                )
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(status == nil)
            .accessibilityLabel(
                "\(isInstalled ? "卸载" : "安装") \(source.displayName) 只读 Hook"
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(palette.subtleFill.opacity(0.72))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(palette.border, lineWidth: palette.borderWidth)
        )
        .accessibilityElement(children: .contain)
    }

    private func hookConfigPath(
        _ status: AgentMonitorHookInstallStatus?
    ) -> String {
        guard let url = status?.configURL else {
            return "正在检查本机配置…"
        }
        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        let path = url.path
        if path.hasPrefix(homePath + "/") {
            return "~" + path.dropFirst(homePath.count)
        }
        return url.lastPathComponent
    }
}

struct AgentMonitorSourceDetailOverlay: View {
    let source: AgentMonitorSource
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette

    private var health: AgentMonitorSourceHealth {
        model.sourceHealth(for: source)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            let runningApp = model.runningApp(for: source)
            HStack(spacing: 8) {
                AgentMonitorSourceIconView(
                    source: source,
                    iconPNGBase64: runningApp?.iconPNGBase64,
                    bundleID: runningApp?.bundleID,
                    size: 22,
                    fallbackFontSize: 14,
                    accentColor: palette.accent
                )
                Text(source.displayName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                AgentMonitorStatusChip(
                    text: health.status.displayName,
                    color: agentSourceStatusColor(health.status, palette: palette),
                    palette: palette
                )
                Button {
                    model.closeOverlay()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭来源详情")
            }

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), alignment: .topLeading),
                    GridItem(.flexible(), alignment: .topLeading),
                ],
                alignment: .leading,
                spacing: 8
            ) {
                AgentMonitorMetadataItem(label: "来源健康", value: health.status.displayName)
                AgentMonitorMetadataItem(label: "适配器版本", value: health.hostVersion)
                AgentMonitorMetadataItem(label: "可信度", value: health.confidence.displayName)
                AgentMonitorMetadataItem(
                    label: "最近报告",
                    value: AgentMonitorRelativeTime.string(from: health.observedAt, to: model.referenceTime)
                )
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("覆盖范围")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(health.coverage)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("健康说明")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(health.detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("来源详情只描述健康与覆盖范围，不读取提示词、回复、代码、命令、终端输出、路径或原始日志。")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("关闭") {
                    model.closeOverlay()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityLabel("关闭来源健康详情")
            }
        }
        .padding(16)
        .frame(maxWidth: 420)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(palette.elevatedFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(palette.strongBorder, lineWidth: palette.borderWidth + 0.5)
        )
        .shadow(color: Color.black.opacity(0.26), radius: 18, y: 8)
        .accessibilityElement(children: .contain)
    }
}
