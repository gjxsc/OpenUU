import AppKit
import SwiftUI

/// Native system glass surface for the Agent Monitor panel.
///
/// On macOS 26 and later the whole panel is rendered with Apple's Liquid Glass
/// (`glassEffect(_:in:)`), which samples the desktop and windows behind this
/// transparent borderless panel and draws the system refraction, specular edge
/// and interactive response. Never a static image, custom gradient or opaque
/// blue fill.
///
/// Reduce Transparency, screen lock and older macOS releases fall back to
/// real `NSVisualEffectView` (`.behindWindow`) system material; the lock-screen
/// shield replaces all panel content with an opaque window background.
struct AgentMonitorGlassSurface<Content: View>: View {
    let reduceTransparency: Bool
    let increaseContrast: Bool
    let isLocked: Bool
    private let content: Content

    init(
        reduceTransparency: Bool,
        increaseContrast: Bool,
        isLocked: Bool,
        @ViewBuilder content: () -> Content
    ) {
        self.reduceTransparency = reduceTransparency
        self.increaseContrast = increaseContrast
        self.isLocked = isLocked
        self.content = content()
    }

    var body: some View {
        if #available(macOS 26.0, *), !reduceTransparency, !isLocked {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .glassEffect(
                    glassStyle,
                    in: RoundedRectangle(
                        cornerRadius: AgentMonitorPanelLayout.cornerRadius,
                        style: .continuous
                    )
                )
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
    private var glassStyle: Glass {
        if increaseContrast {
            return .regular
                .tint(Color(nsColor: .windowBackgroundColor).opacity(0.28))
                .interactive()
        }
        return .regular.interactive()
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

/// Restrained semantic surface palette derived from AppKit's system colors.
/// It intentionally avoids custom brand gradients or opaque blue fills.
struct AgentMonitorSurfacePalette {
    let reduceTransparency: Bool
    let increaseContrast: Bool

    var accent: Color {
        Color(nsColor: .controlAccentColor)
    }

    private var supportsLiquidGlass: Bool {
        if #available(macOS 26.0, *) {
            return true
        }
        return false
    }

    /// Subtle adaptive tint layered above the system glass. It keeps text
    /// legible without masking the desktop/window refraction behind the panel.
    var glassTintOpacity: Double {
        if reduceTransparency {
            return 0.965
        }
        if supportsLiquidGlass {
            return increaseContrast ? 0.24 : 0.07
        }
        return increaseContrast ? 0.46 : 0.24
    }

    var cardFill: Color {
        if reduceTransparency {
            return Color(nsColor: .controlBackgroundColor).opacity(0.99)
        }
        if supportsLiquidGlass {
            return Color(nsColor: .controlBackgroundColor)
                .opacity(increaseContrast ? 0.70 : 0.42)
        }
        return Color(nsColor: .controlBackgroundColor)
            .opacity(increaseContrast ? 0.90 : 0.64)
    }

    var elevatedFill: Color {
        if reduceTransparency {
            return Color(nsColor: .windowBackgroundColor).opacity(1.0)
        }
        if supportsLiquidGlass {
            return Color(nsColor: .windowBackgroundColor)
                .opacity(increaseContrast ? 0.84 : 0.68)
        }
        return Color(nsColor: .windowBackgroundColor)
            .opacity(increaseContrast ? 0.92 : 0.80)
    }

    var subtleFill: Color {
        Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
            .opacity(increaseContrast ? 0.68 : 0.42)
    }

    var selectedFill: Color {
        accent.opacity(increaseContrast ? 0.26 : 0.16)
    }

    var border: Color {
        if increaseContrast {
            return Color(nsColor: .labelColor).opacity(0.42)
        }
        return Color(nsColor: .separatorColor).opacity(0.78)
    }

    var strongBorder: Color {
        increaseContrast
            ? Color(nsColor: .labelColor).opacity(0.65)
            : Color(nsColor: .separatorColor).opacity(0.95)
    }

    var borderWidth: CGFloat {
        increaseContrast ? 1.5 : 1.0
    }

    var overlayDim: Color {
        Color.black.opacity(increaseContrast ? 0.56 : 0.34)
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
