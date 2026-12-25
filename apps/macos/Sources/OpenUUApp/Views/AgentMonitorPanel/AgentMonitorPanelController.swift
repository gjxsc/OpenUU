import AppKit
import Combine
import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI

enum AgentMonitorPanelDismissReason: Equatable {
    case reclick
    case escape
    case outsideClick
    case outsideApplication
    case statusMenu
    case openWorkspace
    case remoteWindowOpened
    case monitoringDisabled
    case statusItemRemoved
}

/// Borderless nonactivating panel: it can receive keyboard input without
/// activating the app or disturbing Dock/activation policy, and it never
/// counts as an OpenUU user window.
@MainActor
final class AgentMonitorPanel: NSPanel {
    var onEscapeRequest: (() -> Void)?
    var lockedPanelSize: CGSize?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscapeRequest?()
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        if let locked = lockedPanelSize,
           abs(frameRect.width - locked.width) > 0.5 || abs(frameRect.height - locked.height) > 0.5 {
            super.setFrame(NSRect(origin: frameRect.origin, size: locked), display: flag)
            return
        }
        super.setFrame(frameRect, display: flag)
    }
}

@MainActor
final class AgentMonitorPanelController: NSObject {
    let model: AgentMonitorPanelModel
    private let inputModality = AgentMonitorInputModality()

    private(set) var panel: AgentMonitorPanel?
    private var glassHostView: AgentMonitorPanelGlassHostView?
    private var hostingView: NSHostingView<AgentMonitorPanelRootView>?
    private var panelStateCancellable: AnyCancellable?
    private var localEventMonitor: Any?
    private var globalEventMonitor: Any?
    private var clockTimer: Timer?
    private var workspaceObserversInstalled = false
    private var screenParametersObserverInstalled = false
    private weak var statusButtonWindow: NSWindow?
    private var lastAnchorRect: CGRect?

    var anchorRectProvider: (() -> CGRect?)?
    var onOpenOriginalWorkspace: (() -> Void)?
    var onVisibilityChanged: ((Bool) -> Void)?

    init(model: AgentMonitorPanelModel) {
        self.model = model
        super.init()
    }

    var isVisible: Bool {
        panel?.isVisible == true
    }

    // MARK: - Monitoring Lifecycle

    /// Starts only the lightweight UI clock and privacy/workspace observers for
    /// an enabled Agent Monitor. Disabled monitoring never calls this, so no
    /// timers or background observers exist in the upstream-equivalent state.
    func startMonitoring() {
        startMonitoringClock()
        installWorkspaceAndPrivacyObserversIfNeeded()
        model.setScreenLocked(currentScreenIsLocked(), now: Date())
    }

    func stopMonitoring() {
        stopMonitoringClock()
        removeWorkspaceAndPrivacyObservers()
        removeLocalEventMonitor()
        removeGlobalEventMonitor()
        if isVisible {
            dismiss(reason: .monitoringDisabled)
        }
    }

    private func startMonitoringClock() {
        guard clockTimer == nil else { return }
        let timer = Timer(
            timeInterval: 15,
            target: self,
            selector: #selector(handleClockTick),
            userInfo: nil,
            repeats: true
        )
        RunLoop.main.add(timer, forMode: .common)
        clockTimer = timer
    }

    private func stopMonitoringClock() {
        clockTimer?.invalidate()
        clockTimer = nil
    }

    @objc private func handleClockTick() {
        model.tick(now: Date())
    }

    // MARK: - Presentation

    func toggle(anchorRectOnScreen: CGRect?, statusButtonWindow: NSWindow? = nil) {
        if isVisible {
            requestDismiss(reason: .reclick)
        } else {
            present(anchorRectOnScreen: anchorRectOnScreen, statusButtonWindow: statusButtonWindow)
        }
    }

    func present(anchorRectOnScreen: CGRect?, statusButtonWindow: NSWindow? = nil) {
        let panel = ensurePanel()
        if let statusButtonWindow {
            self.statusButtonWindow = statusButtonWindow
        }
        lastAnchorRect = anchorRectOnScreen
        inputModality.prepareForPresentation()
        reposition(panel: panel, anchorRectOnScreen: anchorRectOnScreen)

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.animationBehavior = reduceMotion ? .none : .utilityWindow

        model.handlePanelBecameVisible()
        syncGlassHostAppearance()
        installLocalEventMonitorIfNeeded()
        installGlobalEventMonitorIfNeeded()
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.invalidateShadow()
        onVisibilityChanged?(true)
    }

