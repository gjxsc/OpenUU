import AppKit
import SwiftUI

struct AgentMonitorPanelRootView: View {
    @ObservedObject var model: AgentMonitorPanelModel
    @ObservedObject var inputModality: AgentMonitorInputModality
    var onOpenOpenUU: () -> Void
    var onRequestDismiss: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var increaseContrast: Bool {
        colorSchemeContrast == .increased
    }

    private var palette: AgentMonitorSurfacePalette {
        AgentMonitorSurfacePalette(
            reduceTransparency: reduceTransparency,
            increaseContrast: increaseContrast
        )
    }

    var body: some View {
        ZStack {
            if model.isScreenLocked {
                AgentMonitorPrivacyShieldView(palette: palette)
            } else {
                AgentMonitorGlassSurface(
                    reduceTransparency: reduceTransparency,
                    increaseContrast: increaseContrast,
                    isLocked: model.isScreenLocked
                ) {
                    ZStack {
                        if palette.glassTintOpacity > 0 {
                            Color(nsColor: .windowBackgroundColor)
                                .opacity(palette.glassTintOpacity)
                                .ignoresSafeArea()
                        }

                        AgentMonitorMainContentView(
                            model: model,
                            palette: palette,
                            reduceMotion: reduceMotion,
                            onOpenOpenUU: onOpenOpenUU
                        )
                        .disabled(model.isInteractionBusy)
                        .accessibilityHidden(model.isInteractionBusy)
                        .opacity(model.isInteractionBusy ? 0.88 : 1)

                        if model.isInteractionBusy {
                            AgentMonitorChildOverlayHost(
                                model: model,
                                palette: palette,
                                reduceMotion: reduceMotion
                            )
                        }
                    }
                }
            }
        }
        .background(Color.clear)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(
            RoundedRectangle(
                cornerRadius: AgentMonitorPanelLayout.cornerRadius,
                style: .continuous
            )
        )
        .environment(\.agentMonitorShowsKeyboardFocus, inputModality.showsKeyboardFocus)
        .focusEffectDisabled(!inputModality.showsKeyboardFocus)
        .onExitCommand {
            if !model.handleEscape() {
                onRequestDismiss()
            }
        }
        .accessibilityElement(children: .contain)
    }
}

