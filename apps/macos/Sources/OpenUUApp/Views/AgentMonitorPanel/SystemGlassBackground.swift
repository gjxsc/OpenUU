import AppKit
import SwiftUI

/// Native AppKit window-level Liquid Glass container for `AgentMonitorPanel`.
///
/// On macOS 26+ (when Reduce Transparency is off and the screen is unlocked),
/// this embeds the panel's `NSHostingView` inside Apple's `NSGlassEffectView`
/// (`contentView = hostingView`) with `.clear` optical lensing, continuous
/// corner radius, and interactive glass response (macOS 27+) — never clipping
/// away the WindowServer optical refraction rim with `masksToBounds = true`.
///
/// Reduce Transparency, screen lock, and macOS < 26 cleanly fall back to
/// native `NSVisualEffectView` (`.behindWindow`) system material.
@MainActor
final class AgentMonitorPanelGlassHostView: NSView {
    private let hostedContentView: NSView
    private var glassViewStorage: NSView?
    private var visualEffectView: NSVisualEffectView?
    private var lastReduceTransparency: Bool?
    private var lastIncreaseContrast: Bool?
    private var lastIsLocked: Bool?

    init(frame frameRect: NSRect, contentView: NSView) {
        self.hostedContentView = contentView
        super.init(frame: frameRect)
        autoresizingMask = [.width, .height]
        updateAppearance(
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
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
        if let glass = glassViewStorage, glass.superview === self {
            glass.frame = bounds
            hostedContentView.frame = glass.bounds
        }
        if let vev = visualEffectView, vev.superview === self {
            vev.frame = bounds
            hostedContentView.frame = vev.bounds
        }
    }

    func updateAppearance(
        reduceTransparency: Bool,
        increaseContrast: Bool,
        isLocked: Bool
    ) {
        let stateUnchanged = lastReduceTransparency == reduceTransparency
            && lastIncreaseContrast == increaseContrast
            && lastIsLocked == isLocked
        if stateUnchanged && (glassViewStorage?.superview === self || visualEffectView?.superview === self) {
            return
        }
        lastReduceTransparency = reduceTransparency
        lastIncreaseContrast = increaseContrast
        lastIsLocked = isLocked

        let shouldUseNativeGlass: Bool
        if #available(macOS 26.0, *), !reduceTransparency, !isLocked {
            shouldUseNativeGlass = true
        } else {
            shouldUseNativeGlass = false
        }

        if shouldUseNativeGlass {
            if #available(macOS 26.0, *) {
                activateLiquidGlassHost(increaseContrast: increaseContrast)
            }
        } else {
            activateVisualEffectFallback(
                reduceTransparency: reduceTransparency,
                increaseContrast: increaseContrast,
                isLocked: isLocked
            )
        }
        needsLayout = true
        window?.invalidateShadow()
    }

    @available(macOS 26.0, *)
    private func activateLiquidGlassHost(increaseContrast: Bool) {
        if let vev = visualEffectView {
            if hostedContentView.superview === vev {
                hostedContentView.removeFromSuperview()
            }
            vev.removeFromSuperview()
        }

        let glassView: NSGlassEffectView
        if let existing = glassViewStorage as? NSGlassEffectView {
            glassView = existing
        } else {
            let created = NSGlassEffectView(frame: bounds)
            created.autoresizingMask = [.width, .height]
            glassViewStorage = created
            glassView = created
        }

        glassView.frame = bounds
        glassView.cornerRadius = AgentMonitorPanelLayout.cornerRadius
        // `.clear` delivers true macOS Tahoe optical lensing & perimeter
        // refraction rather than scaling into heavy frosted blur on a large
        // floating panel; Increase Contrast switches to `.regular` with a
        // subtle adaptive tint for higher legibility.
        glassView.style = increaseContrast ? .regular : .clear
        glassView.tintColor = increaseContrast
            ? NSColor.windowBackgroundColor.withAlphaComponent(0.28)
            : nil

        if glassView.superview !== self {
            addSubview(glassView)
        }

        hostedContentView.wantsLayer = true
        hostedContentView.layer?.backgroundColor = NSColor.clear.cgColor
        hostedContentView.layer?.isOpaque = false
        hostedContentView.layer?.cornerRadius = 0
        hostedContentView.layer?.masksToBounds = false
        hostedContentView.autoresizingMask = [.width, .height]
        hostedContentView.frame = glassView.bounds
        if glassView.contentView !== hostedContentView {
            hostedContentView.removeFromSuperview()
            glassView.contentView = hostedContentView
        }
    }

    private func activateVisualEffectFallback(
        reduceTransparency: Bool,
        increaseContrast: Bool,
        isLocked: Bool
    ) {
        if #available(macOS 26.0, *), let glassView = glassViewStorage as? NSGlassEffectView {
            if glassView.contentView === hostedContentView {
                glassView.contentView = nil
            }
            glassView.removeFromSuperview()
        }

        let vev: NSVisualEffectView
        if let existing = visualEffectView {
            vev = existing
        } else {
            let created = NSVisualEffectView(frame: bounds)
            created.autoresizingMask = [.width, .height]
            created.wantsLayer = true
            visualEffectView = created
            vev = created
        }

        vev.frame = bounds
        vev.blendingMode = .behindWindow
        vev.state = .active
        vev.layer?.cornerRadius = AgentMonitorPanelLayout.cornerRadius
        vev.layer?.cornerCurve = .continuous
        vev.layer?.masksToBounds = true
        if reduceTransparency || isLocked {
            vev.material = .windowBackground
            vev.isEmphasized = false
        } else {
            vev.material = .popover
            vev.isEmphasized = increaseContrast
        }

        if vev.superview !== self {
            addSubview(vev)
        }

        hostedContentView.wantsLayer = true
        hostedContentView.layer?.backgroundColor = NSColor.clear.cgColor
        hostedContentView.layer?.isOpaque = false
        hostedContentView.layer?.cornerRadius = AgentMonitorPanelLayout.cornerRadius
        hostedContentView.layer?.cornerCurve = .continuous
        hostedContentView.layer?.masksToBounds = true
        hostedContentView.autoresizingMask = [.width, .height]
        hostedContentView.frame = vev.bounds
        if hostedContentView.superview !== vev {
            hostedContentView.removeFromSuperview()
            vev.addSubview(hostedContentView)
        }
    }
}