    func requestDismiss(reason: AgentMonitorPanelDismissReason, allowBusy: Bool = false) {
        guard isVisible else { return }
        if !allowBusy {
            if hasMarkedText() {
                return
            }
            if !model.canDismissPanel {
                return
            }
        }
        dismiss(reason: reason)
    }

    func dismiss(reason: AgentMonitorPanelDismissReason) {
        guard let panel else { return }
        removeLocalEventMonitor()
        removeGlobalEventMonitor()
        panel.orderOut(nil)
        model.markPanelHidden(now: Date())
        onVisibilityChanged?(false)
    }

    func handleEscapeRequest() {
        guard isVisible else { return }
        if hasMarkedText() {
            return
        }
        if model.handleEscape() {
            return
        }
        requestDismiss(reason: .escape)
    }

    private func openOriginalWorkspace() {
        requestDismiss(reason: .openWorkspace, allowBusy: true)
        onOpenOriginalWorkspace?()
    }

    // MARK: - Panel Construction & Positioning

    private func ensurePanel() -> AgentMonitorPanel {
        if let panel {
            return panel
        }
        let preferredSize = AgentMonitorPanelLayout.preferredSize
        let panel = AgentMonitorPanel(
            contentRect: NSRect(origin: .zero, size: preferredSize),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "Agent 监控"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        panel.onEscapeRequest = { [weak self] in
            self?.handleEscapeRequest()
        }

        let rootView = AgentMonitorPanelRootView(
            model: model,
            inputModality: inputModality,
            onOpenOpenUU: { [weak self] in
                self?.openOriginalWorkspace()
            },
            onRequestDismiss: { [weak self] in
                self?.requestDismiss(reason: .escape)
            }
        )
        let hosting = NSHostingView(rootView: rootView)
        // The panel frame is owned by AgentMonitorPanelLayout. Without this,
        // NSHostingView can feed SwiftUI's fitting height back into the window
        // and stretch this fixed 620 x 680 HUD to the content's ideal height.
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        hosting.frame = NSRect(origin: .zero, size: preferredSize)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.layer?.isOpaque = false
        if #unavailable(macOS 26.0) {
            hosting.layer?.cornerRadius = AgentMonitorPanelLayout.cornerRadius
            hosting.layer?.cornerCurve = .continuous
            hosting.layer?.masksToBounds = true
        }

        let glassHost = AgentMonitorPanelGlassHostView(
            frame: NSRect(origin: .zero, size: preferredSize),
            contentView: hosting
        )
        glassHost.updateAppearance(
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
            isLocked: model.isScreenLocked
        )
        panel.contentView = glassHost
        glassHostView = glassHost
        hostingView = hosting
        self.panel = panel
        panelStateCancellable = model.$isScreenLocked
            .removeDuplicates()
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.syncGlassHostAppearance()
                }
            }
        return panel
    }

    private func syncGlassHostAppearance() {
        glassHostView?.updateAppearance(
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
            isLocked: model.isScreenLocked
        )
    }

    private func reposition(panel: AgentMonitorPanel, anchorRectOnScreen: CGRect?) {
        let geometries = NSScreen.screens.map {
            AgentMonitorScreenGeometry(frame: $0.frame, visibleFrame: $0.visibleFrame)
        }
        let fallbackAnchor: CGRect
        if let mainScreen = NSScreen.main ?? NSScreen.screens.first {
            fallbackAnchor = CGRect(
                x: mainScreen.frame.maxX - 44,
                y: mainScreen.frame.maxY - 28,
                width: 28,
                height: 24
            )
        } else {
            fallbackAnchor = CGRect(x: 0, y: 0, width: 24, height: 24)
        }
        let anchor = anchorRectOnScreen ?? fallbackAnchor
        let target: CGRect
        if let geometry = AgentMonitorPanelLayout.screenGeometry(for: anchor, screens: geometries) {
            target = AgentMonitorPanelLayout.targetFrame(
                anchorRect: anchor,
                visibleFrame: geometry.visibleFrame
            )
        } else {
            target = CGRect(
                origin: panel.frame.origin,
                size: AgentMonitorPanelLayout.preferredSize
            )
        }
        panel.lockedPanelSize = target.size
        panel.minSize = target.size
        panel.maxSize = target.size
        panel.contentMinSize = target.size
        panel.contentMaxSize = target.size
        panel.setFrame(target, display: true)
        let contentBounds = NSRect(origin: .zero, size: target.size)
        glassHostView?.frame = contentBounds
        hostingView?.frame = contentBounds
    }

    private func repositionIfVisible() {
        guard isVisible, let panel else { return }
        let anchor = anchorRectProvider?() ?? lastAnchorRect
        if let anchor {
            lastAnchorRect = anchor
        }
        reposition(panel: panel, anchorRectOnScreen: anchor)
    }

    // MARK: - Event Monitors & Dismiss Guards

    private func installLocalEventMonitorIfNeeded() {
        guard localEventMonitor == nil else { return }
        localEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            let consume: Bool = MainActor.assumeIsolated {
                self?.handleLocalEvent(event) ?? false
            }
            return consume ? nil : event
        }
    }

    private func removeLocalEventMonitor() {
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
    }

    private func installGlobalEventMonitorIfNeeded() {
        guard globalEventMonitor == nil else { return }
        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            let clickLocation = NSEvent.mouseLocation
            let clickedWindowNumber = event.windowNumber
            Task { @MainActor [weak self] in
                self?.handleGlobalMouseDown(
                    at: clickLocation,
                    windowNumber: clickedWindowNumber
                )
            }
        }
    }

    private func removeGlobalEventMonitor() {
        if let globalEventMonitor {
            NSEvent.removeMonitor(globalEventMonitor)
            self.globalEventMonitor = nil
        }
    }

    private func handleGlobalMouseDown(at clickLocation: CGPoint, windowNumber: Int) {
        guard isVisible, let panel else { return }
        if windowNumber != 0, windowNumber == panel.windowNumber {
            return
        }
        let statusButtonRect = anchorRectProvider?() ?? lastAnchorRect
        guard AgentMonitorPanelLifecyclePolicy.shouldDismissForGlobalOutsideClick(
            clickLocation: clickLocation,
            panelFrame: panel.frame,
            statusButtonRect: statusButtonRect
        ) else {
            return
        }
        requestDismiss(reason: .outsideClick)
    }

    /// Returns true only when the event is consumed (currently Escape);
    /// outside clicks dismiss the panel while still flowing to their target.
    private func handleLocalEvent(_ event: NSEvent) -> Bool {
        guard isVisible, let panel else {
            return false
        }

        switch event.type {
        case .keyDown:
            guard event.window === panel || panel.isKeyWindow else {
                return false
            }
            inputModality.recordKeyDown(keyCode: event.keyCode)
            guard event.keyCode == 53 else {
                return false
            }
            if hasMarkedText() {
                return false
            }
            if model.handleEscape() {
                return true
            }
            requestDismiss(reason: .escape)
            return true

        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            inputModality.recordPointerInteraction()
            let clickWindow = event.window
            if clickWindow === panel {
                return false
            }
            if isStatusBarWindow(clickWindow) {
                // The status item action decides toggle/menu itself.
                return false
            }
            if hasMarkedText() {
                return false
            }
            if model.isInteractionBusy {
                return false
            }
            requestDismiss(reason: .outsideClick)
            return false

        default:
            return false
        }
    }

    private func hasMarkedText() -> Bool {
        guard let textView = panel?.firstResponder as? NSTextView else {
            return false
        }
        return textView.hasMarkedText()
    }

    private func isStatusBarWindow(_ window: NSWindow?) -> Bool {
        guard let window else {
            return false
        }
        if window === statusButtonWindow {
            return true
        }
        if window.level == .statusBar {
            return true
        }
        let className = NSStringFromClass(type(of: window))
        return className.contains("StatusBar") || className.contains("MenuBar")
    }

    // MARK: - Workspace, Screen & Privacy Observers

    private func installWorkspaceAndPrivacyObserversIfNeeded() {
        if !workspaceObserversInstalled {
            workspaceObserversInstalled = true
            let workspaceCenter = NSWorkspace.shared.notificationCenter
            for name in [
                NSWorkspace.didActivateApplicationNotification,
                NSWorkspace.sessionDidResignActiveNotification,
                NSWorkspace.sessionDidBecomeActiveNotification,
                NSWorkspace.activeSpaceDidChangeNotification,
                NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            ] {
                workspaceCenter.addObserver(
                    self,
                    selector: #selector(handleWorkspaceNotification(_:)),
                    name: name,
                    object: nil
                )
            }

            let distributedCenter = DistributedNotificationCenter.default()
            for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
                distributedCenter.addObserver(
                    self,
                    selector: #selector(handleDistributedScreenNotification(_:)),
                    name: NSNotification.Name(name),
                    object: nil,
                    suspensionBehavior: .deliverImmediately
                )
            }
        }

        if !screenParametersObserverInstalled {
            screenParametersObserverInstalled = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleScreenParametersChanged(_:)),
                name: NSApplication.didChangeScreenParametersNotification,
                object: nil
            )
        }
    }

    private func removeWorkspaceAndPrivacyObservers() {
        if workspaceObserversInstalled {
            workspaceObserversInstalled = false
            let workspaceCenter = NSWorkspace.shared.notificationCenter
            workspaceCenter.removeObserver(self)
            DistributedNotificationCenter.default().removeObserver(self)
        }
        if screenParametersObserverInstalled {
            screenParametersObserverInstalled = false
            NotificationCenter.default.removeObserver(
                self,
                name: NSApplication.didChangeScreenParametersNotification,
                object: nil
            )
        }
    }

    @objc nonisolated private func handleWorkspaceNotification(_ note: Notification) {
        let name = note.name
        let activatedApplication = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        let activatedPID = activatedApplication?.processIdentifier
        let activatedBundleIdentifier = activatedApplication?.bundleIdentifier
        Task { @MainActor [weak self] in
            self?.processWorkspaceNotification(
                name: name,
                activatedPID: activatedPID,
                activatedBundleIdentifier: activatedBundleIdentifier
            )
        }
    }

    private func processWorkspaceNotification(
        name: Notification.Name,
        activatedPID: pid_t?,
        activatedBundleIdentifier: String?
    ) {
        switch name {
        case NSWorkspace.didActivateApplicationNotification:
            guard isVisible, !model.isScreenLocked else { return }
            let shouldDismiss = AgentMonitorPanelLifecyclePolicy.shouldDismissForApplicationActivation(
                activatedPID: activatedPID,
                currentPID: ProcessInfo.processInfo.processIdentifier,
                activatedBundleIdentifier: activatedBundleIdentifier,
                currentBundleIdentifier: Bundle.main.bundleIdentifier
            )
            if !shouldDismiss {
                // OpenUU or a remote-window helper activated. Keep the HUD above
                // normal windows without stealing keyboard focus from the new
                // key window.
                panel?.orderFrontRegardless()
                return
            }
            requestDismiss(reason: .outsideApplication)
        case NSWorkspace.sessionDidResignActiveNotification:
            applyScreenLocked(true)
        case NSWorkspace.sessionDidBecomeActiveNotification:
            applyScreenLocked(currentScreenIsLocked())
        case NSWorkspace.activeSpaceDidChangeNotification:
            repositionIfVisible()
        case NSWorkspace.accessibilityDisplayOptionsDidChangeNotification:
            syncGlassHostAppearance()
        default:
            break
        }
    }

    @objc nonisolated private func handleDistributedScreenNotification(_ note: Notification) {
        let locked = note.name.rawValue == "com.apple.screenIsLocked"
        Task { @MainActor [weak self] in
            self?.model.setScreenLocked(locked, now: Date())
        }
    }

    private func applyScreenLocked(_ locked: Bool) {
        model.setScreenLocked(locked, now: Date())
    }

    private func currentScreenIsLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            return false
        }
        return (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    @objc nonisolated private func handleScreenParametersChanged(_ note: Notification) {
        Task { @MainActor [weak self] in
            self?.repositionIfVisible()
        }
    }
}
