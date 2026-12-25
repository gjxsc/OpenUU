import AppKit
import SwiftUI

/// Native opaque surface host for `AgentMonitorPanel`.
///
/// Renders a clean, crisp native white background in Light mode (and native
/// dark window background in Dark mode) with continuous rounded corners and
/// zero glass/blur backdrop distortion.
@MainActor
final class AgentMonitorPanelGlassHostView: NSView {
    private let hostedContentView: NSView

    init(frame frameRect: NSRect, contentView: NSView) {
        self.hostedContentView = contentView
        super.init(frame: frameRect)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.cornerRadius = AgentMonitorPanelLayout.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        hostedContentView.wantsLayer = true
        hostedContentView.autoresizingMask = [.width, .height]
        hostedContentView.frame = bounds
        hostedContentView.layer?.cornerRadius = AgentMonitorPanelLayout.cornerRadius
        hostedContentView.layer?.cornerCurve = .continuous
        hostedContentView.layer?.masksToBounds = true
        addSubview(hostedContentView)

        updateAppearance(
            reduceTransparency: false,
            increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
            isLocked: false
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override func layout() {
        super.layout()
        hostedContentView.frame = bounds
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applySurfaceColors()
    }

    func updateAppearance(
        reduceTransparency: Bool,
        increaseContrast: Bool,
        isLocked: Bool
    ) {
        applySurfaceColors()
        window?.invalidateShadow()
    }

    private func applySurfaceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let bgColor = isDark ? NSColor.windowBackgroundColor : NSColor.white
            layer?.backgroundColor = bgColor.cgColor
            hostedContentView.layer?.backgroundColor = bgColor.cgColor
        }
    }
}

/// Clean opaque native panel surface (white in Light mode, native dark window
/// background in Dark mode).
struct AgentMonitorGlassSurface<Content: View>: View {
    let reduceTransparency: Bool
    let increaseContrast: Bool
    let isLocked: Bool
    let hostedInWindowGlass: Bool
    private let content: Content

    init(
        reduceTransparency: Bool,
        increaseContrast: Bool,
        isLocked: Bool,
        hostedInWindowGlass: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.reduceTransparency = reduceTransparency
        self.increaseContrast = increaseContrast
        self.isLocked = isLocked
        self.hostedInWindowGlass = hostedInWindowGlass
        self.content = content()
    }

    private var surfaceBackground: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor.windowBackgroundColor
                : NSColor.white
        })
    }

    private var outerBorderColor: Color {
        if increaseContrast {
            return Color(nsColor: .labelColor).opacity(0.45)
        }
        return Color(nsColor: .separatorColor).opacity(0.65)
    }

    var body: some View {
        ZStack {
            surfaceBackground
                .ignoresSafeArea()
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            RoundedRectangle(
                cornerRadius: AgentMonitorPanelLayout.cornerRadius,
                style: .continuous
            )
            .strokeBorder(outerBorderColor, lineWidth: increaseContrast ? 1.5 : 1.0)
            .allowsHitTesting(false)
        }
    }
}

/// Lightweight control grouping wrapper (no glass container needed for opaque
/// native surfaces).
struct AgentMonitorGlassControlGroup<Content: View>: View {
    let spacing: CGFloat
    let reduceTransparency: Bool
    private let content: Content

    init(
        spacing: CGFloat = 8,
        reduceTransparency: Bool,
        @ViewBuilder content: () -> Content
    ) {
        self.spacing = spacing
        self.reduceTransparency = reduceTransparency
        self.content = content()
    }

    var body: some View {
        content
    }
}

extension View {
    @ViewBuilder
    func agentLiquidGlassCapsule(
        palette: AgentMonitorSurfacePalette,
        interactive: Bool = true,
        tint: Color? = nil,
        fallbackFill: Color? = nil,
        fallbackBorder: Color? = nil
    ) -> some View {
        self
            .background(
                Capsule()
                    .fill(fallbackFill ?? palette.cardFill)
            )
            .overlay(
                Capsule()
                    .stroke(fallbackBorder ?? palette.border, lineWidth: palette.borderWidth)
            )
    }

    @ViewBuilder
    func agentLiquidGlassRoundedRect(
        cornerRadius: CGFloat,
        palette: AgentMonitorSurfacePalette,
        interactive: Bool = true,
        tint: Color? = nil,
        fallbackFill: Color? = nil,
        fallbackBorder: Color? = nil
    ) -> some View {
        self
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fallbackFill ?? palette.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(fallbackBorder ?? palette.border, lineWidth: palette.borderWidth)
            )
    }

    @ViewBuilder
    func agentLiquidGlassButtonStyle(
        prominent: Bool = false,
        palette: AgentMonitorSurfacePalette
    ) -> some View {
        if prominent {
            self.buttonStyle(.borderedProminent)
        } else {
            self.buttonStyle(.bordered)
        }
    }
}

/// Clean opaque semantic surface palette on a native white panel background
/// (automatically adapting to native dark window surfaces in Dark mode).
struct AgentMonitorSurfacePalette {
    let reduceTransparency: Bool
    let increaseContrast: Bool

    var accent: Color {
        Color(nsColor: .controlAccentColor)
    }

    var isLiquidGlassActive: Bool {
        false
    }

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    var glassTintOpacity: Double {
        0.0
    }

    var cardFill: Color {
        Self.adaptive(
            light: NSColor(calibratedRed: 0.973, green: 0.980, blue: 0.988, alpha: 1.0), // #F8FAFC
            dark: NSColor(white: 0.16, alpha: 1.0)
        )
    }

    var elevatedFill: Color {
        Self.adaptive(
            light: NSColor.white,
            dark: NSColor(white: 0.19, alpha: 1.0)
        )
    }

    var subtleFill: Color {
        Self.adaptive(
            light: NSColor(calibratedRed: 0.945, green: 0.961, blue: 0.976, alpha: 1.0), // #F1F5F9
            dark: NSColor(white: 0.21, alpha: 1.0)
        )
    }

    var selectedFill: Color {
        accent.opacity(increaseContrast ? 0.24 : 0.12)
    }

    var border: Color {
        if increaseContrast {
            return Color(nsColor: .labelColor).opacity(0.45)
        }
        return Self.adaptive(
            light: NSColor(calibratedRed: 0.886, green: 0.910, blue: 0.941, alpha: 1.0), // #E2E8F0
            dark: NSColor(white: 0.28, alpha: 1.0)
        )
    }

    var strongBorder: Color {
        if increaseContrast {
            return Color(nsColor: .labelColor).opacity(0.65)
        }
        return Self.adaptive(
            light: NSColor(calibratedRed: 0.796, green: 0.835, blue: 0.882, alpha: 1.0), // #CBD5E1
            dark: NSColor(white: 0.36, alpha: 1.0)
        )
    }

    var divider: Color {
        border
    }

    var specularBorderGradient: LinearGradient {
        LinearGradient(
            colors: [border, border],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    var borderWidth: CGFloat {
        increaseContrast ? 1.5 : 1.0
    }

    var overlayDim: Color {
        Color.black.opacity(increaseContrast ? 0.56 : 0.32)
    }

    var statusNeutral: Color {
        Color(nsColor: .secondaryLabelColor)
    }

    var statusInfo: Color {
        Color(nsColor: .systemBlue)
    }

    var statusSuccess: Color {
        Color(nsColor: .systemGreen)
    }

    var statusAttention: Color {
        Color(nsColor: .systemOrange)
    }

    var statusCritical: Color {
        Color(nsColor: .systemRed)
    }
}