/// Native system glass surface for the Agent Monitor panel.
///
/// When hosted inside `AgentMonitorPanelGlassHostView` (`hostedInWindowGlass: true`),
/// the AppKit window container already provides `NSGlassEffectView` on macOS 26+
/// (and `NSVisualEffectView` on fallback paths), so this surface adds only the
/// delicate directional optical specular rim without double-blurring or slapping
/// an opaque fog layer on top of the refraction.
///
/// When used standalone (`hostedInWindowGlass: false`), it renders directly with
/// SwiftUI `.glassEffect(_:in:)` on macOS 26+ and `NSVisualEffectView` otherwise.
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

    var body: some View {
        if #available(macOS 26.0, *), !reduceTransparency, !isLocked {
            if hostedInWindowGlass {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay {
                        AgentMonitorLiquidGlassRim(
                            cornerRadius: AgentMonitorPanelLayout.cornerRadius,
                            increaseContrast: increaseContrast
                        )
                    }
            } else {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .glassEffect(
                        standaloneGlassStyle,
                        in: RoundedRectangle(
                            cornerRadius: AgentMonitorPanelLayout.cornerRadius,
                            style: .continuous
                        )
                    )
                    .overlay {
                        AgentMonitorLiquidGlassRim(
                            cornerRadius: AgentMonitorPanelLayout.cornerRadius,
                            increaseContrast: increaseContrast
                        )
                    }
            }
        } else if hostedInWindowGlass {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ZStack {
                AgentMonitorSystemGlassBackground(
                    reduceTransparency: reduceTransparency,
                    increaseContrast: increaseContrast,
                    isLocked: isLocked
                )
                .ignoresSafeArea()

                content
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @available(macOS 26.0, *)
    private var standaloneGlassStyle: Glass {
        if increaseContrast {
            return .regular
                .tint(Color(nsColor: .windowBackgroundColor).opacity(0.28))
                .interactive()
        }
        return .clear.interactive()
    }
}

/// Subtle neutral optical Fresnel edge rim that accentuates the curved glass
/// lip of `NSGlassEffectView` (top-leading specular light catch + subtle
/// bottom-trailing bounce reflection) without introducing any opaque fill or
/// artificial color tint.
struct AgentMonitorLiquidGlassRim: View {
    let cornerRadius: CGFloat
    let increaseContrast: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let topHighlight = colorScheme == .dark ? (increaseContrast ? 0.52 : 0.42) : (increaseContrast ? 0.85 : 0.78)
        let midHighlight = colorScheme == .dark ? 0.08 : 0.16
        let bottomBounce = colorScheme == .dark ? (increaseContrast ? 0.30 : 0.20) : (increaseContrast ? 0.48 : 0.34)
        let outerHairline = colorScheme == .dark ? 0.16 : 0.10

        ZStack {
            shape
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(topHighlight),
                            Color.white.opacity(midHighlight),
                            Color.clear,
                            Color.white.opacity(bottomBounce),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: increaseContrast ? 1.5 : 1.0
                )

            shape
                .inset(by: 0.75)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.16 : 0.35),
                            Color.clear,
                            Color.black.opacity(outerHairline),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Real macOS `NSVisualEffectView` material used as the pre-macOS 26 and
/// Reduce Transparency fallback for the Agent Monitor panel.
struct AgentMonitorSystemGlassBackground: NSViewRepresentable {
    let reduceTransparency: Bool
    let increaseContrast: Bool
    let isLocked: Bool

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.autoresizingMask = [.width, .height]
        view.wantsLayer = true
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: NSVisualEffectView) {
        view.blendingMode = .behindWindow
        view.state = .active
        if reduceTransparency || isLocked {
            view.material = .windowBackground
            view.isEmphasized = false
        } else {
            view.material = .popover
            view.isEmphasized = increaseContrast
        }
    }
}

