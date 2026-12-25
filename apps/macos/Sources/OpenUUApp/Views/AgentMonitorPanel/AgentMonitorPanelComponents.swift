import AppKit
import SwiftUI

@MainActor
enum AgentMonitorAppIconResolver {
    private static var decodedRemoteCache: [String: NSImage] = [:]
    private static var localBundleCache: [AgentMonitorSource: NSImage?] = [:]
    private static var explicitBundleCache: [String: NSImage?] = [:]

    static func resolveIcon(
        for source: AgentMonitorSource,
        remoteIconBase64: String?,
        bundleID: String? = nil
    ) -> NSImage? {
        if let base64 = remoteIconBase64?.trimmingCharacters(in: .whitespacesAndNewlines),
           !base64.isEmpty {
            let cacheKey = "\(source.rawValue)|\(bundleID ?? "")|\(base64.count)|\(base64.prefix(24))|\(base64.suffix(24))"
            if let cached = decodedRemoteCache[cacheKey] {
                return cached
            }
            if let data = Data(base64Encoded: base64),
               let image = NSImage(data: data),
               image.size.width > 0,
               image.size.height > 0 {
                if decodedRemoteCache.count >= 64 {
                    decodedRemoteCache.removeAll(keepingCapacity: true)
                }
                decodedRemoteCache[cacheKey] = image
                return image
            }
        }

        if let trimmedBundle = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedBundle.isEmpty {
            if let cached = explicitBundleCache[trimmedBundle] {
                if let cached {
                    return cached
                }
            } else {
                let resolved: NSImage?
                if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: trimmedBundle) {
                    resolved = NSWorkspace.shared.icon(forFile: appURL.path)
                } else {
                    resolved = nil
                }
                if explicitBundleCache.count >= 64 {
                    explicitBundleCache.removeAll(keepingCapacity: true)
                }
                explicitBundleCache[trimmedBundle] = resolved
                if let resolved {
                    return resolved
                }
            }
        }

        if let cached = localBundleCache[source] {
            return cached
        }
        var found: NSImage?
        for candidate in AgentMonitorRunningAppClassifier.canonicalBundleIDs(for: source) {
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: candidate) {
                found = NSWorkspace.shared.icon(forFile: appURL.path)
                break
            }
        }
        localBundleCache[source] = found
        return found
    }
}

struct AgentMonitorSourceIconView: View {
    let source: AgentMonitorSource
    let iconPNGBase64: String?
    let bundleID: String?
    let size: CGFloat
    let fallbackFontSize: CGFloat
    let accentColor: Color

    init(
        source: AgentMonitorSource,
        iconPNGBase64: String? = nil,
        bundleID: String? = nil,
        size: CGFloat = 22,
        fallbackFontSize: CGFloat? = nil,
        accentColor: Color
    ) {
        self.source = source
        self.iconPNGBase64 = iconPNGBase64
        self.bundleID = bundleID
        self.size = size
        self.fallbackFontSize = fallbackFontSize ?? max(11, size * 0.58)
        self.accentColor = accentColor
    }