struct AgentMonitorMainContentView: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette
    let reduceMotion: Bool
    let onOpenOpenUU: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            AgentMonitorHeaderView(
                model: model,
                palette: palette,
                onOpenOpenUU: onOpenOpenUU
            )

            Divider()
                .overlay(palette.divider)

            AgentMonitorSectionPicker(model: model, palette: palette)

            Group {
                switch model.selectedSection {
                case .tasks:
                    AgentMonitorTasksSection(
                        model: model,
                        palette: palette,
                        reduceMotion: reduceMotion
                    )
                case .notes:
                    AgentMonitorNotesSection(
                        model: model,
                        palette: palette,
                        reduceMotion: reduceMotion
                    )
                case .sources:
                    AgentMonitorSourcesSection(
                        model: model,
                        palette: palette,
                        reduceMotion: reduceMotion
                    )
                case .authorizations:
                    AgentMonitorAuthorizationsSection(
                        model: model,
                        palette: palette,
                        reduceMotion: reduceMotion
                    )
                case .connection:
                    AgentMonitorConnectionSection(
                        model: model,
                        palette: palette,
                        reduceMotion: reduceMotion
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

struct AgentMonitorHeaderView: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette
    let onOpenOpenUU: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Image(systemName: "eye.circle.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Agent 监控")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("只读任务状态投影")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 8)

                AgentMonitorGlassControlGroup(
                    spacing: 6,
                    reduceTransparency: palette.reduceTransparency
                ) {
                    HStack(spacing: 6) {
                        AgentMonitorHeaderIconButton(
                            systemName: model.isAllMuted ? "speaker.slash.fill" : "speaker.wave.2",
                            label: model.isAllMuted ? "取消静音所有通知" : "静音所有通知",
                            valueText: model.isAllMuted ? "已静音" : "未静音",
                            isActive: model.isAllMuted,
                            palette: palette
                        ) {
                            withOptionalMotion(reduceMotion) {
                                model.toggleAllMuted()
                            }
                        }
                        .help("静音本地提醒；不影响采集、待处理计数和未读")

                        AgentMonitorHeaderIconButton(
                            systemName: "gearshape",
                            label: "监控面板设置",
                            valueText: nil,
                            isActive: model.activeOverlay == .settings,
                            palette: palette
                        ) {
                            withOptionalMotion(reduceMotion) {
                                model.openOverlay(.settings)
                            }
                        }
                        .help("监控面板设置")

                        Button(action: onOpenOpenUU) {
                            Label("打开 OpenUU", systemImage: "arrow.up.forward.app")
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                        }
                        .agentLiquidGlassButtonStyle(prominent: false, palette: palette)
                        .controlSize(.small)
                        .fixedSize()
                        .accessibilityLabel("打开 OpenUU 主窗口")
                        .accessibilityHint("调用原 OpenUU 主窗口入口，不改变 Dock 偏好")
                        .help("打开原 OpenUU 主窗口")
                    }
                }
            }
            .frame(height: 34)

            AgentMonitorGlassControlGroup(
                spacing: 8,
                reduceTransparency: palette.reduceTransparency
            ) {
                HStack(spacing: 8) {
                    AgentMonitorSummaryPill(
                        icon: "desktopcomputer",
                        text: "\(model.onlineDeviceCount) 台设备在线",
                        tone: .neutral,
                        palette: palette
                    )
                    .monospacedDigit()
                    .accessibilityLabel("\(model.onlineDeviceCount) 台设备在线")

                    AgentMonitorSummaryPill(
                        icon: "bell.badge",
                        text: "\(model.actionableCount) 项待处理",
                        tone: model.actionableCount > 0 ? .attention : .neutral,
                        palette: palette
                    )
                    .monospacedDigit()
                    .accessibilityLabel("\(model.actionableCount) 项待处理，仅统计待批准或待回复")

                    if model.unreadCount > 0 {
                        AgentMonitorSummaryPill(
                            icon: "envelope.badge",
                            text: "\(model.unreadCount) 条未读",
                            tone: .accent,
                            palette: palette
                        )
                        .monospacedDigit()
                        .accessibilityLabel("\(model.unreadCount) 条未读")

                        Button("全部已读") {
                            model.markAllTasksRead()
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .fixedSize()
                        .accessibilityLabel("将所有未读任务标为已读")
                    }

                    Spacer(minLength: 0)
                }
                .frame(height: 24)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }
}

struct AgentMonitorSectionPicker: View {
    @ObservedObject var model: AgentMonitorPanelModel
    let palette: AgentMonitorSurfacePalette

    @Namespace private var sectionSelectionNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selection: Binding<AgentMonitorPanelSection> {
        Binding(
            get: { model.selectedSection },
            set: { model.selectSection($0) }
        )
    }

    private func label(for section: AgentMonitorPanelSection) -> String {
        switch section {
        case .tasks:
            return "任务 \(model.snapshot.tasks.count)"
        case .notes:
            return model.activeNoteCount > 0 ? "记事本 \(model.activeNoteCount)" : "记事本"
        default:
            return section.displayName
        }
    }

    var body: some View {
        if #available(macOS 26.0, *), palette.isLiquidGlassActive {
            GlassEffectContainer(spacing: 4) {
                HStack(spacing: 3) {
                    ForEach(AgentMonitorPanelSection.allCases) { section in
                        let isSelected = model.selectedSection == section
                        Button {
                            withOptionalMotion(reduceMotion) {
                                model.selectSection(section)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: section.symbolName)
                                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                Text(label(for: section))
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 26)
                            .padding(.horizontal, 6)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(Color.clear)
                                        .glassEffect(.regular.interactive(), in: Capsule())
                                        .matchedGeometryEffect(
                                            id: "agent-monitor-section-pill",
                                            in: sectionSelectionNamespace
                                        )
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity)
                        .contentShape(Capsule())
                        .accessibilityLabel(Text(section.displayName))
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(3)
                .frame(height: 32)
                .background(
                    Capsule()
                        .fill(palette.subtleFill)
                )
                .overlay(
                    Capsule()
                        .strokeBorder(palette.specularBorderGradient, lineWidth: palette.borderWidth)
                )
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("面板区域")
            .accessibilityValue(Text(model.selectedSection.displayName))
        } else {
            Picker("面板区域", selection: selection) {
                ForEach(AgentMonitorPanelSection.allCases) { section in
                    Label(label(for: section), systemImage: section.symbolName)
                        .tag(section)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(height: 28)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .accessibilityLabel("面板区域")
            .accessibilityValue(Text(model.selectedSection.displayName))
        }
    }
}

struct AgentMonitorBannerView: View {
    let banner: AgentMonitorPanelBanner
    let palette: AgentMonitorSurfacePalette
    let onDismiss: () -> Void

    private var color: Color {
        agentBannerColor(banner.style, palette: palette)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: agentBannerSymbol(banner.style))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text(banner.message)
                .font(.system(size: 11.5))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(palette.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(color.opacity(palette.increaseContrast ? 0.85 : 0.55), lineWidth: palette.borderWidth)
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
    }
}