/// Groups sibling interactive Liquid Glass controls in Apple's native
/// `GlassEffectContainer` on macOS 26+ so their specular lighting harmonizes.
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
        if #available(macOS 26.0, *), !reduceTransparency {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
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
        if #available(macOS 26.0, *), !palette.reduceTransparency {
            let base: Glass = palette.increaseContrast ? .regular : .regular
            let tinted = tint.map { base.tint($0) } ?? base
            let configured = interactive ? tinted.interactive() : tinted
            self.glassEffect(configured, in: Capsule())
        } else {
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
        if #available(macOS 26.0, *), !palette.reduceTransparency {
            let base: Glass = .regular
            let tinted = tint.map { base.tint($0) } ?? base
            let configured = interactive ? tinted.interactive() : tinted
            self.glassEffect(
                configured,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
        } else {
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
    }

    @ViewBuilder
    func agentLiquidGlassButtonStyle(
        prominent: Bool = false,
        palette: AgentMonitorSurfacePalette
    ) -> some View {
        if #available(macOS 26.0, *), !palette.reduceTransparency {
            if prominent {
                self.buttonStyle(.glassProminent)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent)
            } else {
                self.buttonStyle(.bordered)
            }
        }
    }
}

/// Restrained semantic surface palette derived from AppKit's system colors and
/// adaptive translucent Liquid Glass surfaces. Intentionally avoids custom
/// brand gradients or opaque blue fills.
struct AgentMonitorSurfacePalette {
    let reduceTransparency: Bool
    let increaseContrast: Bool

    var accent: Color {
        Color(nsColor: .controlAccentColor)
    }