    var body: some View {
        if let nsImage = AgentMonitorAppIconResolver.resolveIcon(
            for: source,
            remoteIconBase64: iconPNGBase64,
            bundleID: bundleID
        ) {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .clipShape(
                    RoundedRectangle(
                        cornerRadius: max(4, size * 0.22),
                        style: .continuous
                    )
                )
                .accessibilityHidden(true)
        } else {
            Image(systemName: source.symbolName)
                .font(.system(size: fallbackFontSize, weight: .semibold))
                .foregroundStyle(accentColor)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

func withOptionalMotion(_ reduceMotion: Bool, _ action: () -> Void) {
    if reduceMotion {
        action()
    } else {
        withAnimation(.easeOut(duration: 0.16)) {
            action()
        }
    }
}

func agentPhaseColor(
    _ phase: AgentMonitorPhase,
    palette: AgentMonitorSurfacePalette
) -> Color {
    switch phase {
    case .waitingApproval, .waitingInput:
        return palette.statusAttention
    case .loaded, .running:
        return palette.statusInfo
    case .background:
        return palette.statusNeutral
    case .completed:
        return palette.statusSuccess
    case .failed:
        return palette.statusCritical
    case .cancelled, .limited, .stoppedUnconfirmed, .unknown:
        return palette.statusAttention
    }
}

func agentSourceStatusColor(
    _ status: AgentMonitorSourceHealthStatus,
    palette: AgentMonitorSurfacePalette
) -> Color {
    switch status {
    case .ok:
        return palette.statusSuccess
    case .degraded:
        return palette.statusAttention
    case .offline:
        return palette.statusCritical
    case .unsupported:
        return palette.statusNeutral
    case .unknown:
        return palette.statusNeutral
    }
}

func agentAuthorizationStateColor(
    _ state: AgentMonitorAuthorizationState,
    palette: AgentMonitorSurfacePalette
) -> Color {
    switch state {
    case .active:
        return palette.statusSuccess
    case .muted:
        return palette.statusInfo
    case .expired:
        return palette.statusAttention
    case .revoked:
        return palette.statusCritical
    }
}

func agentSyncStatusColor(
    _ status: AgentMonitorSyncStatus,
    palette: AgentMonitorSurfacePalette
) -> Color {
    switch status {
    case .synced:
        return palette.statusSuccess
    case .syncing:
        return palette.statusInfo
    case .idle:
        return palette.statusNeutral
    case .pausedUnavailable:
        return palette.statusAttention
    case .offline:
        return palette.statusCritical
    case .unauthorized:
        return palette.statusCritical
    }
}

func agentBannerColor(
    _ style: AgentMonitorPanelBanner.Style,
    palette: AgentMonitorSurfacePalette
) -> Color {
    switch style {
    case .info:
        return palette.statusInfo
    case .warning:
        return palette.statusAttention
    case .error:
        return palette.statusCritical
    }
}

func agentBannerSymbol(_ style: AgentMonitorPanelBanner.Style) -> String {
    switch style {
    case .info:
        return "info.circle.fill"
    case .warning:
        return "exclamationmark.triangle.fill"
    case .error:
        return "xmark.octagon.fill"
    }
}

func agentHighlightColor(
    _ highlight: AgentMonitorTaskHighlight,
    palette: AgentMonitorSurfacePalette
) -> Color {
    switch highlight {
    case .pending:
        return Color(nsColor: .systemYellow)
    case .running:
        return Color(nsColor: .systemGreen)
    case .ended:
        return Color(nsColor: .systemRed)
    }
}

struct AgentMonitorHighlightDots: View {
    let counts: AgentMonitorHighlightCounts
    let palette: AgentMonitorSurfacePalette

    var body: some View {
        if counts.hasAny {
            HStack(spacing: 5) {
                ForEach(
                    Array(counts.ordered.enumerated()),
                    id: \.element.highlight
                ) { _, item in
                    HStack(spacing: 2) {
                        Circle()
                            .fill(
                                agentHighlightColor(
                                    item.highlight,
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
                        if item.count > 1 {
                            Text("\(item.count)")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .accessibilityHidden(true)
        }
    }
}

extension View {
    func agentCard(
        palette: AgentMonitorSurfacePalette,
        cornerRadius: CGFloat = 11,
        elevated: Bool = false
    ) -> some View {
        self
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(elevated ? palette.elevatedFill : palette.cardFill)
            )
            .overlay(
                Group {
                    if palette.isLiquidGlassActive && !elevated && !palette.increaseContrast {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(
                                palette.specularBorderGradient,
                                lineWidth: palette.borderWidth
                            )
                    } else {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(
                                elevated ? palette.strongBorder : palette.border,
                                lineWidth: elevated ? palette.borderWidth + 0.5 : palette.borderWidth
                            )
                    }
                }
            )
    }
}

struct AgentMonitorStatusChip: View {
    let text: String
    let color: Color
    let palette: AgentMonitorSurfacePalette

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(
            Capsule()
                .fill(color.opacity(palette.increaseContrast ? 0.24 : 0.15))
        )
        .overlay(
            Capsule()
                .stroke(
                    color.opacity(palette.increaseContrast ? 0.78 : 0.45),
                    lineWidth: palette.borderWidth
                )
        )
        .accessibilityElement(children: .combine)
    }
}

enum AgentMonitorSummaryTone {
    case neutral
    case accent
    case attention
    case success
}

struct AgentMonitorSummaryPill: View {
    let icon: String
    let text: String
    let tone: AgentMonitorSummaryTone
    let palette: AgentMonitorSurfacePalette

    private var toneColor: Color {
        switch tone {
        case .neutral: return palette.statusNeutral
        case .accent: return palette.accent
        case .attention: return palette.statusAttention
        case .success: return palette.statusSuccess
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(toneColor)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .agentLiquidGlassCapsule(
            palette: palette,
            interactive: false,
            tint: tone == .attention
                ? toneColor.opacity(0.20)
                : (tone == .accent ? palette.accent.opacity(0.16) : nil),
            fallbackFill: palette.cardFill,
            fallbackBorder: tone == .attention ? toneColor.opacity(0.7) : palette.border
        )
        .accessibilityElement(children: .combine)
    }
}

/// Tracks whether the panel's most recent interaction came from the keyboard.
/// Pointer clicks may retain SwiftUI focus for accessibility and keyboard
/// continuity, but they should not leave a conspicuous focus rectangle behind.
@MainActor
final class AgentMonitorInputModality: ObservableObject {
    @Published private(set) var showsKeyboardFocus = false

    func prepareForPresentation() {
        setShowsKeyboardFocus(false)
    }

    func recordPointerInteraction() {
        setShowsKeyboardFocus(false)
    }

    func recordKeyDown(keyCode: UInt16) {
        // Only focus-navigation keys switch to keyboard focus visuals.
        // Escape, Return, and shortcuts must not make a pointer-focused
        // control sprout a blue ring after the click has already finished.
        switch keyCode {
        case 48, 123, 124, 125, 126:
            setShowsKeyboardFocus(true)
        default:
            break
        }
    }

    private func setShowsKeyboardFocus(_ value: Bool) {
        if showsKeyboardFocus != value {
            showsKeyboardFocus = value
        }
    }
}

private struct AgentMonitorShowsKeyboardFocusKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var agentMonitorShowsKeyboardFocus: Bool {
        get { self[AgentMonitorShowsKeyboardFocusKey.self] }
        set { self[AgentMonitorShowsKeyboardFocusKey.self] = newValue }
    }
}

struct AgentMonitorHeaderIconButton: View {
    let systemName: String
    let label: String
    let valueText: String?
    let isActive: Bool
    let palette: AgentMonitorSurfacePalette
    let action: () -> Void

    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    @Environment(\.agentMonitorShowsKeyboardFocus) private var showsKeyboardFocus

    private var showsFocusRing: Bool {
        showsKeyboardFocus && isFocused
    }

    var body: some View {
        if let valueText {
            buttonCore
                .accessibilityLabel(Text(label))
                .accessibilityValue(Text(valueText))
                .accessibilityAddTraits(isActive ? .isSelected : [])
        } else {
            buttonCore
                .accessibilityLabel(Text(label))
                .accessibilityAddTraits(isActive ? .isSelected : [])
        }
    }

    private var buttonCore: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isActive ? palette.accent : Color.primary)
                .frame(width: 28, height: 24)
                .agentLiquidGlassRoundedRect(
                    cornerRadius: 8,
                    palette: palette,
                    interactive: true,
                    tint: isActive ? palette.accent.opacity(0.22) : nil,
                    fallbackFill: isActive
                        ? palette.accent.opacity(0.16)
                        : (isHovered ? palette.subtleFill : Color.clear),
                    fallbackBorder: showsFocusRing ? palette.accent : palette.border
                )
                .overlay(
                    Group {
                        if showsFocusRing {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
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
    }
}

struct AgentMonitorDetailSectionHeader: View {
    let title: String
    let count: Int?
    let palette: AgentMonitorSurfacePalette

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.primary)
            if let count {
                Text("\(count)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(palette.subtleFill))
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

struct AgentMonitorMetadataItem: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 11))
                .foregroundStyle(.primary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(label)：\(value)"))
    }
}

struct AgentMonitorEmptyStateView: View {
    let icon: String
    let title: String
    let message: String
    let palette: AgentMonitorSurfacePalette

    var body: some View {
        VStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 24, weight: .regular))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .center)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(palette.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.specularBorderGradient, lineWidth: palette.borderWidth)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(title)。\(message)"))
    }
}

/// Opaque lock-screen shield. It replaces all task content in the SwiftUI
/// hierarchy so neither pixels nor VoiceOver elements leak behind it, while
/// the model keeps receiving background updates.
struct AgentMonitorPrivacyShieldView: View {
    let palette: AgentMonitorSurfacePalette

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()
            VStack(spacing: 12) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
                Text("屏幕已锁定")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("监控内容已隐藏。Agent 监控仍在后台按授权运行，解锁后恢复当前视图并重新核对待办。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
            .padding(24)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("屏幕已锁定，Agent 监控内容已隐藏，后台监控继续运行")
        }
        .allowsHitTesting(true)
    }
}
