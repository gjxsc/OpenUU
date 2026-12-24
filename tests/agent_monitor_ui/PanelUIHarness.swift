import AppKit
import SwiftUI

@main
@MainActor
struct AgentMonitorPanelUIHarness {
    static func fail(_ message: String) -> Never {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }

    static func require(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fail(message)
        }
    }

    static func snapshot(_ view: NSView, to url: URL, label: String) {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let bounds = view.bounds
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else {
            fail("\(label): no bitmap rep")
        }
        view.cacheDisplay(in: bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            fail("\(label): no PNG data")
        }
        do {
            try data.write(to: url)
        } catch {
            fail("\(label): cannot write snapshot: \(error)")
        }
    }

    static func describe(_ panel: NSPanel, _ label: String) {
        print("\(label): frame=\(panel.frame) content=\(panel.contentView?.frame ?? .zero) visible=\(panel.isVisible) key=\(panel.isKeyWindow)")
    }

    static func requireFixedSize(
        _ panel: NSPanel,
        expected: CGSize,
        label: String
    ) {
        describe(panel, label)
        let size = panel.frame.size
        require(
            abs(size.width - expected.width) < 0.5 && abs(size.height - expected.height) < 0.5,
            "\(label): panel frame must stay \(expected.width)x\(expected.height), got \(size)"
        )
        if let content = panel.contentView {
            require(
                abs(content.frame.width - expected.width) < 0.5
                    && abs(content.frame.height - expected.height) < 0.5,
                "\(label): hosting view frame must stay \(expected.width)x\(expected.height), got \(content.frame.size)"
            )
        }
    }

    static func main() {
        let arguments = CommandLine.arguments
        let outputDirectory = URL(
            fileURLWithPath: arguments.count > 1
                ? arguments[1]
                : "/private/tmp/openuu-agent-monitor-panel-ui-harness",
            isDirectory: true
        )
        do {
            try FileManager.default.createDirectory(
                at: outputDirectory,
                withIntermediateDirectories: true
            )
        } catch {
            fail("cannot create output directory: \(error)")
        }

        let modality = AgentMonitorInputModality()
        require(!modality.showsKeyboardFocus, "pointer is the initial input modality")
        modality.recordKeyDown(keyCode: 53)
        modality.recordKeyDown(keyCode: 36)
        require(
            !modality.showsKeyboardFocus,
            "Escape and Return must not expose a pointer-focused focus ring"
        )
        modality.recordKeyDown(keyCode: 48)
        require(modality.showsKeyboardFocus, "Tab must enable keyboard focus visuals")
        modality.recordPointerInteraction()
        require(!modality.showsKeyboardFocus, "pointer interaction must clear keyboard focus visuals")
        modality.recordKeyDown(keyCode: 124)
        require(modality.showsKeyboardFocus, "arrow navigation must enable keyboard focus visuals")
        modality.prepareForPresentation()
        require(!modality.showsKeyboardFocus, "a new presentation starts without a stale focus ring")
        print("focus modality: all assertions passed")

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let now = Date()
        let baseSnapshot = AgentMonitorSnapshot.waitingForRuntime(now: now)
        let model = AgentMonitorPanelModel(snapshot: baseSnapshot, now: now)
        let controller = AgentMonitorPanelController(model: model)
        controller.present(anchorRectOnScreen: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))

        guard let panel = controller.panel, let contentView = panel.contentView else {
            fail("panel and hosting view must exist after presentation")
        }
        let expectedSize = AgentMonitorPanelLayout.preferredSize
        requireFixedSize(panel, expected: expectedSize, label: "initial")
        snapshot(
            contentView,
            to: outputDirectory.appendingPathComponent("harness-initial.png"),
            label: "initial"
        )

        model.openOverlay(.settings)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        require(model.activeOverlay == .settings, "settings overlay must be presented")
        require(model.isInteractionBusy, "settings overlay must guard panel dismissal")
        requireFixedSize(panel, expected: expectedSize, label: "settings")
        snapshot(
            contentView,
            to: outputDirectory.appendingPathComponent("harness-settings.png"),
            label: "settings"
        )

        model.closeOverlay()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        require(model.activeOverlay == nil, "settings overlay must close")

        model.openOverlay(.sourceDetail(.codex))
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        require(
            model.activeOverlay == .sourceDetail(.codex),
            "source detail overlay must be presented"
        )
        requireFixedSize(panel, expected: expectedSize, label: "source detail")
        snapshot(
            contentView,
            to: outputDirectory.appendingPathComponent("harness-source-detail.png"),
            label: "source detail"
        )

        model.closeOverlay()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        model.requestDisableMonitoring()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        require(
            model.pendingConfirmation == .disableMonitoring,
            "disable-monitoring confirmation must be presented"
        )
        requireFixedSize(panel, expected: expectedSize, label: "confirmation")
        snapshot(
            contentView,
            to: outputDirectory.appendingPathComponent("harness-confirmation.png"),
            label: "confirmation"
        )

        model.cancelPendingAction()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        require(model.pendingConfirmation == nil, "confirmation must cancel")

        let observerStatus = """
        {
          "connected": true,
          "subscription_id": "coding-mode:harness",
          "logical_open": true,
          "authorized": true,
          "grant_state": "active",
          "grant_id": "grant-harness-observer",
          "grant_revision": 1
        }
        """
        require(
            model.applyObserverRuntimeState(
                statusJSON: observerStatus,
                grantsJSON: nil,
                now: Date()
            ),
            "observer ready state must apply"
        )
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        requireFixedSize(panel, expected: expectedSize, label: "observer ready empty")
        snapshot(
            contentView,
            to: outputDirectory.appendingPathComponent("harness-observer-ready-empty.png"),
            label: "observer ready empty"
        )
        controller.stopMonitoring()

        print("AgentMonitorPanelUIHarness: all assertions passed")
    }
}