    var isLiquidGlassActive: Bool {
        if #available(macOS 26.0, *), !reduceTransparency {
            return true
        }
        return false
    }

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    /// Adaptive backdrop tint layered only on pre-macOS 26 / Reduce Transparency
    /// fallback paths. On active macOS 26+ Liquid Glass this stays 0 so the
    /// native `NSGlassEffectView` refraction is never flattened by a foggy wash.
    var glassTintOpacity: Double {
        if reduceTransparency {
            return 0.965
        }
        if isLiquidGlassActive {
            return 0.0
        }
        return increaseContrast ? 0.46 : 0.24
    }

    var cardFill: Color {
        if reduceTransparency {
            return Color(nsColor: .controlBackgroundColor).opacity(0.99)
        }
        if isLiquidGlassActive {
            if increaseContrast {
                return Self.adaptive(
                    light: NSColor.white.withAlphaComponent(0.76),
                    dark: NSColor(white: 0.14, alpha: 0.78)
                )
            }
            return Self.adaptive(
                light: NSColor.white.withAlphaComponent(0.44),
                dark: NSColor(white: 0.10, alpha: 0.34)
            )
        }
        return Color(nsColor: .controlBackgroundColor)
            .opacity(increaseContrast ? 0.90 : 0.64)
    }

    var elevatedFill: Color {
        if reduceTransparency {
            return Color(nsColor: .windowBackgroundColor).opacity(1.0)
        }
        if isLiquidGlassActive {
            if increaseContrast {
                return Self.adaptive(
                    light: NSColor.white.withAlphaComponent(0.90),
                    dark: NSColor(white: 0.14, alpha: 0.90)
                )
            }
            return Self.adaptive(
                light: NSColor.white.withAlphaComponent(0.76),
                dark: NSColor(white: 0.13, alpha: 0.72)
            )
        }
        return Color(nsColor: .windowBackgroundColor)
            .opacity(increaseContrast ? 0.92 : 0.80)
    }

    var subtleFill: Color {
        if reduceTransparency {
            return Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
                .opacity(increaseContrast ? 0.82 : 0.60)
        }
        if isLiquidGlassActive {
            return Self.adaptive(
                light: NSColor.white.withAlphaComponent(increaseContrast ? 0.58 : 0.28),
                dark: NSColor.white.withAlphaComponent(increaseContrast ? 0.20 : 0.09)
            )
        }
        return Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
            .opacity(increaseContrast ? 0.68 : 0.42)
    }

    var selectedFill: Color {
        accent.opacity(increaseContrast ? 0.28 : 0.18)
    }

    var border: Color {
        if increaseContrast {
            return Color(nsColor: .labelColor).opacity(0.42)
        }
        if isLiquidGlassActive {
            return Self.adaptive(
                light: NSColor.white.withAlphaComponent(0.58),
                dark: NSColor.white.withAlphaComponent(0.18)
            )
        }
        return Color(nsColor: .separatorColor).opacity(0.78)
    }

    var strongBorder: Color {
        if increaseContrast {
            return Color(nsColor: .labelColor).opacity(0.65)
        }
        if isLiquidGlassActive {
            return Self.adaptive(
                light: NSColor.white.withAlphaComponent(0.78),
                dark: NSColor.white.withAlphaComponent(0.30)
            )
        }
        return Color(nsColor: .separatorColor).opacity(0.95)
    }

    var divider: Color {
        if increaseContrast || reduceTransparency || !isLiquidGlassActive {
            return border
        }
        return Self.adaptive(
            light: NSColor.black.withAlphaComponent(0.09),
            dark: NSColor.white.withAlphaComponent(0.14)
        )
    }

    var specularBorderGradient: LinearGradient {
        if isLiquidGlassActive && !increaseContrast {
            return LinearGradient(
                colors: [
                    Self.adaptive(
                        light: NSColor.white.withAlphaComponent(0.76),
                        dark: NSColor.white.withAlphaComponent(0.28)
                    ),
                    Self.adaptive(
                        light: NSColor.white.withAlphaComponent(0.22),
                        dark: NSColor.white.withAlphaComponent(0.07)
                    ),
                    Self.adaptive(
                        light: NSColor.white.withAlphaComponent(0.42),
                        dark: NSColor.white.withAlphaComponent(0.15)
                    ),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        return LinearGradient(
            colors: [border, border],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    var borderWidth: CGFloat {
        increaseContrast ? 1.5 : 1.0
    }

    var overlayDim: Color {
        Color.black.opacity(increaseContrast ? 0.56 : 0.30)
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
