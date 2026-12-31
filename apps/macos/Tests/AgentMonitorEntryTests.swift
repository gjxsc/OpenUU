import AppKit
import Carbon
import Foundation

// Standalone tests for ENTRY + MACUI logic:
//   - menu bar click routing / left-click preference
//   - actionable-only badge counting
//   - native panel layout math across screens
//   - grouping, source coverage, connection policy, delta/staleness guards
//   - notification revalidation, state preservation, lock privacy and sample sanitization
//
// The stubs below let this test compile against the production
// `MenuBarAndDockCoordinator.swift` without pulling in the full app target.

extension Notification.Name {
    static let openuuLanguageDidChange = Notification.Name("openuu.languageDidChange")
}

enum SidebarTab {
    case generalSettings
}

enum L10n {
    static func t(_ key: String) -> String { key }
    static func f(_ key: String, _ args: CVarArg...) -> String { key }
}

final class OpenUULogger: @unchecked Sendable {
    static let shared = OpenUULogger()
    func info(_ tag: String, _ msg: String) {}
    func debug(_ tag: String, _ msg: String) {}
}

enum IconCompositor {
    @MainActor static let brandMarkIcon = NSImage(size: NSSize(width: 18, height: 18))
}

class RemoteProxyNSWindow: NSWindow {}

@MainActor
final class MainPanelCoordinator {
    static let shared = MainPanelCoordinator()
    static let mainPanelWindowIdentifier = NSUserInterfaceItemIdentifier("openuu.main.panel")
    func showMainPanel(isAutoTriggered: Bool = false) {}
}

@MainActor
final class AppState: ObservableObject {
    @Published var showMenuBarIcon: Bool = true
    @Published var hideDockInBackground: Bool = false
    @Published var isHostRunning: Bool = false
    @Published var hasActiveHostClient: Bool = false
    @Published var myFormattedDeviceCode: String = "123 456 789"
    @Published var myRawDeviceCode: String = "123456789"
    var suppressAntiFraudWarning: Bool = true
    var hasAllHostPermissions: Bool = true
    var selectedTab: SidebarTab = .generalSettings

    var backgroundPresencePrefs: BackgroundPresencePreferences {
        BackgroundPresencePreferences(
            showMenuBarIcon: showMenuBarIcon,
            hideDockInBackground: hideDockInBackground
        )
    }

    func copyMyDeviceCode() {}
    func stopHostService() async {}
    func refreshPermission() {}
    func requestStartHost() {}
    func prepareForImmediateExit() {}
    var windowVisibilityEvents: [Bool] = []
    var refreshSnapshotCount: Int = 0
    func handleUserWindowVisibilityChanged(hasOpenWindows: Bool) {
        windowVisibilityEvents.append(hasOpenWindows)
    }
    func refreshIdentitySnapshot(syncWanFields: Bool = false) {
        refreshSnapshotCount += 1
    }
}

@main
@MainActor
struct AgentMonitorEntryTests {
    static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    static func require(
        _ condition: @autoclosure () -> Bool,
        _ message: String = "assertion failed",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if !condition() {
            fputs("FAIL \(file):\(line): \(message)\n", stderr)
            fatalError(message)
        }
    }

    static func makeTask(
        base: AgentMonitorTask,
        id: String? = nil,
        source: AgentMonitorSource? = nil,
        projectAlias: String? = nil,
        sessionAlias: String? = nil,
        phase: AgentMonitorPhase? = nil,
        waitReason: AgentMonitorWaitReason? = nil,
        replaceWaitReason: Bool = false,
        actionable: Bool? = nil,
        stale: Bool? = nil,
        resolution: AgentMonitorTaskResolution? = nil,
        authorizationID: String? = nil,
        authorizationRevision: Int? = nil,
        lastProgressAt: Date? = nil
    ) -> AgentMonitorTask {
        AgentMonitorTask(
            id: id ?? base.id,
            source: source ?? base.source,
            hostAlias: base.hostAlias,
            projectAlias: projectAlias ?? base.projectAlias,
            sessionAlias: sessionAlias ?? base.sessionAlias,
            phase: phase ?? base.phase,
            waitReason: replaceWaitReason ? waitReason : base.waitReason,
            confidence: base.confidence,
            coverage: base.coverage,
            observedAt: base.observedAt,
            updatedAt: base.updatedAt,
            lastProgressAt: lastProgressAt ?? base.lastProgressAt,
            actionable: actionable ?? base.actionable,
            stale: stale ?? base.stale,
            resolution: resolution ?? base.resolution,
            authorizationID: authorizationID ?? base.authorizationID,
            authorizationRevision: authorizationRevision ?? base.authorizationRevision,
            turns: base.turns,
            timeline: base.timeline
        )
    }

    static func snapshot(
        _ base: AgentMonitorSnapshot,
        tasks: [AgentMonitorTask]? = nil,
        authorizations: [AgentMonitorAuthorization]? = nil,
        connection: AgentMonitorConnectionSummary? = nil,
        watermark: UInt64? = nil,
        streamID: String? = nil
    ) -> AgentMonitorSnapshot {
        var copy = base
        if let tasks { copy.tasks = tasks }
        if let authorizations { copy.authorizations = authorizations }
        if let connection { copy.connection = connection }
        if let watermark { copy.watermark = watermark }
        if let streamID { copy.streamID = streamID }
        return copy
    }

    static func task(_ id: String, in snapshot: AgentMonitorSnapshot) -> AgentMonitorTask {
        guard let task = snapshot.tasks.first(where: { $0.id == id }) else {
            fatalError("Missing task \(id)")
        }
        return task
    }

    static func auth(_ id: String, in snapshot: AgentMonitorSnapshot) -> AgentMonitorAuthorization {
        guard let auth = snapshot.authorizations.first(where: { $0.id == id }) else {
            fatalError("Missing authorization \(id)")
        }
        return auth
    }

    static func statusJSON(
        connected: Bool = false,
        logicalOpen: Bool = false,
        authorized: Bool = false,
        grantState: String = "none",
        grantID: String? = nil,
        grantRevision: Int? = nil,
        pendingSubscription: Bool = false,
        hostAgentEnabled: Bool = true,
        helloReceived: Bool = false,
        helloAckAccepted: Bool = false,
        hostGeneration: Int = 1,
        outboxPending: Int = 0,
        subscriptionID: String = "",
        linkMode: String? = nil,
        linkTransport: String? = nil,
        rttMS: Int? = nil,
        physicalLAN: Bool? = nil,
        negotiatedVersion: Int? = nil,
        negotiatedFeatures: Int? = nil
    ) -> String {
        func jsonString(_ value: String?) -> String {
            guard let value else { return "null" }
            let escaped = value
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }
        return """
        {
          "connected": \(connected),
          "subscription_id": \(jsonString(subscriptionID)),
          "logical_open": \(logicalOpen),
          "authorized": \(authorized),
          "grant_state": \(jsonString(grantState)),
          "grant_id": \(jsonString(grantID)),
          "grant_revision": \(grantRevision.map(String.init) ?? "null"),
          "grant_expires_at_ms": null,
          "grant_revoked_at_ms": null,
          "hello_received": \(helloReceived),
          "hello_ack_accepted": \(helloAckAccepted),
          "pending_subscription": \(pendingSubscription),
          "host_generation": \(hostGeneration),
          "outbox_pending": \(outboxPending),
          "negotiated_version": \(negotiatedVersion.map(String.init) ?? "null"),
          "negotiated_features": \(negotiatedFeatures.map(String.init) ?? "null"),
          "link_mode": \(jsonString(linkMode)),
          "link_transport": \(jsonString(linkTransport)),
          "rtt_ms": \(rttMS.map(String.init) ?? "null"),
          "physical_lan": \(physicalLAN.map { $0 ? "true" : "false" } ?? "null"),
          "host_agent_enabled": \(hostAgentEnabled)
        }
        """
    }

    static func grantJSON(
        id: String,
        subject: String,
        issuer: String,
        revision: Int,
        status: String = "active",
        revokedAtMS: Int? = nil,
        revokeReason: String? = nil,
        scopes: [String] = ["status.read", "codex"],
        issuedAtMS: Int = 1_700_000_000_000,
        expiresAtMS: Int = 1_900_000_000_000,
        hostGeneration: Int = 1
    ) -> String {
        func jsonString(_ value: String?) -> String {
            guard let value else { return "null" }
            let escaped = value
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }
        let scopeJSON = scopes.map { jsonString($0) }.joined(separator: ", ")
        return """
        {
          "grant_id": \(jsonString(id)),
          "subject_device_id": \(jsonString(subject)),
          "issuer_device_id": \(jsonString(issuer)),
          "direction": "host_to_observer",
          "purpose": "status_projection",
          "revision": \(revision),
          "issued_at_ms": \(issuedAtMS),
          "expires_at_ms": \(expiresAtMS),
          "scopes": [\(scopeJSON)],
          "status": \(jsonString(status)),
          "revoked_at_ms": \(revokedAtMS.map(String.init) ?? "null"),
          "revoke_reason": \(jsonString(revokeReason)),
          "host_generation": \(hostGeneration)
        }
        """
    }

    static func grantsJSON(_ grants: [String]) -> String {
        "{\"host_generation\":1,\"grants\":[\(grants.joined(separator: ","))]}"
    }

    static func pendingJSON(
        pending: Bool,
        subject: String = "observer-device-12345678",
        mask: Int = 15,
        scopes: [String] = ["status.read", "codex", "orca", "claude", "antigravity"],
        expectedRevision: Int = 0,
        expiresAtMS: Int? = 1_900_000_000_000,
        codingMode: Bool = false
    ) -> String {
        func jsonString(_ value: String) -> String {
            "\"\(value.replacingOccurrences(of: "\"", with: "\\\""))\""
        }
        let scopeJSON = scopes.map { jsonString($0) }.joined(separator: ", ")
        return """
        {
          "pending": \(pending),
          "subject_device_id": \(jsonString(subject)),
          "supported_sources_mask": \(mask),
          "scopes": [\(scopeJSON)],
          "expected_revision": \(expectedRevision),
          "expires_at_ms": \(expiresAtMS.map(String.init) ?? "null"),
          "direction": "host_to_observer",
          "purpose": "status_projection",
          "coding_mode": \(codingMode)
        }
        """
    }

    // MARK: - Preferences

    static func testEntryPreferences() {
        let suiteName = "openuu.tests.agententry.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            fatalError("Unable to create isolated defaults")
        }
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let initial = AgentMonitorEntryPreferences.load(from: defaults)
        require(initial.monitoringEnabled == true, "fresh installs must enable Agent monitoring by default")
        require(initial.leftClickOpensMenu == false, "left click must default to panel when enabled")
        require(AgentMonitorEntryPreferences().monitoringEnabled)

        let enabled = initial.settingMonitoringEnabled(true)
        require(enabled.monitoringEnabled && !enabled.leftClickOpensMenu)
        enabled.save(to: defaults)
        let reloaded = AgentMonitorEntryPreferences.load(from: defaults)
        require(reloaded == enabled)

        let restored = reloaded.settingLeftClickOpensMenu(true)
        require(restored.monitoringEnabled && restored.leftClickOpensMenu)
        restored.save(to: defaults)
        require(AgentMonitorEntryPreferences.load(from: defaults) == restored)

        let disabled = restored.settingMonitoringEnabled(false)
        require(!disabled.monitoringEnabled && disabled.leftClickOpensMenu)
        disabled.save(to: defaults)
        let reloadedDisabled = AgentMonitorEntryPreferences.load(from: defaults)
        require(!reloadedDisabled.monitoringEnabled && reloadedDisabled.leftClickOpensMenu,
                "explicit disable must persist and restore upstream menu behavior")
        require(initial.allowToolDisplayTitles, "tool display titles must default on so session names display out of the box")
        require(!initial.hideSessionTitles, "session title hide switch must default off")
        let titled = reloadedDisabled
            .settingAllowToolDisplayTitles(false)
            .settingHideSessionTitles(true)
        require(!titled.allowToolDisplayTitles && titled.hideSessionTitles)
        titled.save(to: defaults)
        let reloadedTitled = AgentMonitorEntryPreferences.load(from: defaults)
        require(reloadedTitled == titled, "title authorization and hide switch must persist")
    }

    // MARK: - Menu Bar Routing & Badge Policy

    static func testMenuBarRouting() {
        typealias Coordinator = MenuBarAndDockCoordinator

        require(
            Coordinator.resolveStatusItemClick(
                monitoringEnabled: false,
                leftClickOpensMenu: false,
                clickKind: .primary
            ) == .originalMenu,
            "disabled primary click must keep upstream menu"
        )
        require(
            Coordinator.resolveStatusItemClick(
                monitoringEnabled: false,
                leftClickOpensMenu: false,
                clickKind: .secondary
            ) == .originalMenu
        )
        require(
            Coordinator.resolveStatusItemClick(
                monitoringEnabled: true,
                leftClickOpensMenu: false,
                clickKind: .primary
            ) == .agentPanel,
            "enabled primary click should toggle panel"
        )
        require(
            Coordinator.resolveStatusItemClick(
                monitoringEnabled: true,
                leftClickOpensMenu: false,
                clickKind: .secondary
            ) == .originalMenu,
            "secondary click must always show original menu"
        )
        require(
            Coordinator.resolveStatusItemClick(
                monitoringEnabled: true,
                leftClickOpensMenu: true,
                clickKind: .primary
            ) == .originalMenu,
            "left click opens original menu preference restores upstream gesture"
        )
        require(
            Coordinator.resolveStatusItemClick(
                monitoringEnabled: true,
                leftClickOpensMenu: true,
                clickKind: .secondary
            ) == .originalMenu
        )
        require(
            Coordinator.statusClickKind(isSecondaryEvent: true) == .secondary
        )
        require(
            Coordinator.statusClickKind(isSecondaryEvent: false) == .primary
        )
        require(Coordinator.statusBadgeText(for: 0) == nil)
        require(Coordinator.statusBadgeText(for: 1) == "1")
        require(Coordinator.statusBadgeText(for: 99) == "99")
        require(Coordinator.statusBadgeText(for: 100) == "99+")

        if let leftClick = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 0
        ) {
            require(!Coordinator.isSecondaryStatusClick(leftClick))
        }
        if let controlClick = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: .zero,
            modifierFlags: [.control],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 0
        ) {
            require(Coordinator.isSecondaryStatusClick(controlClick), "Control-click is secondary")
        }
        if let rightClick = NSEvent.mouseEvent(
            with: .rightMouseUp,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 0
        ) {
            require(Coordinator.isSecondaryStatusClick(rightClick), "right-click is secondary")
        }
    }

    static func testActionableBadgePolicy() {
        let base = AgentMonitorSampleData.snapshot(at: now)
        let actionable = AgentMonitorActionableBadge.actionableTasks(
            tasks: base.tasks,
            authorizations: base.authorizations,
            at: now
        )
        require(actionable.count == 2, "only waiting approval/input tasks are actionable")
        require(Set(actionable.map(\.id)) == ["task-sample-approval", "task-sample-input"])
        require(AgentMonitorActionableBadge.badgeText(for: 0) == nil, "zero badge must leave icon untouched")
        require(AgentMonitorActionableBadge.badgeText(for: 2) == "2")
        require(AgentMonitorActionableBadge.badgeText(for: 99) == "99")
        require(AgentMonitorActionableBadge.badgeText(for: 100) == "99+")

        let running = task("task-sample-running", in: base)
        let approval = task("task-sample-approval", in: base)
        let input = task("task-sample-input", in: base)

        let runningButFlagged = makeTask(base: running, phase: .running, actionable: true)
        let approvalNotActionable = makeTask(base: approval, actionable: false)
        let approvalResolved = makeTask(base: approval, resolution: .resolved)
        let approvalRevoked = makeTask(base: approval, resolution: .revoked)
        let approvalWaitingStale = makeTask(
            base: approval,
            actionable: true,
            stale: true,
            lastProgressAt: now.addingTimeInterval(-1_500)
        )
        let failedFlagged = makeTask(base: approval, phase: .failed, actionable: true)
        let completedFlagged = makeTask(base: approval, phase: .completed, actionable: true)
        let unknownFlagged = makeTask(
            base: approval,
            phase: .unknown,
            waitReason: nil,
            replaceWaitReason: true,
            actionable: true
        )

        require(
            AgentMonitorActionableBadge.count(
                tasks: [runningButFlagged, approvalNotActionable, approvalResolved],
                authorizations: base.authorizations,
                at: now
            ) == 0,
            "running, non-actionable, resolved tasks must not count"
        )
        require(
            AgentMonitorActionableBadge.count(
                tasks: [approvalRevoked, failedFlagged, completedFlagged, unknownFlagged],
                authorizations: base.authorizations,
                at: now
            ) == 0,
            "ended/revoked/unknown tasks must not count even if flagged"
        )
        require(
            AgentMonitorActionableBadge.count(
                tasks: [approvalWaitingStale],
                authorizations: base.authorizations,
                at: now
            ) == 1,
            "stale waiting task remains pending and needs review, not silently resolved"
        )
        require(
            AgentMonitorActionableBadge.count(
                tasks: [approval, input],
                authorizations: base.authorizations,
                at: now.addingTimeInterval(90_000)
            ) == 0,
            "expired authorizations must not contribute to actionable badge"
        )
        require(
            AgentMonitorActionableBadge.count(
                tasks: [approval],
                authorizations: [],
                at: now
            ) == 0,
            "missing authorization must not contribute to badge"
        )
        require(approvalWaitingStale.needsReview(at: now))
        require(approvalWaitingStale.phase == .waitingApproval, "stale must not rewrite phase")
        require(approvalWaitingStale.phase.isWaitingForAction)
        require(approvalWaitingStale.group == .pending)
        require(makeTask(base: approval, phase: .unknown, waitReason: nil, replaceWaitReason: true).group == .abnormal)
        require(makeTask(base: approval, phase: .stoppedUnconfirmed, waitReason: nil, replaceWaitReason: true).group == .abnormal)
        require(makeTask(base: approval, phase: .background, waitReason: nil, replaceWaitReason: true).group == .running)
        require(makeTask(base: approval, phase: .loaded, waitReason: nil, replaceWaitReason: true).group == .running)
        require(makeTask(base: approval, phase: .completed, waitReason: nil, replaceWaitReason: true).group == .ended)
        require(approvalResolved.group == .ended)
        require(approvalRevoked.group == .ended)
    }

    // MARK: - Layout Math

    static func testPanelLayoutMath() {
        let primary = AgentMonitorScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875)
        )
        let secondaryLeft = AgentMonitorScreenGeometry(
            frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: -1920, y: 0, width: 1920, height: 1055)
        )
        let rightScreen = AgentMonitorScreenGeometry(
            frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1055)
        )
        let screens = [primary, secondaryLeft, rightScreen]

        let primaryAnchor = CGRect(x: 1398, y: 876, width: 24, height: 24)
        let selectedPrimary = AgentMonitorPanelLayout.screenGeometry(for: primaryAnchor, screens: screens)
        require(selectedPrimary == primary, "anchor must select the screen it lives on")
        let primaryFrame = AgentMonitorPanelLayout.targetFrame(
            anchorRect: primaryAnchor,
            visibleFrame: primary.visibleFrame
        )
        require(primaryFrame.width == 620, "default width should be 620 pt when it fits")
        require(primaryFrame.height == 680, "default height should be 680 pt when it fits")
        require(primaryFrame.minX >= 8 && primaryFrame.maxX <= 1440 - 8, "right-edge clamp required")
        require(primaryFrame.minY >= 8 && primaryFrame.maxY <= 875 - 8, "vertical bounds clamp required")
        require(primaryFrame.maxX == 1432, "anchored near right edge should align to trailing margin")

        let secondaryAnchor = CGRect(x: -44, y: 1056, width: 24, height: 24)
        let selectedSecondary = AgentMonitorPanelLayout.screenGeometry(for: secondaryAnchor, screens: screens)
        require(selectedSecondary == secondaryLeft, "negative-coordinate secondary screen must be supported")
        let secondaryFrame = AgentMonitorPanelLayout.targetFrame(
            anchorRect: secondaryAnchor,
            visibleFrame: secondaryLeft.visibleFrame
        )
        require(secondaryFrame.minX >= -1920 + 8 && secondaryFrame.maxX <= -8)
        require(secondaryFrame.maxX == -8, "secondary screen trailing clamp expected")
        require(secondaryFrame.minY >= 8 && secondaryFrame.maxY <= 1055 - 8)

        let rightAnchor = CGRect(x: 3310, y: 1056, width: 24, height: 24)
        let selectedRight = AgentMonitorPanelLayout.screenGeometry(for: rightAnchor, screens: screens)
        require(selectedRight == rightScreen, "third screen selection expected")
        let rightFrame = AgentMonitorPanelLayout.targetFrame(
            anchorRect: rightAnchor,
            visibleFrame: rightScreen.visibleFrame
        )
        require(rightFrame.minX >= 1448 && rightFrame.maxX <= 3352)

        let tiny = AgentMonitorScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 500, height: 500),
            visibleFrame: CGRect(x: 0, y: 0, width: 500, height: 500)
        )
        let tinyFrame = AgentMonitorPanelLayout.targetFrame(
            anchorRect: CGRect(x: 450, y: 480, width: 24, height: 24),
            visibleFrame: tiny.visibleFrame
        )
        require(tinyFrame.width == 484, "panel width must shrink to visible frame")
        require(tinyFrame.height == 484, "panel height must shrink to visible frame")
        require(tinyFrame.minX >= 8 && tinyFrame.maxX <= 492)
        require(tinyFrame.minY >= 8 && tinyFrame.maxY <= 492)

        let autoHideVisible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let autoHideAnchor = CGRect(x: 1398, y: 876, width: 24, height: 24)
        let autoHideFrame = AgentMonitorPanelLayout.targetFrame(
            anchorRect: autoHideAnchor,
            visibleFrame: autoHideVisible
        )
        require(autoHideFrame.maxY <= autoHideAnchor.minY, "panel must stay below the icon when menu bar overlays")

        let notchVisible = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let notchAnchor = CGRect(x: 1460, y: 945, width: 24, height: 24)
        let notchFrame = AgentMonitorPanelLayout.targetFrame(
            anchorRect: notchAnchor,
            visibleFrame: notchVisible
        )
        require(notchFrame.maxY <= notchAnchor.minY)
        require(notchFrame.minY >= 8 && notchFrame.maxY <= 936)
        require(notchFrame.minX >= 8 && notchFrame.maxX <= 1504)

        let distantAnchor = CGRect(x: 10_000, y: 10_000, width: 24, height: 24)
        require(
            AgentMonitorPanelLayout.screenGeometry(for: distantAnchor, screens: screens) == rightScreen,
            "nearest-screen fallback expected"
        )
    }

    // MARK: - Grouping, Search & Source Coverage

    static func testGroupingSearchAndSourceCoverage() {
        let base = AgentMonitorSampleData.snapshot(at: now)
        let model = AgentMonitorPanelModel(snapshot: base, now: now)

        require(AgentMonitorTaskGroup.allCases.first == .all)
        require(model.count(for: .all) == 7)
        require(model.count(for: .pending) == 2)
        require(model.count(for: .abnormal) == 2)
        require(model.count(for: .running) == 2)
        require(model.count(for: .ended) == 1)
        require(model.actionableCount == 2)
        require(model.unreadCount == 2)
        require(model.selectedGroup == .pending)
        require(model.selectedTaskID == "task-sample-approval")
        require(model.onlineDeviceCount == 2, "expired authorization must not count as online")

        let pending = model.visibleTasks(for: .pending)
        require(pending.map(\.id) == ["task-sample-approval", "task-sample-input"])
        require(
            Set(model.visibleTasks(for: .all).map(\.id)) == Set(base.tasks.map(\.id)),
            "all group must include every task regardless of status"
        )
        require(
            model.visibleTasks(for: .all).first?.id == "task-sample-approval",
            "all group must keep approval wait tasks at the top"
        )
        require(model.visibleTasks(for: .abnormal).map(\.id).sorted() == ["task-sample-failed", "task-sample-limited"])
        require(model.visibleTasks(for: .running).map(\.id).sorted() == ["task-sample-review", "task-sample-running"])
        require(model.visibleTasks(for: .ended).map(\.id) == ["task-sample-completed"])

        model.setSearchText("示例项目 C")
        require(model.visibleTasks(for: .running).map(\.id) == ["task-sample-running"])
        require(model.visibleTasks(for: .all).map(\.id) == ["task-sample-running"])
        require(model.visibleTasks(for: .pending).isEmpty)
        model.setSearchText("claude")
        require(model.visibleTasks(for: .pending).map(\.id) == ["task-sample-input"])
        require(model.visibleTasks(for: .abnormal).map(\.id) == ["task-sample-failed"])
        model.setSearchText("prompt")
        require(model.visibleTasks(for: .pending).isEmpty, "no forbidden content is searchable")
        model.setSearchText("")
        model.setSourceFilter(.orca)
        require(model.visibleTasks(for: .running).map(\.id) == ["task-sample-running"])
        require(
            model.visibleTasks(for: .all).map(\.id).sorted()
                == ["task-sample-completed", "task-sample-running"]
        )
        require(model.visibleTasks(for: .pending).isEmpty)
        model.setSourceFilter(nil)
        model.toggleUnreadOnly()
        require(model.visibleTasks(for: .pending).count == 2)
        require(model.visibleTasks(for: .all).count == 2)
        require(model.visibleTasks(for: .running).isEmpty)
        model.toggleUnreadOnly()

        model.selectTask("task-sample-input")
        require(model.unreadCount == 1)
        require(model.unreadTaskIDs.contains("task-sample-approval"))
        require(model.selectedTaskID == "task-sample-input")
        model.selectGroup(.running)
        require(model.selectedGroup == .running)
        require(model.selectedTaskID == "task-sample-running", "group switch should select most recently updated task")
        model.selectTask("task-sample-running")
        require(model.selectedTaskID == "task-sample-running")
        model.selectGroup(.all)
        require(model.selectedGroup == .all)
        require(
            model.selectedTaskID == "task-sample-running",
            "switching to all must preserve the selected task"
        )
        model.selectGroup(.pending)
        require(
            model.selectedTaskID == "task-sample-approval",
            "switching from all to a group must select a visible task in that group"
        )

        let coverage = model.sourceCoverage
        require(coverage.map(\.source) == AgentMonitorSource.allCases)
        require(coverage.prefix(4).map(\.status) == [.ok, .ok, .degraded, .offline])
        require(coverage.dropFirst(4).allSatisfy { $0.status == .unknown })
        require(model.sourceCoverageSummary.availableCount == 3)
        require(model.sourceCoverageSummary.offlineCount == 1)
        require(model.sourceCoverageSummary.summaryText == "3 / 14 来源可用")
        require(model.sourceHealth(for: .claudeCode).coverage.contains("仅阶段"))
        require(model.sourceHealth(for: .antigravity).status == .offline)

        var partial = base
        partial.sources = [base.sources[0]]
        let partialModel = AgentMonitorPanelModel(snapshot: partial, now: now)
        require(partialModel.sourceCoverage.count == 14)
        require(partialModel.sourceCoverage.map(\.source) == AgentMonitorSource.allCases)
        require(partialModel.sourceCoverage.first?.status == .ok)
        require(partialModel.sourceCoverage.dropFirst().allSatisfy { $0.status == .unknown })
        require(partialModel.sourceCoverageSummary.unknownCount == 13)
        require(partialModel.sourceCoverageSummary.availableCount == 1)
        for missing in partialModel.sourceCoverage.dropFirst() {
            require(!missing.coverage.isEmpty && missing.confidence == .unknown)
        }

        let review = task("task-sample-review", in: base)
        let running = task("task-sample-running", in: base)
        require(review.needsReview(at: now), "stale background task must be flagged for review")
        require(!running.needsReview(at: now))
        let borderline = makeTask(base: running, lastProgressAt: now.addingTimeInterval(-1_199))
        require(!borderline.needsReview(at: now))
        let overdue = makeTask(base: running, lastProgressAt: now.addingTimeInterval(-1_200))
        require(overdue.needsReview(at: now), "20 minutes without progress requires review")
        require(overdue.phase == .running, "overdue must not be rewritten to failed/completed")
    }

    // MARK: - Connection & Cost Policy

    static func testConnectionAndCostPolicy() {
        let base = AgentMonitorSampleData.snapshot(at: now)
        let model = AgentMonitorPanelModel(snapshot: base, now: now)

        require(model.connection.mode == .followOpenUU)
        require(model.connection.verifiedPath == .relay)
        require(model.effectiveSyncStatus == .synced, "follow_openuu allows the upstream relay")
        require(model.isDirectOnlySelectable == false)
        require(AgentMonitorDirectOnlyCapability.isAvailable == false)
        require(model.requestConnectionMode(.directOnly, now: now) == false)
        require(model.connection.mode == .followOpenUU, "unconfirmed direct_only must not fake a switch")
        require(model.banner?.style == .warning)
        require(model.banner?.message.contains("未开放") == true)

        var confirmedRelay = base.connection
        confirmedRelay.directOnlySendConfirmed = true
        confirmedRelay.verifiedPath = .relay
        confirmedRelay.heartbeatAckAt = now
        let relayModel = AgentMonitorPanelModel(
            snapshot: snapshot(base, connection: confirmedRelay),
            now: now
        )
        require(relayModel.isDirectOnlySelectable == false)
        require(relayModel.requestConnectionMode(.directOnly, now: now) == false)
        require(relayModel.connection.mode == .followOpenUU)
        require(relayModel.effectiveSyncStatus == .synced, "blocked direct_only must not change follow_openuu relay behavior")

        var confirmedDirect = base.connection
        confirmedDirect.directOnlySendConfirmed = true
        confirmedDirect.verifiedPath = .lanDirect
        confirmedDirect.heartbeatAckAt = now
        confirmedDirect.queuedProjectionCount = 0
        let directModel = AgentMonitorPanelModel(
            snapshot: snapshot(base, connection: confirmedDirect),
            now: now
        )
        require(directModel.isDirectOnlySelectable == false)
        require(directModel.requestConnectionMode(.directOnly, now: now) == false)
        require(directModel.connection.mode == .followOpenUU)
        require(directModel.effectiveSyncStatus == .synced)
        require(directModel.requestConnectionMode(.followOpenUU, now: now))
        require(directModel.connection.mode == .followOpenUU)
        require(directModel.effectiveSyncStatus == .synced)

        // An externally supplied direct_only state must pause rather than claim
        // strict direct sending is active while the capability is blocked.
        var legacyDirectOnly = confirmedDirect
        legacyDirectOnly.mode = .directOnly
        legacyDirectOnly.syncStatus = .synced
        legacyDirectOnly.unavailableReason = nil
        let legacyModel = AgentMonitorPanelModel(
            snapshot: snapshot(base, connection: legacyDirectOnly),
            now: now
        )
        require(legacyModel.isDirectOnlySelectable == false)
        require(legacyModel.effectiveSyncStatus == .pausedUnavailable)
        require(legacyModel.effectiveUnavailableReason?.contains("不可直连") == true)
        require(legacyModel.retrySync(now: now.addingTimeInterval(5)) == false)
        require(legacyModel.effectiveSyncStatus == .pausedUnavailable)
        require(legacyModel.connection.queuedProjectionCount >= 1)
        require(legacyModel.connection.lastRetryAt == now.addingTimeInterval(5))
        require(legacyModel.banner?.message.contains("等待可用直连路径") == true)
        require(legacyModel.requestConnectionMode(.directOnly, now: now.addingTimeInterval(7)) == false)
        require(legacyModel.connection.mode == .directOnly, "rejecting direct_only must not mutate external state")
        require(legacyModel.requestConnectionMode(.followOpenUU, now: now.addingTimeInterval(10)))
        require(legacyModel.connection.mode == .followOpenUU)
        require(legacyModel.connection.syncStatus == .syncing, "queued projection stays syncing until acknowledged")

        var legacyRelayDirectOnly = confirmedRelay
        legacyRelayDirectOnly.mode = .directOnly
        legacyRelayDirectOnly.syncStatus = .synced
        let legacyRelayModel = AgentMonitorPanelModel(
            snapshot: snapshot(base, connection: legacyRelayDirectOnly),
            now: now
        )
        require(legacyRelayModel.effectiveSyncStatus == .pausedUnavailable, "relay path can never satisfy direct_only")
        require(legacyRelayModel.requestConnectionMode(.directOnly, now: now) == false)
        require(legacyRelayModel.connection.mode == .directOnly)

        var staleConnection = base.connection
        staleConnection.heartbeatAckAt = now.addingTimeInterval(-46)
        let staleModel = AgentMonitorPanelModel(
            snapshot: snapshot(base, connection: staleConnection),
            now: now
        )
        require(staleModel.effectiveSyncStatus == .offline)
        require(staleModel.effectiveUnavailableReason?.contains("45 秒") == true)
        require(staleModel.retrySync(now: now) == false)
        require(staleModel.effectiveSyncStatus == .offline)
        require(staleModel.connection.syncStatus == .offline, "retry must not claim a recovered heartbeat")

        var unauthorizedConnection = base.connection
        unauthorizedConnection.syncStatus = .unauthorized
        unauthorizedConnection.heartbeatAckAt = now.addingTimeInterval(-100)
        let unauthorizedModel = AgentMonitorPanelModel(
            snapshot: snapshot(base, connection: unauthorizedConnection),
            now: now
        )
        require(unauthorizedModel.effectiveSyncStatus == .unauthorized)
        require(unauthorizedModel.retrySync(now: now) == false)
        require(unauthorizedModel.effectiveSyncStatus == .unauthorized)
    }

    // MARK: - Notification Revalidation & Revocation

    static func testNotificationRevalidationAndRevocation() {
        let base = AgentMonitorSampleData.snapshot(at: now)
        let approvalReference = base.notifications[0]
        let inputReference = base.notifications[1]
        let model = AgentMonitorPanelModel(snapshot: base, now: now)

        model.selectSection(.sources)
        model.selectGroup(.running)
        model.setSearchText("orca")
        model.setSourceFilter(.orca)
        model.toggleUnreadOnly()
        model.openOverlay(.settings)

        require(model.openNotification(approvalReference, now: now) == .opened(taskID: "task-sample-approval"))
        require(model.selectedSection == .tasks)
        require(model.selectedGroup == .pending)
        require(model.selectedTaskID == "task-sample-approval")
        require(model.searchText.isEmpty)
        require(!model.unreadOnly)
        require(model.sourceFilter == nil)
        require(model.activeOverlay == nil)
        require(model.unreadCount == 1)
        require(!model.isTaskUnread("task-sample-approval"))
        require(model.isTaskUnread("task-sample-input"))

        let resolvedDelta = AgentMonitorDelta(
            streamID: base.streamID,
            rangeID: 1,
            watermark: base.watermark + 1,
            observedAt: now.addingTimeInterval(2),
            sources: [],
            upsertedTasks: [],
            resolvedTaskIDs: ["task-sample-approval"],
            revokedAuthorizationIDs: [],
            connection: nil
        )
        require(model.apply(delta: resolvedDelta, now: now.addingTimeInterval(2)))
        require(model.selectedTaskID == "task-sample-input", "resolved pending request must not stay active")
        require(task("task-sample-approval", in: model.snapshot).resolution == .resolved)
        require(task("task-sample-approval", in: model.snapshot).group == .ended)
        require(model.actionableCount == 1)
        require(model.unreadCount == 1)

        model.selectTask("task-sample-approval")
        let resolvedOutcome = model.openNotification(approvalReference, now: now.addingTimeInterval(3))
        require(resolvedOutcome == .invalidated(reason: .resolved))
        require(model.selectedTaskID == nil, "old notification must not reopen a resolved request")
        require(model.banner?.message.contains("已失效") == true)
        require(model.banner?.message.contains("已解决") == true)
        require(model.supportedLocalActions(for: task("task-sample-approval", in: model.snapshot)).isEmpty)
        require(model.performLocalAction(.muteTask, taskID: "task-sample-approval") == false)

        let revokedModel = AgentMonitorPanelModel(snapshot: base, now: now)
        revokedModel.requestRevokeAuthorization("grant-sample-study")
        require(revokedModel.pendingConfirmation != nil)
        require(!revokedModel.canDismissPanel)
        require(revokedModel.handleEscape())
        require(revokedModel.pendingConfirmation == nil)
        require(!auth("grant-sample-study", in: revokedModel.snapshot).isRevoked)
        require(revokedModel.confirmPendingAction(now: now.addingTimeInterval(1)) == false)
        revokedModel.requestRevokeAuthorization("grant-sample-study")
        require(revokedModel.confirmPendingAction(now: now.addingTimeInterval(1)) == false)
        require(revokedModel.banner?.style == .error)

        var revokeRequest: (id: String, revision: Int)?
        let revokeTime = now.addingTimeInterval(1)
        revokedModel.revokeAuthorizationHandler = { authorization in
            revokeRequest = (authorization.id, authorization.revision)
            let revokedMS = Int(revokeTime.timeIntervalSince1970 * 1_000)
            let grants = grantsJSON([
                grantJSON(
                    id: "grant-sample-study",
                    subject: "observer-study-device",
                    issuer: "host-study-device",
                    revision: 4,
                    status: "revoked",
                    revokedAtMS: revokedMS,
                    revokeReason: "user_revoked",
                    scopes: ["status.read", "codex"]
                ),
                grantJSON(
                    id: "grant-sample-living",
                    subject: "observer-living-device",
                    issuer: "host-living-device",
                    revision: 1,
                    status: "active",
                    scopes: ["status.read"]
                ),
            ])
            let applied = revokedModel.applyHostRuntimeState(
                statusJSON: statusJSON(
                    connected: true,
                    logicalOpen: true,
                    authorized: false,
                    grantState: "revoked",
                    hostAgentEnabled: true
                ),
                grantsJSON: grants,
                pendingJSON: pendingJSON(pending: false),
                now: revokeTime
            )
            return applied ? .success("已撤销测试授权") : .failure("撤销后状态刷新失败")
        }
        revokedModel.requestRevokeAuthorization("grant-sample-study")
        require(revokedModel.confirmPendingAction(now: revokeTime))
        require(revokeRequest?.id == "grant-sample-study")
        require(revokeRequest?.revision == 3, "FFI revoke must receive the original revision")
        let revokedAuth = auth("grant-sample-study", in: revokedModel.snapshot)
        require(revokedAuth.isRevoked)
        require(revokedAuth.revision == 4)
        require(revokedAuth.revokedReason == "user_revoked")
        require(revokedModel.actionableCount == 0)
        require(revokedModel.unreadCount == 0)
        require(task("task-sample-approval", in: revokedModel.snapshot).resolution == .revoked)
        require(task("task-sample-approval", in: revokedModel.snapshot).group == .ended)
        require(task("task-sample-running", in: revokedModel.snapshot).resolution == .active)
        require(auth("grant-sample-living", in: revokedModel.snapshot).isRevoked == false)
        require(revokedModel.openNotification(approvalReference, now: now.addingTimeInterval(2)) == .invalidated(reason: .revoked))
        require(revokedModel.openNotification(inputReference, now: now.addingTimeInterval(2)) == .invalidated(reason: .revoked))
        require(revokedModel.selectedTaskID == nil)

        var changedAuths = base.authorizations
        let studyIndex = changedAuths.firstIndex(where: { $0.id == "grant-sample-study" })!
        changedAuths[studyIndex].revision = 4
        let changedModel = AgentMonitorPanelModel(
            snapshot: snapshot(base, authorizations: changedAuths),
            now: now
        )
        require(
            changedModel.openNotification(approvalReference, now: now)
                == .invalidated(reason: .authorizationChanged)
        )

        var expiredAuths = base.authorizations
        let expiredIndex = expiredAuths.firstIndex(where: { $0.id == "grant-sample-study" })!
        expiredAuths[expiredIndex].expiresAt = now.addingTimeInterval(-1)
        let expiredModel = AgentMonitorPanelModel(
            snapshot: snapshot(base, authorizations: expiredAuths),
            now: now
        )
        require(expiredModel.actionableCount == 0)
        require(expiredModel.unreadCount == 0)
        require(
            expiredModel.openNotification(approvalReference, now: now)
                == .invalidated(reason: .authorizationExpired)
        )

        let nonActionableReference = AgentMonitorNotificationReference(
            dedupeKey: "non-actionable",
            taskID: "task-sample-approval",
            kind: .waiting,
            createdAt: now,
            actionable: false,
            authorizationID: "grant-sample-study",
            authorizationRevision: 3
        )
        let nonActionableModel = AgentMonitorPanelModel(snapshot: base, now: now)
        require(
            nonActionableModel.openNotification(nonActionableReference, now: now)
                == .invalidated(reason: .notActionable)
        )

        let missingReference = AgentMonitorNotificationReference(
            dedupeKey: "missing",
            taskID: "missing-task",
            kind: .waiting,
            createdAt: now,
            actionable: true,
            authorizationID: "grant-sample-study",
            authorizationRevision: 3
        )
        let missingModel = AgentMonitorPanelModel(snapshot: base, now: now)
        require(
            missingModel.openNotification(missingReference, now: now)
                == .invalidated(reason: .missingTask)
        )
    }

    // MARK: - Delta Guards, Staleness & Snapshot Rebuild

    static func testDeltaAndStalenessGuards() {
        let base = AgentMonitorSampleData.snapshot(at: now)
        let model = AgentMonitorPanelModel(snapshot: base, now: now)
        let approvalBase = task("task-sample-approval", in: base)

        let resolveDelta = AgentMonitorDelta(
            streamID: base.streamID,
            rangeID: 1,
            watermark: base.watermark + 1,
            observedAt: now.addingTimeInterval(5),
            sources: [],
            upsertedTasks: [],
            resolvedTaskIDs: ["task-sample-approval"],
            revokedAuthorizationIDs: [],
            connection: nil
        )
        require(model.apply(delta: resolveDelta, now: now.addingTimeInterval(5)))
        require(model.lastAppliedRangeID == 1)
        require(model.snapshot.watermark == base.watermark + 1)
        require(model.actionableCount == 1)
        require(model.unreadCount == 1)

        let duplicateRange = AgentMonitorDelta(
            streamID: base.streamID,
            rangeID: 1,
            watermark: base.watermark + 2,
            observedAt: now.addingTimeInterval(6),
            sources: [],
            upsertedTasks: [],
            resolvedTaskIDs: [],
            revokedAuthorizationIDs: [],
            connection: nil
        )
        require(model.apply(delta: duplicateRange, now: now.addingTimeInterval(6)) == false)
        require(model.snapshot.watermark == base.watermark + 1)

        let gapDelta = AgentMonitorDelta(
            streamID: base.streamID,
            rangeID: 3,
            watermark: base.watermark + 3,
            observedAt: now.addingTimeInterval(7),
            sources: [],
            upsertedTasks: [],
            resolvedTaskIDs: [],
            revokedAuthorizationIDs: [],
            connection: nil
        )
        require(model.apply(delta: gapDelta, now: now.addingTimeInterval(7)) == false)
        require(model.requiresSnapshotRebuild)
        require(model.snapshot.watermark == base.watermark + 1)
        require(model.banner?.message.contains("缺口") == true)

        let whileGap = AgentMonitorDelta(
            streamID: base.streamID,
            rangeID: 2,
            watermark: base.watermark + 2,
            observedAt: now.addingTimeInterval(8),
            sources: [],
            upsertedTasks: [],
            resolvedTaskIDs: [],
            revokedAuthorizationIDs: [],
            connection: nil
        )
        require(model.apply(delta: whileGap, now: now.addingTimeInterval(8)) == false)
        require(model.snapshot.watermark == base.watermark + 1)

        let staleSnapshot = snapshot(base, watermark: base.watermark - 10)
        require(model.apply(snapshot: staleSnapshot, now: now.addingTimeInterval(9)) == false)
        require(model.snapshot.watermark == base.watermark + 1)

        let rebuiltSnapshot = snapshot(
            base,
            watermark: base.watermark + 100,
            streamID: base.streamID
        )
        require(model.apply(snapshot: rebuiltSnapshot, now: now.addingTimeInterval(10)))
        require(!model.requiresSnapshotRebuild)
        require(model.lastAppliedRangeID == 0)

        let firstAfterRebuild = AgentMonitorDelta(
            streamID: base.streamID,
            rangeID: 5,
            watermark: base.watermark + 101,
            observedAt: now.addingTimeInterval(11),
            sources: [],
            upsertedTasks: [],
            resolvedTaskIDs: [],
            revokedAuthorizationIDs: [],
            connection: nil
        )
        require(model.apply(delta: firstAfterRebuild, now: now.addingTimeInterval(11)))
        require(model.lastAppliedRangeID == 5)

        let wrongStream = AgentMonitorDelta(
            streamID: "other-stream",
            rangeID: 6,
            watermark: base.watermark + 200,
            observedAt: now.addingTimeInterval(12),
            sources: [],
            upsertedTasks: [],
            resolvedTaskIDs: [],
            revokedAuthorizationIDs: [],
            connection: nil
        )
        require(model.apply(delta: wrongStream, now: now.addingTimeInterval(12)) == false)

        let replayResolved = makeTask(base: approvalBase, actionable: true, resolution: .active)
        let replayDelta = AgentMonitorDelta(
            streamID: base.streamID,
            rangeID: 6,
            watermark: base.watermark + 102,
            observedAt: now.addingTimeInterval(13),
            sources: [],
            upsertedTasks: [replayResolved],
            resolvedTaskIDs: [],
            revokedAuthorizationIDs: [],
            connection: nil
        )
        require(model.apply(delta: replayDelta, now: now.addingTimeInterval(13)))
        let afterReplay = task("task-sample-approval", in: model.snapshot)
        require(afterReplay.resolution == .resolved, "replay must not resurrect a resolved request")
        require(afterReplay.actionable == false)
        require(model.actionableCount == 1, "only input task remains actionable")

        let newWaiting = makeTask(
            base: approvalBase,
            id: "task-sample-new-waiting",
            projectAlias: "示例项目 G",
            sessionAlias: "会话 08",
            phase: .waitingInput,
            waitReason: .userInput,
            replaceWaitReason: true,
            actionable: true,
            authorizationID: "grant-sample-living",
            authorizationRevision: 1
        )
        let newTaskDelta = AgentMonitorDelta(
            streamID: base.streamID,
            rangeID: 7,
            watermark: base.watermark + 103,
            observedAt: now.addingTimeInterval(14),
            sources: [],
            upsertedTasks: [newWaiting],
            resolvedTaskIDs: [],
            revokedAuthorizationIDs: [],
            connection: nil
        )
        require(model.apply(delta: newTaskDelta, now: now.addingTimeInterval(14)))
        require(model.actionableCount == 2)
        require(model.isTaskUnread("task-sample-new-waiting"), "new actionable task must become unread")

        let revokeDelta = AgentMonitorDelta(
            streamID: base.streamID,
            rangeID: 8,
            watermark: base.watermark + 104,
            observedAt: now.addingTimeInterval(15),
            sources: [],
            upsertedTasks: [],
            resolvedTaskIDs: [],
            revokedAuthorizationIDs: ["grant-sample-living"],
            connection: nil
        )
        require(model.apply(delta: revokeDelta, now: now.addingTimeInterval(15)))
        require(auth("grant-sample-living", in: model.snapshot).isRevoked)
        require(task("task-sample-new-waiting", in: model.snapshot).resolution == .revoked)
        require(model.actionableCount == 1, "unrelated study grant keeps its pending input task")
        require(model.unreadCount == 1)

        let staleDelta = AgentMonitorDelta(
            streamID: base.streamID,
            rangeID: 9,
            watermark: base.watermark + 105,
            observedAt: now.addingTimeInterval(16),
            sources: [],
            upsertedTasks: [newWaiting],
            resolvedTaskIDs: [],
            revokedAuthorizationIDs: [],
            connection: nil
        )
        require(model.apply(delta: staleDelta, now: now.addingTimeInterval(16)))
        require(task("task-sample-new-waiting", in: model.snapshot).resolution == .revoked)
        require(model.actionableCount == 1)

        // A resolved task whose phase is not waiting for action must not be
        // revived by a replayed upsert either.
        let runningBase = task("task-sample-running", in: base)
        let runningModel = AgentMonitorPanelModel(snapshot: base, now: now)
        let resolveRunning = AgentMonitorDelta(
            streamID: base.streamID,
            rangeID: 1,
            watermark: base.watermark + 1,
            observedAt: now.addingTimeInterval(20),
            sources: [],
            upsertedTasks: [],
            resolvedTaskIDs: ["task-sample-running"],
            revokedAuthorizationIDs: [],
            connection: nil
        )
        require(runningModel.apply(delta: resolveRunning, now: now.addingTimeInterval(20)))
        require(task("task-sample-running", in: runningModel.snapshot).resolution == .resolved)
        let replayedRunning = makeTask(base: runningBase, actionable: true, resolution: .active)
        let replayRunningDelta = AgentMonitorDelta(
            streamID: base.streamID,
            rangeID: 2,
            watermark: base.watermark + 2,
            observedAt: now.addingTimeInterval(21),
            sources: [],
            upsertedTasks: [replayedRunning],
            resolvedTaskIDs: [],
            revokedAuthorizationIDs: [],
            connection: nil
        )
        require(runningModel.apply(delta: replayRunningDelta, now: now.addingTimeInterval(21)))
        let afterRunningReplay = task("task-sample-running", in: runningModel.snapshot)
        require(afterRunningReplay.resolution == .resolved, "replay must not resurrect resolved non-waiting task")
        require(afterRunningReplay.actionable == false)
    }

    // MARK: - State Preservation, Overlays, Lock & Actions

    static func testStatePreservationOverlaysAndLock() {
        let base = AgentMonitorSampleData.snapshot(at: now)
        let model = AgentMonitorPanelModel(snapshot: base, now: now)

        model.selectSection(.tasks)
        model.selectGroup(.running)
        model.selectTask("task-sample-running")
        model.setSearchText("示例")
        model.setSourceFilter(.orca)
        model.toggleUnreadOnly()

        model.openOverlay(.settings)
        require(model.isInteractionBusy)
        require(!model.canDismissPanel)
        require(model.handleEscape(), "Escape first closes child overlay")
        require(model.activeOverlay == nil)
        require(model.selectedSection == .tasks)
        require(model.selectedGroup == .running)
        require(model.selectedTaskID == "task-sample-running")
        require(model.searchText == "示例")
        require(model.sourceFilter == .orca)
        require(model.unreadOnly)
        require(!model.handleEscape(), "Escape without child interaction dismisses panel")

        model.requestRevokeAuthorization("grant-sample-living")
        require(!model.canDismissPanel)
        require(model.handleEscape(), "Escape cancels confirmation without revoking")
        require(model.pendingConfirmation == nil)
        require(!auth("grant-sample-living", in: model.snapshot).isRevoked)
        require(model.selectedTaskID == "task-sample-running")

        model.markPanelHidden(now: now.addingTimeInterval(20))
        require(model.lastPanelHiddenAt == now.addingTimeInterval(20))
        let hiddenDelta = AgentMonitorDelta(
            streamID: base.streamID,
            rangeID: 1,
            watermark: base.watermark + 1,
            observedAt: now.addingTimeInterval(21),
            sources: [],
            upsertedTasks: [],
            resolvedTaskIDs: ["task-sample-completed"],
            revokedAuthorizationIDs: [],
            connection: nil
        )
        require(model.apply(delta: hiddenDelta, now: now.addingTimeInterval(21)))
        model.tick(now: now.addingTimeInterval(22))
        model.handlePanelBecameVisible()
        require(model.lastPanelHiddenAt == nil)
        require(model.selectedSection == .tasks)
        require(model.selectedGroup == .running)
        require(model.selectedTaskID == "task-sample-running")
        require(model.searchText == "示例")
        require(model.sourceFilter == .orca)
        require(model.unreadOnly)
        require(task("task-sample-completed", in: model.snapshot).resolution == .resolved)

        model.clearTaskFilters()
        model.selectGroup(.pending)
        model.selectTask("task-sample-input")
        model.openOverlay(.sourceDetail(.codex))
        model.setScreenLocked(true, now: now.addingTimeInterval(30))
        require(model.shouldObscureContent)
        require(model.pendingConfirmation == nil)
        require(model.activeOverlay == nil, "lock screen must close child overlays")
        require(model.selectedTaskID == "task-sample-input", "selection survives lock for in-place restore")

        let lockDelta = AgentMonitorDelta(
            streamID: base.streamID,
            rangeID: 2,
            watermark: base.watermark + 2,
            observedAt: now.addingTimeInterval(31),
            sources: [],
            upsertedTasks: [],
            resolvedTaskIDs: ["task-sample-input"],
            revokedAuthorizationIDs: [],
            connection: nil
        )
        require(model.apply(delta: lockDelta, now: now.addingTimeInterval(31)))
        require(model.shouldObscureContent, "monitoring state keeps updating behind privacy shield")
        require(task("task-sample-input", in: model.snapshot).resolution == .resolved)
        require(model.unreadCount == 1)
        require(model.isTaskUnread("task-sample-approval"))

        model.setScreenLocked(false, now: now.addingTimeInterval(40))
        require(!model.shouldObscureContent)
        require(model.lastUnlockRevalidationAt == now.addingTimeInterval(40))
        let staleReference = base.notifications[1]
        require(
            model.openNotification(staleReference, now: now.addingTimeInterval(41))
                == .invalidated(reason: .resolved)
        )
        require(model.selectedTaskID != "task-sample-input")

        var disableCallbacks = 0
        model.onDisableMonitoringRequested = { disableCallbacks += 1 }
        model.requestDisableMonitoring()
        require(model.pendingConfirmation == .disableMonitoring)
        model.cancelPendingAction()
        require(disableCallbacks == 0)
        model.requestDisableMonitoring()
        require(model.confirmPendingAction(now: now.addingTimeInterval(50)))
        require(disableCallbacks == 1)
        require(model.pendingConfirmation == nil)
        require(model.banner == nil)
        model.prepareForDisable()
        require(model.activeOverlay == nil && model.pendingConfirmation == nil)

        testPanelLifecycleAndRemoteFocus()
    }

    static func testPanelLifecycleAndRemoteFocus() {
        typealias Policy = AgentMonitorPanelLifecyclePolicy
        let currentPID: Int32 = 4_242
        let currentBundle = "ren.onekb.openuu"

        require(
            !Policy.shouldDismissForApplicationActivation(
                activatedPID: currentPID,
                currentPID: currentPID,
                activatedBundleIdentifier: currentBundle,
                currentBundleIdentifier: currentBundle
            ),
            "same OpenUU process activation must not dismiss the monitor panel"
        )
        require(
            !Policy.shouldDismissForApplicationActivation(
                activatedPID: 5_151,
                currentPID: currentPID,
                activatedBundleIdentifier: "ren.onekb.openuu.dockproxy.chat.g1",
                currentBundleIdentifier: currentBundle
            ),
            "OpenUUProxy remote-window activation must not dismiss the monitor panel"
        )
        require(
            Policy.shouldDismissForApplicationActivation(
                activatedPID: 6_161,
                currentPID: currentPID,
                activatedBundleIdentifier: "com.apple.Safari",
                currentBundleIdentifier: currentBundle
            ),
            "unrelated application activation must still dismiss the panel"
        )
        require(
            Policy.shouldDismissForApplicationActivation(
                activatedPID: 6_162,
                currentPID: currentPID,
                activatedBundleIdentifier: nil,
                currentBundleIdentifier: currentBundle
            ),
            "unidentified other process activation must still dismiss the panel"
        )

        let panelFrame = CGRect(x: 947, y: 300, width: 620, height: 680)
        let statusButtonRect = CGRect(x: 1600, y: 1030, width: 28, height: 24)
        require(
            !Policy.shouldDismissForGlobalOutsideClick(
                clickLocation: CGPoint(x: 1000, y: 500),
                panelFrame: panelFrame,
                statusButtonRect: statusButtonRect
            ),
            "clicks inside the panel must not dismiss it"
        )
        require(
            !Policy.shouldDismissForGlobalOutsideClick(
                clickLocation: CGPoint(x: 1614, y: 1042),
                panelFrame: panelFrame,
                statusButtonRect: statusButtonRect
            ),
            "clicks on the status item must be left to the status action"
        )
        require(
            Policy.shouldDismissForGlobalOutsideClick(
                clickLocation: CGPoint(x: 200, y: 200),
                panelFrame: panelFrame,
                statusButtonRect: statusButtonRect
            ),
            "clicks elsewhere on the desktop or another app must dismiss the panel"
        )
        require(
            Policy.shouldDismissForGlobalOutsideClick(
                clickLocation: CGPoint(x: 1000, y: 1000),
                panelFrame: panelFrame,
                statusButtonRect: nil
            ),
            "outside clicks must still dismiss when status geometry is unavailable"
        )

        let macosAppRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let controllerSource = try? String(
            contentsOfFile: macosAppRoot
                .appendingPathComponent("Sources/OpenUUApp/Views/AgentMonitorPanel/AgentMonitorPanelController.swift")
                .path,
            encoding: .utf8
        )
        require(controllerSource != nil, "must inspect panel controller source")
        require(
            controllerSource?.contains("didResignKeyNotification") == false,
            "programmatic key-window changes must not dismiss the monitor panel"
        )
        require(
            controllerSource?.contains(".resignKey") == false,
            "legacy resign-key dismissal must stay removed"
        )
        require(controllerSource?.contains("panel.level = .floating") == true)
        require(controllerSource?.contains("panel.hidesOnDeactivate = false") == true)
        require(controllerSource?.contains("requestDismiss(reason: .outsideClick)") == true)
        require(controllerSource?.contains("requestDismiss(reason: .outsideApplication)") == true)
        require(controllerSource?.contains("panel?.orderFrontRegardless()") == true)
        require(controllerSource?.contains("addGlobalMonitorForEvents") == true)
        require(controllerSource?.contains("removeGlobalEventMonitor") == true)
        require(controllerSource?.contains("masksToBounds = true") == true)
        require(controllerSource?.contains("cornerRadius = AgentMonitorPanelLayout.cornerRadius") == true)
        require(
            controllerSource?.contains("hosting.sizingOptions = []") == true,
            "hosting view sizing must remain owned by the fixed panel frame"
        )
        require(
            controllerSource?.contains("inputModality.recordPointerInteraction()") == true
                && controllerSource?.contains("inputModality.recordKeyDown(keyCode: event.keyCode)") == true,
            "pointer and keyboard focus modalities must be tracked separately"
        )

        let panelViewSource = try? String(
            contentsOfFile: macosAppRoot
                .appendingPathComponent("Sources/OpenUUApp/Views/AgentMonitorPanel/AgentMonitorPanelView.swift")
                .path,
            encoding: .utf8
        )
        require(panelViewSource != nil, "must inspect panel root view source")
        require(
            panelViewSource?.contains("RoundedRectangle(") == true
                && panelViewSource?.contains("cornerRadius: AgentMonitorPanelLayout.cornerRadius") == true,
            "root panel content must be clipped to the rounded glass boundary"
        )
        require(
            panelViewSource?.contains(".focusEffectDisabled(!inputModality.showsKeyboardFocus)") == true,
            "pointer clicks must not leave a native focus effect behind"
        )

        let appSource = try? String(
            contentsOfFile: macosAppRoot
                .appendingPathComponent("Sources/OpenUUApp/App/OpenUUApp.swift")
                .path,
            encoding: .utf8
        )
        require(appSource != nil, "must inspect app coordinator source")
        require(appSource?.contains("isAgentMonitorPanelVisible") == true)
        require(appSource?.contains("noteAgentMonitorPanelPresented") == true)
        require(appSource?.contains("win is AgentMonitorPanel") == true)

        let entrySource = try? String(
            contentsOfFile: macosAppRoot
                .appendingPathComponent("Sources/OpenUUApp/App/AgentMonitorEntryController.swift")
                .path,
            encoding: .utf8
        )
        require(entrySource != nil, "must inspect entry controller source")
        require(entrySource?.contains("var isPanelVisible: Bool") == true)
        require(entrySource?.contains("noteAgentMonitorPanelPresented") == true)
    }

    // MARK: - Empty Runtime, Launch Gate & FFI Integration Model

    static func testWaitingForRuntimeAndLaunchGate() {
        let empty = AgentMonitorSnapshot.waitingForRuntime(now: now)
        require(empty.streamID.isEmpty)
        require(empty.watermark == 0)
        require(empty.tasks.isEmpty)
        require(empty.authorizations.isEmpty)
        require(empty.notifications.isEmpty)
        require(empty.sources.count == 14)
        require(empty.sources.allSatisfy { $0.status == .unknown })
        require(empty.connection.syncStatus == .offline)
        require(empty.connection.heartbeatAckAt == nil)
        require(empty.connection.runtimeObservation == nil)
        require(!empty.connection.isAgentRelayByteCountMeasured)
        require(empty.connection.unavailableReason?.contains("尚未连接") == true)

        let model = AgentMonitorPanelModel(snapshot: empty, now: now)
        require(model.actionableCount == 0)
        require(model.unreadCount == 0)
        require(model.sourceCoverage.count == 14)
        require(model.sourceCoverage.allSatisfy { $0.status == .unknown })
        require(model.sourceCoverageSummary.unknownCount == 14)
        require(model.sourceCoverageSummary.availableCount == 0)
        require(model.effectiveSyncStatus == .offline)
        require(model.effectiveUnavailableReason == "尚未连接 Agent 监控")
        require(!model.isDirectOnlySelectable)
        require(model.snapshot.tasks.isEmpty, "production entry must never load sample tasks")

        require(
            !AgentMonitorEntryPreferences.launchRequestsEnable(
                arguments: ["OpenUU"],
                environment: [:]
            ),
            "launch flag must stay explicit; fresh-install default is tested in entry preferences"
        )
        require(
            AgentMonitorEntryPreferences.launchRequestsEnable(
                arguments: ["OpenUU", "--enable-agent-monitor"],
                environment: [:]
            )
        )
        require(
            AgentMonitorEntryPreferences.launchRequestsEnable(
                arguments: ["OpenUU"],
                environment: ["OPENUU_AGENT_MONITOR": "1"]
            )
        )
        require(
            AgentMonitorEntryPreferences.launchRequestsEnable(
                arguments: ["OpenUU"],
                environment: ["OPENUU_AGENT_MONITOR": "true"]
            )
        )
        require(
            !AgentMonitorEntryPreferences.launchRequestsEnable(
                arguments: ["OpenUU"],
                environment: ["OPENUU_AGENT_MONITOR": "0"]
            )
        )
        require(
            !AgentMonitorEntryPreferences.launchRequestsOpenPanel(
                arguments: ["OpenUU"],
                environment: [:]
            ),
            "panel QA entry must stay inert unless explicitly requested"
        )
        require(
            AgentMonitorEntryPreferences.launchRequestsOpenPanel(
                arguments: ["OpenUU", "--open-agent-monitor-panel"],
                environment: [:]
            )
        )
        require(
            AgentMonitorEntryPreferences.launchRequestsOpenPanel(
                arguments: ["OpenUU"],
                environment: ["OPENUU_AGENT_MONITOR_OPEN_PANEL": "1"]
            )
        )
        require(
            !AgentMonitorEntryPreferences.launchRequestsOpenPanel(
                arguments: ["OpenUU"],
                environment: ["OPENUU_AGENT_MONITOR_OPEN_PANEL": "0"]
            )
        )

        let entrySourcePath = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/OpenUUApp/App/AgentMonitorEntryController.swift")
            .path
        let entrySource = try? String(contentsOfFile: entrySourcePath, encoding: .utf8)
        require(entrySource != nil, "must be able to inspect production entry source")
        require(
            entrySource?.contains("AgentMonitorSampleData") == false,
            "production entry must not reference sample projection"
        )
        require(
            entrySource?.contains("AgentMonitorSnapshot.waitingForRuntime") == true,
            "production entry must construct empty runtime state"
        )

        let panelDirectory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/OpenUUApp/Views/AgentMonitorPanel")
        let glassSource = try? String(
            contentsOfFile: panelDirectory.appendingPathComponent("SystemGlassBackground.swift").path,
            encoding: .utf8
        )
        require(glassSource != nil, "must be able to inspect the panel glass source")
        require(
            glassSource?.contains("NSGlassEffectView") == false
                && glassSource?.contains(".glassEffect(") == false,
            "panel must use clean opaque native background instead of Liquid Glass"
        )
        require(
            glassSource?.contains("NSColor.white") == true,
            "panel must use crisp native white background in Light mode"
        )
        let controllerSource = try? String(
            contentsOfFile: panelDirectory.appendingPathComponent("AgentMonitorPanelController.swift").path,
            encoding: .utf8
        )
        require(
            controllerSource?.contains("AgentMonitorPanelGlassHostView") == true,
            "panel controller must wrap hosting view in AgentMonitorPanelGlassHostView"
        )
        require(
            controllerSource?.contains("lockedPanelSize") == true
                && glassSource?.contains("intrinsicContentSize") == true,
            "panel controller and glass host must lock panel dimensions against SwiftUI/AppKit size drift"
        )
        let panelSource = try? String(
            contentsOfFile: panelDirectory.appendingPathComponent("AgentMonitorPanelView.swift").path,
            encoding: .utf8
        )
        require(panelSource != nil, "must be able to inspect the panel root view")
        require(
            panelSource?.contains("mainTintOpacity") == false,
            "panel root must not overlay the old opaque main tint"
        )
        require(
            panelSource?.contains("if let banner = model.banner") == false,
            "top runtime status banner must stay removed from Agent Monitor panel header"
        )
        let runtimeCoordinatorSource = try? String(
            contentsOfFile: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/OpenUUApp/App/AgentMonitorRuntimeCoordinator.swift")
                .path,
            encoding: .utf8
        )
        require(
            runtimeCoordinatorSource?.contains("已同步真实任务状态投影") == false,
            "runtime coordinator must not emit top projection sync count banners"
        )

        let frameJSON = """
        {"protocol_version":1,"frame_id":"f-1","sequence":7,"subscription_id":"sub-1","frame_tag":11,"frame_protobuf_b64":"AA=="}
        """
        let frame = AgentMonitorRuntimePayloadCodec.decodeFrame(frameJSON)
        require(frame?.frameTag == 11)
        require(frame?.subscriptionID == "sub-1")
        require(frame?.sequence == 7)
        require(AgentMonitorRuntimePayloadCodec.decodeFrame("{not-json") == nil)
    }

    static func testRuntimePayloadMappingAndActions() {
        let nowMS = Int(now.timeIntervalSince1970 * 1_000)
        let expiresMS = nowMS + 3_600_000
        let activeGrant = grantJSON(
            id: "grant-live-1",
            subject: "observer-device-12345678",
            issuer: "host-local-device",
            revision: 1,
            scopes: ["status.read", "codex"],
            issuedAtMS: nowMS,
            expiresAtMS: expiresMS,
            hostGeneration: 2
        )
        let hostPendingStatus = statusJSON(
            connected: true,
            logicalOpen: true,
            authorized: false,
            grantState: "none",
            pendingSubscription: true,
            hostAgentEnabled: true,
            helloReceived: true,
            hostGeneration: 2,
            outboxPending: 2,
            linkMode: "lan",
            linkTransport: "quic",
            rttMS: 7,
            physicalLAN: true,
            negotiatedVersion: 1,
            negotiatedFeatures: 15
        )
        let pending = pendingJSON(
            pending: true,
            subject: "observer-device-12345678",
            mask: 15,
            scopes: ["status.read", "codex", "orca", "claude", "antigravity"],
            expectedRevision: 0,
            expiresAtMS: expiresMS
        )

        let model = AgentMonitorPanelModel(
            snapshot: AgentMonitorSnapshot.waitingForRuntime(now: now),
            now: now
        )
        require(
            model.applyHostRuntimeState(
                statusJSON: hostPendingStatus,
                grantsJSON: grantsJSON([activeGrant]),
                pendingJSON: pending,
                now: now
            )
        )
        require(model.hostRuntimeObservation?.role == .host)
        require(model.hostRuntimeObservation?.status.hostGeneration == 2)
        require(model.connection.runtimeObservation?.role == .host)
        require(model.connection.syncStatus == .unauthorized)
        require(model.connection.unavailableReason?.contains("批准") == true)
        require(model.connection.verifiedPath == .lanDirect)
        require(model.connection.heartbeatAckAt == nil)
        require(model.connection.queuedProjectionCount == 2)
        require(!model.connection.isAgentRelayByteCountMeasured)
        require(model.connection.agentRelayBytes == 0)
        require(model.snapshot.tasks.isEmpty)
        require(model.sourceCoverage.count == 14)
        require(model.sourceCoverage.allSatisfy { $0.status == .unknown })
        require(model.pendingHostSubscription?.subjectDeviceID == "observer-device-12345678")
        require(model.pendingHostSubscription?.sourceSummary == "Codex、Orca、Claude Code、Antigravity")
        require(model.pendingHostSubscription?.expectedRevision == 0)
        require(model.pendingHostSubscription?.scopeSummary.contains("status.read") == true)

        let mapped = auth("grant-live-1", in: model.snapshot)
        require(mapped.runtimeRole == .host)
        require(mapped.deviceAlias == "设备 observer")
        require(mapped.hostAlias == "本机 OpenUU Host")
        require(mapped.revision == 1)
        require(mapped.scopes == ["status.read", "codex"])
        require(mapped.isValid(at: now))

        var approvedSubject: String?
        model.approvePendingSubscriptionHandler = { request in
            approvedSubject = request.subjectDeviceID
            let applied = model.applyHostRuntimeState(
                statusJSON: statusJSON(
                    connected: true,
                    logicalOpen: true,
                    authorized: true,
                    grantState: "active",
                    pendingSubscription: false,
                    hostAgentEnabled: true,
                    helloReceived: true,
                    hostGeneration: 2,
                    outboxPending: 0,
                    linkMode: "wan_direct",
                    linkTransport: "quic",
                    rttMS: 11,
                    physicalLAN: false,
                    negotiatedVersion: 1,
                    negotiatedFeatures: 15
                ),
                grantsJSON: grantsJSON([activeGrant]),
                pendingJSON: pendingJSON(pending: false),
                now: now.addingTimeInterval(1)
            )
            return applied ? .success("已批准测试订阅") : .failure("批准后状态刷新失败")
        }
        require(model.approvePendingSubscription())
        require(approvedSubject == "observer-device-12345678")
        require(model.pendingHostSubscription == nil)
        require(model.connection.syncStatus == .synced)
        require(model.connection.verifiedPath == .directPeerToPeer)
        require(model.banner?.style == .info)
        require(model.banner?.message == "已批准测试订阅")

        let rejectModel = AgentMonitorPanelModel(
            snapshot: AgentMonitorSnapshot.waitingForRuntime(now: now),
            now: now
        )
        require(
            rejectModel.applyHostRuntimeState(
                statusJSON: statusJSON(
                    connected: true,
                    logicalOpen: true,
                    authorized: false,
                    grantState: "none",
                    pendingSubscription: true,
                    hostAgentEnabled: true,
                    helloReceived: true
                ),
                grantsJSON: grantsJSON([]),
                pendingJSON: pending,
                now: now
            )
        )
        require(rejectModel.pendingHostSubscription != nil)
        rejectModel.rejectPendingSubscriptionHandler = { _ in
            .failure("拒绝失败测试")
        }
        require(!rejectModel.rejectPendingSubscription())
        require(rejectModel.pendingHostSubscription != nil, "failed reject must keep pending request")
        require(rejectModel.banner?.style == .error)
        rejectModel.rejectPendingSubscriptionHandler = { _ in
            let applied = rejectModel.applyHostRuntimeState(
                statusJSON: statusJSON(
                    connected: true,
                    logicalOpen: true,
                    authorized: false,
                    grantState: "none",
                    pendingSubscription: false,
                    hostAgentEnabled: true,
                    helloReceived: true
                ),
                grantsJSON: grantsJSON([]),
                pendingJSON: pendingJSON(pending: false),
                now: now.addingTimeInterval(2)
            )
            return applied ? .success("已拒绝测试订阅") : .failure("拒绝后状态刷新失败")
        }
        require(rejectModel.rejectPendingSubscription())
        require(rejectModel.pendingHostSubscription == nil)
        require(rejectModel.connection.syncStatus == .unauthorized)

        var refreshCalls = 0
        rejectModel.refreshRuntimeHandler = {
            refreshCalls += 1
            return .failure("运行时状态：离线")
        }
        require(rejectModel.retrySync(now: now.addingTimeInterval(5)) == false)
        require(refreshCalls == 1)
        require(rejectModel.effectiveSyncStatus == .unauthorized)
        require(rejectModel.requestConnectionMode(.directOnly, now: now.addingTimeInterval(6)) == false)
        require(rejectModel.connection.mode == .followOpenUU)

        var revokeFailureSeen = false
        model.revokeAuthorizationHandler = { _ in
            revokeFailureSeen = true
            return .failure("模拟撤销失败")
        }
        model.requestRevokeAuthorization("grant-live-1")
        require(!model.confirmPendingAction(now: now.addingTimeInterval(3)))
        require(revokeFailureSeen)
        require(!auth("grant-live-1", in: model.snapshot).isRevoked)
        require(model.banner?.style == .error)

        let revokeTime = now.addingTimeInterval(4)
        let revokeMS = Int(revokeTime.timeIntervalSince1970 * 1_000)
        model.revokeAuthorizationHandler = { authorization in
            require(authorization.id == "grant-live-1")
            require(authorization.revision == 1, "revoke must use exact current grant revision")
            let revokedGrant = grantJSON(
                id: "grant-live-1",
                subject: "observer-device-12345678",
                issuer: "host-local-device",
                revision: 2,
                status: "revoked",
                revokedAtMS: revokeMS,
                revokeReason: "user_revoked",
                scopes: ["status.read", "codex"],
                issuedAtMS: nowMS,
                expiresAtMS: expiresMS,
                hostGeneration: 2
            )
            let applied = model.applyHostRuntimeState(
                statusJSON: statusJSON(
                    connected: false,
                    logicalOpen: false,
                    authorized: false,
                    grantState: "revoked",
                    hostAgentEnabled: true,
                    hostGeneration: 2
                ),
                grantsJSON: grantsJSON([revokedGrant]),
                pendingJSON: pendingJSON(pending: false),
                now: revokeTime
            )
            return applied ? .success("已撤销测试授权") : .failure("撤销后状态刷新失败")
        }
        model.requestRevokeAuthorization("grant-live-1")
        require(model.confirmPendingAction(now: revokeTime))
        let revoked = auth("grant-live-1", in: model.snapshot)
        require(revoked.isRevoked)
        require(revoked.revision == 2)
        require(revoked.revokedReason == "user_revoked")
        require(model.banner?.style == .info)

        let snapshotBeforeMalformed = model.snapshot
        require(
            !model.applyHostRuntimeState(
                statusJSON: "{malformed",
                grantsJSON: nil,
                pendingJSON: nil,
                now: now.addingTimeInterval(5)
            )
        )
        require(model.snapshot == snapshotBeforeMalformed)
        require(model.banner?.style == .error)

        let observerModel = AgentMonitorPanelModel(
            snapshot: AgentMonitorSnapshot.waitingForRuntime(now: now),
            now: now
        )
        observerModel.observerTarget = " 10.0.0.2 "
        observerModel.observerPortText = "39481"
        observerModel.observerPIN = "654321"
        observerModel.observerSubscriptionID = "agent-test-1"
        var capturedRequest: AgentMonitorObserverConnectionRequest?
        observerModel.connectObserverHandler = { request in
            capturedRequest = request
            return .success("已发起测试连接")
        }
        require(observerModel.requestObserverConnection(now: now))
        require(capturedRequest?.target == "10.0.0.2")
        require(capturedRequest?.port == 39481)
        require(capturedRequest?.pin == "654321")
        require(capturedRequest?.subscriptionID == "agent-test-1")
        require(observerModel.observerPIN.isEmpty, "PIN must be cleared immediately after submission")
        require(observerModel.observerConnectionRequestedAt == now)
        let encodedObserverSnapshot = try! JSONEncoder()
            .encode(observerModel.snapshot)
        let encodedObserverJSON = String(decoding: encodedObserverSnapshot, as: UTF8.self)
        require(!encodedObserverJSON.contains("654321"), "PIN must never enter the snapshot model")

        let observerGrant = grantJSON(
            id: "observer-grant-1",
            subject: "local-observer-123",
            issuer: "remote-host-abc",
            revision: 1,
            scopes: ["status.read", "claude"],
            issuedAtMS: nowMS,
            expiresAtMS: expiresMS
        )
        let observerStatus = statusJSON(
            connected: true,
            logicalOpen: true,
            authorized: true,
            grantState: "active",
            pendingSubscription: false,
            hostAgentEnabled: false,
            helloReceived: false,
            helloAckAccepted: true,
            hostGeneration: 1,
            outboxPending: 0,
            subscriptionID: "agent-test-1",
            linkMode: "wan_direct",
            linkTransport: "quic",
            rttMS: 18,
            physicalLAN: false,
            negotiatedVersion: 1,
            negotiatedFeatures: 15
        )
        require(
            observerModel.applyObserverRuntimeState(
                statusJSON: observerStatus,
                grantsJSON: grantsJSON([observerGrant]),
                now: now.addingTimeInterval(1)
            )
        )
        require(observerModel.connection.runtimeObservation?.role == .observer)
        require(observerModel.connection.syncStatus == .synced)
        require(observerModel.connection.verifiedPath == .directPeerToPeer)
        require(observerModel.connection.heartbeatAckAt == nil)
        require(!observerModel.connection.isAgentRelayByteCountMeasured)
        let observerAuth = auth("observer-grant-1", in: observerModel.snapshot)
        require(observerAuth.runtimeRole == .observer)
        require(observerAuth.deviceAlias == "本机观察端")
        require(observerAuth.hostAlias == "主机 remote-h")
        require(observerAuth.scopes == ["status.read", "claude"])

        require(
            observerModel.applyHostRuntimeState(
                statusJSON: statusJSON(
                    connected: true,
                    logicalOpen: true,
                    authorized: true,
                    grantState: "active",
                    hostAgentEnabled: true,
                    helloReceived: true
                ),
                grantsJSON: grantsJSON([activeGrant]),
                pendingJSON: pendingJSON(pending: false),
                now: now.addingTimeInterval(2)
            )
        )
        require(observerModel.authorizations.count == 2)
        require(auth("grant-live-1", in: observerModel.snapshot).runtimeRole == .host)
        require(auth("observer-grant-1", in: observerModel.snapshot).runtimeRole == .observer)

        observerModel.tick(now: now.addingTimeInterval(12))
        require(observerModel.effectiveSyncStatus == .offline)
        require(observerModel.effectiveUnavailableReason?.contains("超过 10 秒") == true)
        require(observerModel.connection.heartbeatAckAt == nil, "poll timestamp must not be shown as heartbeat ACK")

        observerModel.disconnectObserverHandler = {
            let applied = observerModel.applyObserverRuntimeState(
                statusJSON: statusJSON(
                    connected: false,
                    logicalOpen: false,
                    authorized: false,
                    grantState: "active",
                    hostAgentEnabled: false,
                    subscriptionID: "agent-test-1"
                ),
                grantsJSON: grantsJSON([observerGrant]),
                now: now.addingTimeInterval(13)
            )
            return applied ? .success("已断开测试观察端") : .failure("断开后状态刷新失败")
        }
        require(observerModel.disconnectObserver(now: now.addingTimeInterval(13)))
        require(observerModel.observerConnectionRequestedAt == nil)
        require(observerModel.observerRuntimeObservation?.status.connected == false)
        require(observerModel.banner?.style == .info)
    }

    // MARK: - Sample Sanitization & Read-Only Actions

    static func testSampleSanitizationAndReadOnlyActions() throws {
        let base = AgentMonitorSampleData.snapshot(at: now)
        let data = try JSONEncoder().encode(base)
        let json = String(decoding: data, as: UTF8.self).lowercased()
        let forbidden = [
            "prompt",
            "reply",
            "command",
            "terminal",
            "clipboard",
            "token",
            "secret",
            "password",
            "cookie",
            "/users/",
            "/volumes/",
            "file://",
            "http://",
            "https://",
        ]
        for token in forbidden {
            require(!json.contains(token), "sample projection must not contain forbidden token \(token)")
        }
        require(base.sources.count == 4)
        require(base.notifications.count == 2)
        for reference in base.notifications {
            if case .invalid(let reason) = reference.validate(
                tasks: base.tasks,
                authorizations: base.authorizations,
                now: now
            ) {
                fatalError("Sample notification should be valid, got \(reason)")
            }
        }
        require(Set(AgentMonitorTaskLocalAction.allCases) == [.muteTask, .markRead])

        let model = AgentMonitorPanelModel(snapshot: base, now: now)
        let approval = task("task-sample-approval", in: base)
        require(model.supportedLocalActions(for: approval) == [.muteTask, .markRead])
        require(model.performLocalAction(.muteTask, taskID: approval.id))
        require(model.isTaskMuted(approval.id))
        require(model.performLocalAction(.muteTask, taskID: approval.id))
        require(!model.isTaskMuted(approval.id), "second local mute toggles off")
        require(model.performLocalAction(.markRead, taskID: approval.id))
        require(!model.isTaskUnread(approval.id))
        require(model.unreadCount == 1)

        let completed = task("task-sample-completed", in: base)
        require(model.supportedLocalActions(for: completed) == [.muteTask])
        require(model.performLocalAction(.markRead, taskID: completed.id) == false)
        let resolved = makeTask(base: approval, resolution: .resolved)
        require(resolved.supportedLocalActions(isUnread: true).isEmpty)

        model.toggleAllMuted()
        require(model.isAllMuted)
        require(model.actionableCount == 2, "mute must not drop actionable count")
        require(model.isTaskMuted("task-sample-running"), "global mute applies to all tasks")
        model.markAllTasksRead()
        require(model.unreadCount == 0)
        model.toggleAllMuted()
        require(!model.isAllMuted)
    }

    static func testCodingModePolicy() {
        let firstID = AgentMonitorCodingMode.makeSubscriptionID()
        let secondID = AgentMonitorCodingMode.makeSubscriptionID()
        require(firstID.hasPrefix("coding-mode:"), "generated id must use the coding-mode prefix")
        require(firstID.count <= AgentMonitorCodingMode.maxSubscriptionIDLength)
        require(AgentMonitorCodingMode.isCodingSubscriptionID(firstID))
        require(AgentMonitorCodingMode.isCodingSubscriptionID(secondID))
        require(firstID != secondID, "each attempt must use a unique subscription id")
        require(!AgentMonitorCodingMode.isCodingSubscriptionID("sub-manual-1"))
        require(!AgentMonitorCodingMode.isCodingSubscriptionID("coding-mode:"))
        require(!AgentMonitorCodingMode.isCodingSubscriptionID("coding-mode:bad id"))
        require(
            !AgentMonitorCodingMode.isCodingSubscriptionID(
                "coding-mode:" + String(repeating: "a", count: 60)
            ),
            "subscription ids longer than 64 characters must be rejected"
        )

        guard case .success(let request) = AgentMonitorCodingMode.makeRequest(
            deviceID: "remote-device-1",
            target: " 192.168.1.20 ",
            port: 39481,
            pin: " 123456 ",
            subscriptionID: firstID
        ) else {
            fatalError("valid coding request must build")
        }
        require(request.target == "192.168.1.20")
        require(request.port == 39481)
        require(request.pin == "123456")
        require(request.subscriptionID == firstID)

        if case .failure(.missingDeviceIdentity) = AgentMonitorCodingMode.makeRequest(
            deviceID: "  ",
            target: "192.168.1.20",
            port: 39481,
            pin: "123456",
            subscriptionID: firstID
        ) {
        } else {
            fatalError("empty remote identity must be rejected")
        }
        if case .failure(.missingTarget) = AgentMonitorCodingMode.makeRequest(
            deviceID: "remote-device-1",
            target: "   ",
            port: 39481,
            pin: "123456",
            subscriptionID: firstID
        ) {
        } else {
            fatalError("empty target must be rejected")
        }
        if case .failure(.invalidPort) = AgentMonitorCodingMode.makeRequest(
            deviceID: "remote-device-1",
            target: "192.168.1.20",
            port: 0,
            pin: "123456",
            subscriptionID: firstID
        ) {
        } else {
            fatalError("zero port must be rejected")
        }
        if case .failure(.missingPIN) = AgentMonitorCodingMode.makeRequest(
            deviceID: "remote-device-1",
            target: "192.168.1.20",
            port: 39481,
            pin: "  ",
            subscriptionID: firstID
        ) {
        } else {
            fatalError("empty PIN must be rejected")
        }
        if case .failure(.invalidSubscriptionID) = AgentMonitorCodingMode.makeRequest(
            deviceID: "remote-device-1",
            target: "192.168.1.20",
            port: 39481,
            pin: "123456",
            subscriptionID: "manual-sub"
        ) {
        } else {
            fatalError("non-coding subscription id must be rejected")
        }
        for error in [
            AgentMonitorCodingModeError.missingDeviceIdentity,
            .missingTarget,
            .invalidPort,
            .missingPIN,
            .invalidSubscriptionID,
        ] {
            require(!error.message.isEmpty, "coding error must explain how to recover")
        }

        require(AgentMonitorCodingModePhase.connecting.isBusy)
        require(AgentMonitorCodingModePhase.awaitingApproval.isBusy)
        require(!AgentMonitorCodingModePhase.idle.isBusy)
        require(!AgentMonitorCodingModePhase.active.isBusy)
        require(!AgentMonitorCodingModePhase.failed("x").isBusy)
        require(AgentMonitorCodingModePhase.active.isActive)
        require(AgentMonitorCodingModePhase.failed("denied").isFailed)
        require(AgentMonitorCodingModePhase.failed("denied").failureMessage == "denied")
        require(AgentMonitorCodingModePhase.failed("denied").isRetryable)
        require(AgentMonitorCodingModePhase.revoked("revoked").isFailed)
        require(!AgentMonitorCodingModePhase.revoked("revoked").isRetryable)
        require(AgentMonitorCodingModePhase.revoked("revoked").failureMessage == "revoked")

        let plain = AgentMonitorRuntimePayloadCodec.decodePending(
            pendingJSON(pending: true)
        )
        require(plain?.codingMode == false, "legacy pending JSON defaults coding_mode to false")
        let coding = AgentMonitorRuntimePayloadCodec.decodePending(
            pendingJSON(pending: true, codingMode: true)
        )
        require(coding?.codingMode == true)
        require(coding?.subjectDeviceID == "observer-device-12345678")

        let macosAppRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let entrySource = try? String(
            contentsOfFile: macosAppRoot
                .appendingPathComponent("Sources/OpenUUApp/App/AgentMonitorEntryController.swift")
                .path,
            encoding: .utf8
        )
        require(entrySource?.contains("func startCodingMode(") == true)
        require(entrySource?.contains("func remoteSessionDidDisconnect(deviceID:") == true)
        require(entrySource?.contains("codingModePhase(for deviceID:") == true)

        let coordinatorSource = try? String(
            contentsOfFile: macosAppRoot
                .appendingPathComponent("Sources/OpenUUApp/App/AgentMonitorRuntimeCoordinator.swift")
                .path,
            encoding: .utf8
        )
        require(coordinatorSource?.contains("approveAgentCodingGrant()") == true)
        require(coordinatorSource?.contains("func startCodingObserver(") == true)
        require(coordinatorSource?.contains("func stopCodingObserverIfNeeded(deviceID:") == true)

        let workspaceSource = try? String(
            contentsOfFile: macosAppRoot
                .appendingPathComponent("Sources/OpenUUApp/Views/WorkspaceMainView.swift")
                .path,
            encoding: .utf8
        )
        require(workspaceSource?.contains("codingModePhase: agentMonitor.codingModePhase(for: dev.id)") == true)
        require(workspaceSource?.contains("onStartCodingMode:") == true)
        require(workspaceSource?.contains("if isConnected {") == true)
        require(workspaceSource?.contains("codingModeRow") == true)

        let bridgeSource = try? String(
            contentsOfFile: macosAppRoot
                .appendingPathComponent("Sources/OpenUUApp/Shared/OpenUUBridge.swift")
                .path,
            encoding: .utf8
        )
        require(bridgeSource?.contains("openuu_agent_approve_coding_grant(runtime)") == true)

        let appSource = try? String(
            contentsOfFile: macosAppRoot
                .appendingPathComponent("Sources/OpenUUApp/App/OpenUUApp.swift")
                .path,
            encoding: .utf8
        )
        require(appSource?.contains("remoteSessionDidDisconnect(deviceID:") == true)
    }

    static func run(_ name: String, _ body: () -> Void) {
        body()
        print("  ok  \(name)")
    }

    static func testProjectionWireDecodingAndMapping() {
        let now = Date(timeIntervalSince1970: 1_700_000_010)
        let authorization = AgentMonitorAuthorization(
            id: "grant-observer-1",
            deviceAlias: "本机观察端",
            hostAlias: "主机 abcdef12",
            direction: .hostToObserver,
            purpose: .statusProjection,
            revision: 3,
            issuedAt: now.addingTimeInterval(-60),
            expiresAt: now.addingTimeInterval(3_600),
            scopes: ["status.read", "codex"],
            isMuted: false,
            revokedAt: nil,
            revokedReason: nil,
            runtimeRole: .observer
        )
        let context = AgentMonitorProjectionMappingContext(
            preferredAuthorizationID: authorization.id,
            preferredAuthorizationRevision: authorization.revision,
            authorizations: [authorization],
            connection: AgentMonitorSnapshot.waitingForRuntime(now: now).connection,
            notifications: [],
            now: now
        )
        let snapshotJSON = """
        {
          "frame_tag": 15,
          "snapshot": {
            "stream_id": "codex-jsonl-local",
            "watermark": 1700000000200,
            "earliest_replayable": 0,
            "generated_at_ms": 1700000000200,
            "sources": [{
              "source": "codex",
              "status": "ok",
              "host_version": "Codex JSONL",
              "coverage": "Codex JSONL lifecycle (read-only)",
              "confidence": "reported",
              "observed_at_ms": 1700000000200
            }],
            "records": [{
              "task_id": "task:11111111111111111111111111111111",
              "canonical_session_id": "session:22222222222222222222222222222222",
              "turn_id": "turn:33333333333333333333333333333333",
              "source": "codex",
              "host_alias": "本机 OpenUU Host",
              "project_alias": "Codex 项目 #44444444",
              "session_alias": "会话 #55555555",
              "phase": "running",
              "wait_reason": "unspecified",
              "confidence": "reported",
              "coverage": "Codex JSONL lifecycle (read-only)",
              "observed_at_ms": 1700000000100,
              "updated_at_ms": 1700000000100,
              "last_progress_at_ms": 1700000000100,
              "actionable": false,
              "stale": false
            }]
          }
        }
        """
        guard let decoded = AgentMonitorProjectionWireCodec.decode(snapshotJSON),
              case .snapshot(let snapshotPayload) = decoded,
              decoded.frameTag == 15 else {
            fatalError("wire snapshot JSON must decode")
        }
        guard let mapped = AgentMonitorProjectionWireMapper.mapSnapshot(
            snapshotPayload,
            context: context
        ) else {
            fatalError("wire snapshot must map with active authorization")
        }
        require(mapped.streamID == "codex-jsonl-local")
        require(mapped.watermark == 1_700_000_000_200)
        require(mapped.sources.count == 1)
        require(mapped.sources[0].source == .codex)
        require(mapped.sources[0].status == .ok)
        require(mapped.tasks.count == 1)
        let task = mapped.tasks[0]
        require(task.id == "task:11111111111111111111111111111111")
        require(task.phase == .running)
        require(task.waitReason == nil)
        require(task.authorizationID == authorization.id)
        require(task.authorizationRevision == 3)
        require(!task.actionable)
        require(task.turns.count == 1)
        require(task.timeline.count == 1)

        let invalidWaitJSON = snapshotJSON.replacingOccurrences(
            of: "\"wait_reason\": \"unspecified\"",
            with: "\"wait_reason\": \"unexpected\""
        )
        if let decoded = AgentMonitorProjectionWireCodec.decode(invalidWaitJSON),
           case .snapshot(let payload) = decoded {
            require(
                AgentMonitorProjectionWireMapper.mapSnapshot(payload, context: context) == nil,
                "unknown wait reason must be rejected instead of guessed"
            )
        } else {
            fatalError("wire envelope should decode before enum validation")
        }

        let noAuthorization = AgentMonitorProjectionMappingContext(
            authorizations: [],
            connection: context.connection,
            now: now
        )
        require(
            AgentMonitorProjectionWireMapper.mapSnapshot(
                snapshotPayload,
                context: noAuthorization
            ) == nil,
            "projection without an active authorization must not be applied"
        )

        let model = AgentMonitorPanelModel(snapshot: AgentMonitorSnapshot.waitingForRuntime(now: now), now: now)
        require(model.apply(snapshot: mapped, now: now))
        require(model.snapshot.tasks.count == 1)
        require(model.snapshot.authorizations.count == 1)
        require(model.selectedGroup == .running, "first running projection must be visible without manual group switch")

        let deltaJSON = """
        {
          "frame_tag": 16,
          "delta": {
            "stream_id": "codex-jsonl-local",
            "range_id": 1,
            "watermark": 1700000000300,
            "observed_at_ms": 1700000000300,
            "sources": [],
            "upserted": [{
              "task_id": "task:66666666666666666666666666666666",
              "canonical_session_id": "session:22222222222222222222222222222222",
              "turn_id": "turn:77777777777777777777777777777777",
              "source": "codex",
              "host_alias": "本机 OpenUU Host",
              "project_alias": "Codex 项目 #44444444",
              "session_alias": "会话 #55555555",
              "phase": "completed",
              "wait_reason": "unspecified",
              "confidence": "reported",
              "coverage": "Codex JSONL lifecycle (read-only)",
              "observed_at_ms": 1700000000200,
              "updated_at_ms": 1700000000200,
              "last_progress_at_ms": 1700000000200,
              "actionable": false,
              "stale": false
            }],
            "resolved_task_ids": ["task:missing"],
            "notifications": []
          }
        }
        """
        guard let decodedDelta = AgentMonitorProjectionWireCodec.decode(deltaJSON),
              case .delta(let deltaPayload) = decodedDelta,
              let mappedDelta = AgentMonitorProjectionWireMapper.mapDelta(
                deltaPayload,
                context: context
              ) else {
            fatalError("wire delta must decode and map")
        }
        require(mappedDelta.streamID == "codex-jsonl-local")
        require(mappedDelta.watermark == 1_700_000_000_300)
        require(mappedDelta.upsertedTasks.count == 1)
        require(mappedDelta.upsertedTasks[0].phase == .completed)
        require(model.apply(delta: mappedDelta, now: now))
        require(model.snapshot.tasks.count == 2)

        let completedSnapshotJSON = snapshotJSON
            .replacingOccurrences(of: "\"phase\": \"running\"", with: "\"phase\": \"completed\"")
            .replacingOccurrences(of: "1700000000200", with: "1700000000400")
        guard let decodedCompleted = AgentMonitorProjectionWireCodec.decode(completedSnapshotJSON),
              case .snapshot(let completedPayload) = decodedCompleted,
              let completedSnapshot = AgentMonitorProjectionWireMapper.mapSnapshot(
                completedPayload,
                context: context
              ) else {
            fatalError("completed snapshot must decode and map")
        }
        require(model.apply(snapshot: completedSnapshot, now: now))
        require(model.selectedGroup == .ended, "completed snapshot must remain visible after running group empties")
        require(model.snapshot.tasks.count == 1)
    }

    static func testProjectionAuthorizationAndNotifications() {
        let now = Date(timeIntervalSince1970: 1_700_000_010)
        let baseAuthorization = AgentMonitorAuthorization(
            id: "grant-observer-notify",
            deviceAlias: "本机观察端",
            hostAlias: "主机 abcdef12",
            direction: .hostToObserver,
            purpose: .statusProjection,
            revision: 3,
            issuedAt: now.addingTimeInterval(-60),
            expiresAt: now.addingTimeInterval(3_600),
            scopes: ["status.read", "codex"],
            isMuted: false,
            revokedAt: nil,
            revokedReason: nil,
            runtimeRole: .observer
        )
        func authorization(
            id: String = "grant-observer-notify",
            direction: AgentMonitorDirection = .hostToObserver,
            purpose: AgentMonitorPurpose = .statusProjection,
            revision: Int = 3,
            expiresAt: Date? = nil,
            revokedAt: Date? = nil,
            runtimeRole: AgentMonitorRuntimeRole? = .observer
        ) -> AgentMonitorAuthorization {
            AgentMonitorAuthorization(
                id: id,
                deviceAlias: "本机观察端",
                hostAlias: "主机 abcdef12",
                direction: direction,
                purpose: purpose,
                revision: revision,
                issuedAt: now.addingTimeInterval(-60),
                expiresAt: expiresAt ?? now.addingTimeInterval(3_600),
                scopes: ["status.read", "codex"],
                isMuted: false,
                revokedAt: revokedAt,
                revokedReason: revokedAt == nil ? nil : "user_revoked",
                runtimeRole: runtimeRole
            )
        }

        let sourcePayload = AgentMonitorProjectionSourceHealthPayload(
            source: "codex",
            status: "ok",
            hostVersion: "Codex JSONL",
            coverage: "Codex JSONL lifecycle (read-only)",
            confidence: "reported",
            observedAtMs: 1_700_000_000_100
        )
        let waitingTaskID = "task:66666666666666666666666666666666"
        let waitingTask = AgentMonitorProjectionTaskPayload(
            taskId: waitingTaskID,
            canonicalSessionId: "session:22222222222222222222222222222222",
            turnId: "turn:77777777777777777777777777777777",
            source: "codex",
            hostAlias: "本机 OpenUU Host",
            projectAlias: "Codex 项目 #44444444",
            sessionAlias: "会话 #55555555",
            phase: "waiting_approval",
            waitReason: "approval",
            confidence: "reported",
            coverage: "Codex JSONL lifecycle (read-only)",
            observedAtMs: 1_700_000_000_000,
            updatedAtMs: 1_700_000_000_050,
            lastProgressAtMs: 1_700_000_000_010,
            actionable: true,
            stale: false
        )
        let snapshotPayload = AgentMonitorProjectionSnapshotPayload(
            streamId: "codex-jsonl-notify",
            watermark: 1_700_000_000_100,
            earliestReplayable: 0,
            generatedAtMs: 1_700_000_000_100,
            sources: [sourcePayload],
            records: [waitingTask]
        )
        let connection = AgentMonitorSnapshot.waitingForRuntime(now: now).connection
        func context(
            authorizations: [AgentMonitorAuthorization],
            preferredID: String? = baseAuthorization.id,
            preferredRevision: Int? = baseAuthorization.revision,
            notifications: [AgentMonitorNotificationReference] = []
        ) -> AgentMonitorProjectionMappingContext {
            AgentMonitorProjectionMappingContext(
                preferredAuthorizationID: preferredID,
                preferredAuthorizationRevision: preferredRevision,
                authorizations: authorizations,
                connection: connection,
                notifications: notifications,
                now: now
            )
        }

        let validContext = context(authorizations: [baseAuthorization])
        guard let mappedSnapshot = AgentMonitorProjectionWireMapper.mapSnapshot(
            snapshotPayload,
            context: validContext
        ) else {
            fatalError("valid observer authorization must map snapshot")
        }
        require(mappedSnapshot.tasks.count == 1)
        require(mappedSnapshot.tasks[0].actionable)
        require(mappedSnapshot.tasks[0].authorizationID == baseAuthorization.id)
        require(mappedSnapshot.tasks[0].authorizationRevision == 3)

        let unmappedDelta = AgentMonitorProjectionDeltaPayload(
            streamId: "codex-jsonl-notify",
            rangeId: 1,
            watermark: 1_700_000_000_200,
            observedAtMs: 1_700_000_000_200,
            sources: [],
            upserted: [],
            resolvedTaskIds: [],
            notifications: []
        )
        require(
            AgentMonitorProjectionWireMapper.mapDelta(
                unmappedDelta,
                context: context(
                    authorizations: [authorization(runtimeRole: .host)],
                    preferredID: nil,
                    preferredRevision: nil
                )
            ) == nil,
            "host-only authorization must never map observer projections"
        )
        require(
            AgentMonitorProjectionWireMapper.mapDelta(
                unmappedDelta,
                context: context(
                    authorizations: [
                        authorization(id: "grant-other-valid"),
                        baseAuthorization,
                    ],
                    preferredID: "grant-missing",
                    preferredRevision: 3
                )
            ) == nil,
            "invalid preferred authorization must fail closed even when another grant is valid"
        )

        let authCases: [(String, [AgentMonitorAuthorization], String?, Int?)] = [
            ("expired", [authorization(expiresAt: now.addingTimeInterval(-1))], baseAuthorization.id, 3),
            ("revoked", [authorization(revokedAt: now.addingTimeInterval(-1))], baseAuthorization.id, 3),
            (
                "wrong direction",
                [authorization(direction: .observerToHost)],
                baseAuthorization.id,
                3
            ),
            (
                "wrong purpose",
                [authorization(purpose: .nativeAction)],
                baseAuthorization.id,
                3
            ),
            (
                "wrong role",
                [authorization(runtimeRole: .host)],
                baseAuthorization.id,
                3
            ),
            ("missing preferred", [baseAuthorization], "grant-missing", 3),
            ("revision mismatch", [baseAuthorization], baseAuthorization.id, 4),
            ("missing preferred revision", [baseAuthorization], baseAuthorization.id, nil),
            ("missing preferred id", [baseAuthorization], nil, 3),
        ]
        for (name, authorizations, preferredID, preferredRevision) in authCases {
            let invalidContext = context(
                authorizations: authorizations,
                preferredID: preferredID,
                preferredRevision: preferredRevision
            )
            require(
                AgentMonitorProjectionWireMapper.mapSnapshot(
                    snapshotPayload,
                    context: invalidContext
                ) == nil,
                "\(name) authorization must not map snapshot"
            )
            require(
                AgentMonitorProjectionWireMapper.mapDelta(
                    unmappedDelta,
                    context: invalidContext
                ) == nil,
                "\(name) authorization must not map delta"
            )
        }
        require(
            AgentMonitorProjectionWireMapper.mapSnapshot(
                snapshotPayload,
                context: context(
                    authorizations: [baseAuthorization],
                    preferredID: nil,
                    preferredRevision: nil
                )
            ) != nil,
            "valid observer grant may be selected when no preferred grant is provided"
        )
        require(
            AgentMonitorProjectionWireMapper.mapSnapshot(
                snapshotPayload,
                context: context(
                    authorizations: [baseAuthorization],
                    preferredID: nil,
                    preferredRevision: nil
                )
            )?.tasks.first?.actionable == true
        )

        let deltaJSON = """
        {
          "frame_tag": 16,
          "delta": {
            "stream_id": "codex-jsonl-notify",
            "range_id": 1,
            "watermark": 1700000000200,
            "observed_at_ms": 1700000000200,
            "sources": [],
            "upserted": [{
              "task_id": "task:66666666666666666666666666666666",
              "canonical_session_id": "session:22222222222222222222222222222222",
              "turn_id": "turn:77777777777777777777777777777777",
              "source": "codex",
              "host_alias": "本机 OpenUU Host",
              "project_alias": "Codex 项目 #44444444",
              "session_alias": "会话 #55555555",
              "phase": "waiting_approval",
              "wait_reason": "approval",
              "confidence": "reported",
              "coverage": "Codex JSONL lifecycle (read-only)",
              "observed_at_ms": 1700000000000,
              "updated_at_ms": 1700000000150,
              "last_progress_at_ms": 1700000000010,
              "actionable": true,
              "stale": false
            }],
            "resolved_task_ids": [],
            "notifications": [{
              "dedupe_key": "notify-waiting-1",
              "kind": "needs_review",
              "task_id": "task:66666666666666666666666666666666",
              "created_at_ms": 1700000000160,
              "actionable": true
            }, {
              "dedupe_key": "notify-missing-1",
              "kind": "completed",
              "task_id": "task:missing",
              "created_at_ms": 1700000000170,
              "actionable": false
            }]
          }
        }
        """
        guard let decodedDelta = AgentMonitorProjectionWireCodec.decode(deltaJSON),
              case .delta(let decodedPayload) = decodedDelta,
              decodedPayload.notifications.count == 2,
              let mappedDelta = AgentMonitorProjectionWireMapper.mapDelta(
                  decodedPayload,
                  context: validContext
              ) else {
            fatalError("non-empty delta notifications must decode and map")
        }
        require(mappedDelta.notifications.count == 2)
        let validReference = mappedDelta.notifications[0]
        require(validReference.dedupeKey == "notify-waiting-1")
        require(validReference.kind == .needsReview)
        require(validReference.taskID == waitingTaskID)
        require(validReference.actionable)
        require(validReference.authorizationID == baseAuthorization.id)
        require(validReference.authorizationRevision == 3)
        require(
            validReference.createdAt
                == Date(timeIntervalSince1970: 1_700_000_000.16)
        )

        let model = AgentMonitorPanelModel(snapshot: mappedSnapshot, now: now)
        require(model.apply(delta: mappedDelta, now: now))
        require(model.snapshot.notifications.count == 1)
        require(model.snapshot.notifications[0].dedupeKey == "notify-waiting-1")
        require(
            model.openNotification(model.snapshot.notifications[0], now: now)
                == .opened(taskID: waitingTaskID)
        )

        var snapshotWithNotifications = mappedSnapshot
        snapshotWithNotifications.notifications = [
            validReference,
            AgentMonitorNotificationReference(
                dedupeKey: "snapshot-missing",
                taskID: "task:missing",
                kind: .waiting,
                createdAt: now,
                actionable: true,
                authorizationID: baseAuthorization.id,
                authorizationRevision: 3
            ),
        ]
        let freshModel = AgentMonitorPanelModel(
            snapshot: AgentMonitorSnapshot.waitingForRuntime(now: now),
            now: now
        )
        require(freshModel.apply(snapshot: snapshotWithNotifications, now: now))
        require(freshModel.snapshot.notifications.count == 1)
        require(freshModel.snapshot.notifications[0].dedupeKey == "notify-waiting-1")

        func delta(
            rangeID: UInt64,
            upserted: [AgentMonitorTask],
            revokedAuthorizationIDs: [String] = [],
            notifications: [AgentMonitorNotificationReference]
        ) -> AgentMonitorDelta {
            AgentMonitorDelta(
                streamID: mappedSnapshot.streamID,
                rangeID: rangeID,
                watermark: mappedSnapshot.watermark + rangeID,
                observedAt: now,
                sources: [],
                upsertedTasks: upserted,
                resolvedTaskIDs: [],
                revokedAuthorizationIDs: revokedAuthorizationIDs,
                connection: nil,
                notifications: notifications
            )
        }

        func notificationDeltaModel(
            _ authorizations: [AgentMonitorAuthorization]
        ) -> AgentMonitorPanelModel {
            var snapshot = mappedSnapshot
            snapshot.authorizations = authorizations
            return AgentMonitorPanelModel(snapshot: snapshot, now: now)
        }

        let expiredModel = notificationDeltaModel([
            authorization(expiresAt: now.addingTimeInterval(-1))
        ])
        require(
            expiredModel.apply(
                delta: delta(
                    rangeID: 1,
                    upserted: mappedDelta.upsertedTasks,
                    notifications: [validReference]
                ),
                now: now
            )
        )
        require(expiredModel.snapshot.notifications.isEmpty)

        let revokedModel = notificationDeltaModel([
            authorization(revokedAt: now.addingTimeInterval(-1))
        ])
        require(
            revokedModel.apply(
                delta: delta(
                    rangeID: 1,
                    upserted: mappedDelta.upsertedTasks,
                    notifications: [validReference]
                ),
                now: now
            )
        )
        require(revokedModel.snapshot.notifications.isEmpty)

        let revisionModel = notificationDeltaModel([authorization(revision: 4)])
        require(
            revisionModel.apply(
                delta: delta(
                    rangeID: 1,
                    upserted: mappedDelta.upsertedTasks,
                    notifications: [validReference]
                ),
                now: now
            )
        )
        require(revisionModel.snapshot.notifications.isEmpty)

        let missingModel = AgentMonitorPanelModel(snapshot: mappedSnapshot, now: now)
        require(
            missingModel.apply(
                delta: delta(
                    rangeID: 1,
                    upserted: [],
                    notifications: [mappedDelta.notifications[1]]
                ),
                now: now
            )
        )
        require(missingModel.snapshot.notifications.isEmpty)

        let runningPayload = AgentMonitorProjectionTaskPayload(
            taskId: "task:88888888888888888888888888888888",
            canonicalSessionId: waitingTask.canonicalSessionId,
            turnId: "turn:99999999999999999999999999999999",
            source: "codex",
            hostAlias: waitingTask.hostAlias,
            projectAlias: waitingTask.projectAlias,
            sessionAlias: waitingTask.sessionAlias,
            phase: "running",
            waitReason: "unspecified",
            confidence: "reported",
            coverage: waitingTask.coverage,
            observedAtMs: waitingTask.observedAtMs,
            updatedAtMs: waitingTask.updatedAtMs,
            lastProgressAtMs: waitingTask.lastProgressAtMs,
            actionable: false,
            stale: false
        )
        let runningSnapshotPayload = AgentMonitorProjectionSnapshotPayload(
            streamId: snapshotPayload.streamId,
            watermark: snapshotPayload.watermark,
            earliestReplayable: snapshotPayload.earliestReplayable,
            generatedAtMs: snapshotPayload.generatedAtMs,
            sources: snapshotPayload.sources,
            records: [runningPayload]
        )
        guard let runningSnapshot = AgentMonitorProjectionWireMapper.mapSnapshot(
            runningSnapshotPayload,
            context: validContext
        ) else {
            fatalError("running snapshot must map")
        }
        let actionableMismatchModel = AgentMonitorPanelModel(
            snapshot: runningSnapshot,
            now: now
        )
        let actionableMismatchReference = AgentMonitorNotificationReference(
            dedupeKey: "notify-actionable-mismatch",
            taskID: runningPayload.taskId,
            kind: .waiting,
            createdAt: now,
            actionable: true,
            authorizationID: baseAuthorization.id,
            authorizationRevision: baseAuthorization.revision
        )
        require(
            actionableMismatchModel.apply(
                delta: delta(
                    rangeID: 1,
                    upserted: [],
                    notifications: [actionableMismatchReference]
                ),
                now: now
            )
        )
        require(actionableMismatchModel.snapshot.notifications.isEmpty)

        let sequenceModel = AgentMonitorPanelModel(snapshot: mappedSnapshot, now: now)
        require(
            sequenceModel.apply(
                delta: delta(
                    rangeID: 1,
                    upserted: mappedDelta.upsertedTasks,
                    notifications: [validReference]
                ),
                now: now
            )
        )
        require(sequenceModel.snapshot.notifications.count == 1)
        require(
            sequenceModel.apply(
                delta: delta(
                    rangeID: 2,
                    upserted: mappedDelta.upsertedTasks,
                    notifications: [validReference]
                ),
                now: now
            )
        )
        require(sequenceModel.snapshot.notifications.count == 1)
        require(
            sequenceModel.apply(
                delta: delta(
                    rangeID: 3,
                    upserted: [],
                    revokedAuthorizationIDs: [baseAuthorization.id],
                    notifications: []
                ),
                now: now
            )
        )
        require(sequenceModel.snapshot.notifications.isEmpty)

        let invalidNotificationDelta = AgentMonitorProjectionDeltaPayload(
            streamId: mappedSnapshot.streamID,
            rangeId: 1,
            watermark: mappedSnapshot.watermark + 1,
            observedAtMs: 1_700_000_000_200,
            sources: [],
            upserted: [],
            resolvedTaskIds: [],
            notifications: [
                AgentMonitorProjectionNotificationPayload(
                    dedupeKey: "notify-invalid-kind",
                    kind: "unexpected",
                    taskId: waitingTaskID,
                    createdAtMs: 1_700_000_000_160,
                    actionable: true
                )
            ]
        )
        require(
            AgentMonitorProjectionWireMapper.mapDelta(
                invalidNotificationDelta,
                context: validContext
            ) == nil,
            "unknown notification kind must fail closed"
        )
    }

    static func testSafeMetadataProjectionAndTaskDisplay() {
        let now = Date(timeIntervalSince1970: 1_700_000_010)
        let nowMs: UInt64 = 1_700_000_010_000
        let sourcePayload = AgentMonitorProjectionSourceHealthPayload(
            source: "codex",
            status: "ok",
            hostVersion: "Codex JSONL",
            coverage: "Codex JSONL lifecycle (read-only)",
            confidence: "reported",
            observedAtMs: nowMs
        )

        func authorization(
            scopes: [String] = ["status.read", "metadata.read", "codex"],
            revision: Int = 5,
            runtimeRole: AgentMonitorRuntimeRole = .observer,
            revokedAt: Date? = nil,
            expiresAt: Date? = nil
        ) -> AgentMonitorAuthorization {
            AgentMonitorAuthorization(
                id: "grant-safe-metadata",
                deviceAlias: "本机观察端",
                hostAlias: "主机 abcdef12",
                direction: .hostToObserver,
                purpose: .statusProjection,
                revision: revision,
                issuedAt: now.addingTimeInterval(-60),
                expiresAt: expiresAt ?? now.addingTimeInterval(3_600),
                scopes: scopes,
                isMuted: false,
                revokedAt: revokedAt,
                revokedReason: revokedAt == nil ? nil : "user_revoked",
                runtimeRole: runtimeRole
            )
        }

        func taskPayload(
            projectLabel: String? = "OpenUU",
            taskLabel: String? = "修复审批面板布局"
        ) -> AgentMonitorProjectionTaskPayload {
            AgentMonitorProjectionTaskPayload(
                taskId: "task:11111111111111111111111111111111",
                canonicalSessionId: "session:22222222222222222222222222222222",
                turnId: "turn:33333333333333333333333333333333",
                source: "codex",
                hostAlias: "本机 OpenUU Host",
                projectAlias: "Codex 项目 #44444444",
                sessionAlias: "会话 #55555555",
                phase: "running",
                waitReason: "unspecified",
                confidence: "reported",
                coverage: "Codex JSONL lifecycle (read-only)",
                observedAtMs: 1_700_000_000_100,
                updatedAtMs: 1_700_000_000_100,
                lastProgressAtMs: 1_700_000_000_100,
                actionable: false,
                stale: false,
                projectLabel: projectLabel,
                taskLabel: taskLabel
            )
        }

        func snapshotPayload(
            _ payload: AgentMonitorProjectionTaskPayload
        ) -> AgentMonitorProjectionSnapshotPayload {
            AgentMonitorProjectionSnapshotPayload(
                streamId: "codex-jsonl-metadata",
                watermark: 1_700_000_000_200,
                earliestReplayable: 0,
                generatedAtMs: 1_700_000_000_200,
                sources: [sourcePayload],
                records: [payload]
            )
        }

        let baseAuthorization = authorization()
        let allowedContext = AgentMonitorProjectionMappingContext(
            preferredAuthorizationID: baseAuthorization.id,
            preferredAuthorizationRevision: baseAuthorization.revision,
            authorizations: [baseAuthorization],
            connection: AgentMonitorSnapshot.waitingForRuntime(now: now).connection,
            now: now,
            allowsSafeMetadata: true
        )

        guard let mapped = AgentMonitorProjectionWireMapper.mapSnapshot(
            snapshotPayload(taskPayload()),
            context: allowedContext
        ) else {
            fatalError("authorized safe metadata snapshot must map")
        }
        let mappedTask = mapped.tasks[0]
        require(mappedTask.projectLabel == "OpenUU")
        require(mappedTask.taskLabel == "修复审批面板布局")
        require(mappedTask.displayProjectName == "OpenUU")
        require(mappedTask.displayTaskName == "修复审批面板布局")
        require(mappedTask.title == "OpenUU · 修复审批面板布局")

        let model = AgentMonitorPanelModel(snapshot: mapped, now: now)
        model.setSearchText("审批面板")
        require(
            model.visibleTasks(for: .running).count == 1,
            "search must match the authorized task name"
        )
        model.setSearchText("OpenUU")
        require(
            model.visibleTasks(for: .running).count == 1,
            "search must match the authorized project name"
        )
        model.setSearchText("会话 #55555555")
        require(
            model.visibleTasks(for: .running).count == 1,
            "search must retain the safe session alias fallback"
        )
        model.setSearchText("不存在的提示词正文")
        require(
            model.visibleTasks(for: .running).isEmpty,
            "search must not assemble missing content"
        )

        let deltaPayload = AgentMonitorProjectionDeltaPayload(
            streamId: "codex-jsonl-metadata",
            rangeId: 1,
            watermark: 1_700_000_000_300,
            observedAtMs: 1_700_000_000_300,
            sources: [],
            upserted: [
                taskPayload(projectLabel: "OpenUU", taskLabel: "完成远程审批"),
            ],
            resolvedTaskIds: [],
            notifications: []
        )
        guard let mappedDelta = AgentMonitorProjectionWireMapper.mapDelta(
            deltaPayload,
            context: allowedContext
        ) else {
            fatalError("authorized safe metadata delta must map")
        }
        require(mappedDelta.upsertedTasks[0].title == "OpenUU · 完成远程审批")

        let legacyContext = AgentMonitorProjectionMappingContext(
            preferredAuthorizationID: baseAuthorization.id,
            preferredAuthorizationRevision: baseAuthorization.revision,
            authorizations: [authorization(scopes: ["status.read", "codex"])],
            connection: AgentMonitorSnapshot.waitingForRuntime(now: now).connection,
            now: now,
            allowsSafeMetadata: false
        )
        guard let legacy = AgentMonitorProjectionWireMapper.mapSnapshot(
            snapshotPayload(taskPayload(projectLabel: nil, taskLabel: nil)),
            context: legacyContext
        ) else {
            fatalError("legacy alias-only snapshot must still map")
        }
        require(legacy.tasks[0].title == "Codex 项目 #44444444 · 会话 #55555555")
        require(
            AgentMonitorProjectionWireMapper.mapSnapshot(
                snapshotPayload(taskPayload()),
                context: legacyContext
            ) == nil,
            "labels must be rejected without negotiated feature and scope"
        )
        require(
            AgentMonitorProjectionWireMapper.mapSnapshot(
                snapshotPayload(taskPayload()),
                context: AgentMonitorProjectionMappingContext(
                    preferredAuthorizationID: baseAuthorization.id,
                    preferredAuthorizationRevision: baseAuthorization.revision,
                    authorizations: [authorization(scopes: ["status.read", "codex"])],
                    connection: AgentMonitorSnapshot.waitingForRuntime(now: now).connection,
                    now: now,
                    allowsSafeMetadata: true
                )
            ) == nil,
            "labels must be rejected without metadata.read scope"
        )
        require(
            AgentMonitorProjectionWireMapper.mapSnapshot(
                snapshotPayload(taskPayload()),
                context: AgentMonitorProjectionMappingContext(
                    preferredAuthorizationID: baseAuthorization.id,
                    preferredAuthorizationRevision: baseAuthorization.revision,
                    authorizations: [baseAuthorization],
                    connection: AgentMonitorSnapshot.waitingForRuntime(now: now).connection,
                    now: now,
                    allowsSafeMetadata: false
                )
            ) == nil,
            "labels must be rejected when safe metadata was not negotiated"
        )

        let unsafeLabels = [
            "/Users/example/project",
            "../secret",
            "bad\nlabel",
            "bad\u{202E}label",
            "bad\"label",
            String(repeating: "任", count: 41),
        ]
        for label in unsafeLabels {
            require(
                AgentMonitorProjectionWireMapper.mapSnapshot(
                    snapshotPayload(taskPayload(projectLabel: label, taskLabel: "合法任务")),
                    context: allowedContext
                ) == nil,
                "unsafe project label must reject the projection"
            )
            require(
                AgentMonitorProjectionWireMapper.mapSnapshot(
                    snapshotPayload(taskPayload(projectLabel: "合法项目", taskLabel: label)),
                    context: allowedContext
                ) == nil,
                "unsafe task label must reject the projection"
            )
        }

        let labelsJSON = """
        {"task_id":"task:1","canonical_session_id":"session:2","turn_id":"turn:3",
         "source":"codex","host_alias":"host","project_alias":"project",
         "session_alias":"session","phase":"running","wait_reason":"unspecified",
         "confidence":"reported","coverage":"read-only","observed_at_ms":1,
         "updated_at_ms":1,"last_progress_at_ms":1,"actionable":false,"stale":false,
         "project_label":"OpenUU","task_label":"审批面板"}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let decodedPayload = try? decoder.decode(
            AgentMonitorProjectionTaskPayload.self,
            from: Data(labelsJSON.utf8)
        ) else {
            fatalError("wire payload labels must decode")
        }
        require(decodedPayload.projectLabel == "OpenUU")
        require(decodedPayload.taskLabel == "审批面板")

        let statusWithMetadataJSON = statusJSON(
            connected: true,
            logicalOpen: true,
            authorized: true,
            grantState: "active",
            grantID: baseAuthorization.id,
            grantRevision: baseAuthorization.revision,
            hostAgentEnabled: true,
            negotiatedVersion: 1,
            negotiatedFeatures: 79
        )
        guard let statusWithMetadata = AgentMonitorRuntimePayloadCodec.decodeStatus(
            statusWithMetadataJSON
        ), let statusWithoutMetadata = AgentMonitorRuntimePayloadCodec.decodeStatus(
            statusJSON(
                connected: true,
                logicalOpen: true,
                authorized: true,
                grantState: "active",
                grantID: baseAuthorization.id,
                grantRevision: baseAuthorization.revision,
                hostAgentEnabled: true,
                negotiatedVersion: 1,
                negotiatedFeatures: 15
            )
        ) else {
            fatalError("runtime status fixtures must decode")
        }
        require(
            AgentMonitorSafeMetadataPolicy.allowsLabels(
                status: statusWithMetadata,
                authorizations: [baseAuthorization],
                role: .observer,
                now: now
            )
        )
        require(
            !AgentMonitorSafeMetadataPolicy.allowsLabels(
                status: statusWithoutMetadata,
                authorizations: [baseAuthorization],
                role: .observer,
                now: now
            ),
            "pre-r8 negotiated features must not allow labels"
        )
        require(
            !AgentMonitorSafeMetadataPolicy.allowsLabels(
                status: statusWithMetadata,
                authorizations: [authorization(scopes: ["status.read", "codex"])],
                role: .observer,
                now: now
            ),
            "missing metadata.read scope must not allow labels"
        )
        require(
            !AgentMonitorSafeMetadataPolicy.allowsLabels(
                status: statusWithMetadata,
                authorizations: [authorization(revokedAt: now.addingTimeInterval(-1))],
                role: .observer,
                now: now
            ),
            "revoked grant must not allow labels"
        )
        require(
            !AgentMonitorSafeMetadataPolicy.allowsLabels(
                status: statusWithMetadata,
                authorizations: [authorization(revision: 6)],
                role: .observer,
                now: now
            ),
            "revision mismatch must not allow labels"
        )
        require(
            !AgentMonitorSafeMetadataPolicy.allowsLabels(
                status: statusWithMetadata,
                authorizations: [baseAuthorization],
                role: .host,
                now: now
            ),
            "wrong runtime role must not allow labels"
        )
    }

    static func testCodingModePolicyTransitions() {
        require(AgentMonitorCodingModePolicy.phaseAfterSubscriptionSent() == .awaitingApproval)
        require(AgentMonitorCodingModePolicy.phaseAfterHostGrant(authorized: true) == .active)
        require(AgentMonitorCodingModePolicy.phaseAfterHostGrant(authorized: false).isFailed)
        require(AgentMonitorCodingModePolicy.phaseAfterHostGrant(authorized: false).isRetryable)
        let hostRevokedGrant = AgentMonitorCodingModePolicy.phaseAfterHostGrant(
            authorized: false,
            revoked: true
        )
        require(hostRevokedGrant.isFailed)
        require(!hostRevokedGrant.isRetryable)
        let hostRevoked = AgentMonitorCodingModePolicy.phaseAfterHostRevoked()
        require(hostRevoked.isFailed)
        require(!hostRevoked.isRetryable)
        require(hostRevoked.failureMessage?.contains("不会自动恢复") == true)
        require(hostRevoked.failureMessage?.contains("可重新") == false)
        require(AgentMonitorCodingModePolicy.phaseAfterTimeout().isFailed)
        require(AgentMonitorCodingModePolicy.phaseAfterRemoteDisconnected() == .idle)
        let authorizationRevoked = AgentMonitorCodingModePolicy.phaseAfterAuthorizationRevoked()
        require(authorizationRevoked.isFailed)
        require(!authorizationRevoked.isRetryable)
        require(authorizationRevoked.failureMessage?.contains("不会自动恢复") == true)
        require(authorizationRevoked.failureMessage?.contains("不能直接重新发起") == true)

        let activeStatus = AgentMonitorRuntimePayloadCodec.decodeStatus(
            statusJSON(
                connected: true,
                logicalOpen: true,
                authorized: true,
                grantState: "active"
            )
        )
        require(
            AgentMonitorCodingModePolicy.reconciledPhase(
                current: .active,
                observerStatus: activeStatus
            ) == .active
        )
        let revokedStatus = AgentMonitorRuntimePayloadCodec.decodeStatus(
            statusJSON(
                connected: true,
                logicalOpen: true,
                authorized: false,
                grantState: "revoked"
            )
        )
        let reconciledRevoked = AgentMonitorCodingModePolicy.reconciledPhase(
            current: .active,
            observerStatus: revokedStatus
        )
        require(reconciledRevoked.isFailed)
        require(!reconciledRevoked.isRetryable)
        let disconnectedStatus = AgentMonitorRuntimePayloadCodec.decodeStatus(
            statusJSON(
                connected: false,
                logicalOpen: false,
                authorized: true,
                grantState: "active"
            )
        )
        require(
            AgentMonitorCodingModePolicy.reconciledPhase(
                current: .active,
                observerStatus: disconnectedStatus
            ).isFailed
        )
        require(
            AgentMonitorCodingModePolicy.reconciledPhase(
                current: .awaitingApproval,
                observerStatus: disconnectedStatus
            ) == .awaitingApproval
        )
    }

    static func testTaskHierarchyHighlightsAndNavigation() {
        let base = AgentMonitorSampleData.snapshot(at: now)
        let model = AgentMonitorPanelModel(snapshot: base, now: now)
        let studyKey = "示例主机 · 书房 Mac"
        let livingKey = "示例主机 · 客厅 Mac"
        model.updateRunningApps(
            hostKey: studyKey,
            apps: [
                AgentMonitorRunningApp(bundleID: "com.openai.codex", name: "Codex"),
                AgentMonitorRunningApp(bundleID: "com.anthropic.claudefordesktop", name: "Claude"),
                AgentMonitorRunningApp(bundleID: "com.stablyai.orca", name: "Orca"),
            ]
        )
        model.updateRunningApps(
            hostKey: livingKey,
            apps: [
                AgentMonitorRunningApp(bundleID: "com.stablyai.orca", name: "Orca"),
                AgentMonitorRunningApp(bundleID: "com.anthropic.claudefordesktop", name: "Claude"),
                AgentMonitorRunningApp(bundleID: "com.google.antigravity", name: "Antigravity"),
            ]
        )

        require(model.selectedHostKey == nil, "tasks tab must start at controlled-host list")
        require(model.selectedAgentSource == nil)

        let hosts = model.controlledHostSummaries
        require(Set(hosts.map(\.hostKey)) == [studyKey, livingKey])

        let study = hosts.first(where: { $0.hostKey == studyKey })
        require(study?.agents.map(\.source).sorted(by: { $0.rawValue < $1.rawValue })
            == [.codex, .claudeCode, .orca].sorted(by: { $0.rawValue < $1.rawValue }),
            "host must list only agents that have active task projection")
        require(study?.highlights == AgentMonitorHighlightCounts(pending: 2, running: 1, ended: 1))
        require(study?.latestUpdatedAt != nil)

        let living = hosts.first(where: { $0.hostKey == livingKey })
        require(living?.agents.map(\.source).sorted(by: { $0.rawValue < $1.rawValue })
            == [.orca, .claudeCode, .antigravity].sorted(by: { $0.rawValue < $1.rawValue }))
        require(!(living?.agents.contains(where: { $0.source == .codex }) ?? true))
        require(living?.highlights == AgentMonitorHighlightCounts(pending: 0, running: 1, ended: 0))

        // Drill-down: hosts → started agents → tasks.
        model.openHost(studyKey)
        require(model.selectedHostKey == studyKey && model.selectedAgentSource == nil)
        model.openAgent(hostKey: studyKey, source: .orca)
        require(model.selectedAgentSource == .orca)
        require(model.selectedGroup == .ended, "agent with only ended tasks opens on ended group")
        require(model.selectedTaskID == nil, "entering an agent list must not mark tasks viewed")
        let endedTask = model.snapshot.tasks.first(where: { $0.id == "task-sample-completed" })
        require(endedTask != nil)
        require(model.hasUnseenEndedHighlight(endedTask!), "newly finished task must show red highlight")
        require(model.highlights(for: endedTask!) == [.ended])
        model.selectTask("task-sample-completed")
        require(!model.hasUnseenEndedHighlight(model.snapshot.tasks.first(where: { $0.id == "task-sample-completed" })!))
        require(
            model.agentSummary(hostKey: studyKey, source: .orca)?.highlights.ended == 0,
            "opened app remains listed after its ended task is viewed"
        )
        require(model.controlledHostSummaries.first(where: { $0.hostKey == studyKey })?.highlights.ended == 0)

        // A fresh completion timestamp re-arms the red highlight.
        let previous = model.snapshot.tasks.first(where: { $0.id == "task-sample-completed" })!
        let freshCompletion = AgentMonitorTask(
            id: previous.id,
            source: previous.source,
            hostAlias: previous.hostAlias,
            projectAlias: previous.projectAlias,
            sessionAlias: previous.sessionAlias,
            phase: .completed,
            waitReason: previous.waitReason,
            confidence: previous.confidence,
            coverage: previous.coverage,
            observedAt: previous.observedAt,
            updatedAt: now.addingTimeInterval(1),
            lastProgressAt: previous.lastProgressAt,
            actionable: false,
            stale: false,
            resolution: .active,
            authorizationID: previous.authorizationID,
            authorizationRevision: previous.authorizationRevision,
            turns: previous.turns,
            timeline: previous.timeline,
            projectLabel: previous.projectLabel,
            taskLabel: previous.taskLabel
        )
        let completionDelta = AgentMonitorDelta(
            streamID: base.streamID,
            rangeID: 1,
            watermark: base.watermark + 1,
            observedAt: now.addingTimeInterval(1),
            sources: [],
            upsertedTasks: [freshCompletion],
            resolvedTaskIDs: [],
            revokedAuthorizationIDs: [],
            connection: nil
        )
        require(model.apply(delta: completionDelta, now: now.addingTimeInterval(1)))
        require(model.hasUnseenEndedHighlight(freshCompletion), "new completion must re-arm red dot")
        require(
            model.agentSummary(hostKey: studyKey, source: .orca)?.highlights.ended == 1,
            "a fresh unviewed completion must surface its agent reminder"
        )
        require(model.controlledHostSummaries.first(where: { $0.hostKey == studyKey })?.highlights.ended == 1)

        // OpenUU's running-app list is authoritative: an app with tasks but not
        // running is hidden, while a running app with zero tasks stays visible.
        let appListModel = AgentMonitorPanelModel(snapshot: base, now: now)
        appListModel.updateRunningApps(
            hostKey: studyKey,
            apps: [
                AgentMonitorRunningApp(bundleID: "com.openai.codex", name: "Codex"),
                AgentMonitorRunningApp(bundleID: "com.google.antigravity", name: "Antigravity"),
                AgentMonitorRunningApp(
                    bundleID: "com.stablyai.orca",
                    name: "Orca",
                    isInstalledOnly: true
                ),
            ]
        )
        let appListHost = appListModel.controlledHostSummaries.first {
            $0.hostKey == studyKey
        }
        require(
            appListHost?.agents.map(\.source).sorted(by: { $0.rawValue < $1.rawValue })
                == [.codex, .antigravity].sorted(by: { $0.rawValue < $1.rawValue })
        )
        require(
            appListHost?.agents.first(where: { $0.source == .antigravity })?.taskCount == 0,
            "running app must appear even before it has task projections"
        )
        require(
            !(appListHost?.agents.contains(where: { $0.source == .orca }) ?? true),
            "tasks alone must not mark an app as running"
        )
        appListModel.updateRunningApps(
            hostKey: studyKey,
            apps: [
                AgentMonitorRunningApp(bundleID: "com.google.antigravity", name: "Antigravity"),
            ]
        )
        require(
            appListModel.agentSummary(hostKey: studyKey, source: .codex) == nil,
            "closing Codex in the app list must remove its agent entry immediately"
        )
        let nativeClaude = AgentMonitorRunningAppClassifier.source(
            for: AgentMonitorRunningApp(
                bundleID: "com.anthropic.claudefordesktop",
                name: "Claude"
            )
        )
        require(nativeClaude == .claudeCode)
        require(
            AgentMonitorRunningAppClassifier.source(
                for: AgentMonitorRunningApp(
                    bundleID: "ai.usemagpie.claude-desktop",
                    name: "Claude Magpie"
                )
            ) == .claudeCode,
            "installed Claude Magpie app must map to Claude Code"
        )
        require(
            AgentMonitorRunningAppClassifier.source(
                for: AgentMonitorRunningApp(
                    bundleID: "com.stablyai.orca",
                    name: "Orca",
                    isInstalledOnly: true
                )
            ) == nil,
            "a recognized installed-only app must not be treated as running"
        )
        require(
            AgentMonitorRunningAppClassifier.source(
                for: AgentMonitorRunningApp(
                    bundleID: "com.orcaslicer.mac",
                    name: "OrcaSlicer"
                )
            ) == nil,
            "unrelated Orca-named apps must not be treated as coding agents"
        )
        require(
            AgentMonitorRunningAppClassifier.source(
                for: AgentMonitorRunningApp(
                    bundleID: "com.example.antigravity-notebook",
                    name: "Notes"
                )
            ) == nil,
            "unrelated bundle substrings must not be treated as Antigravity"
        )

        // Pending highlight persists through viewing and clears only after handling.
        model.openAgent(hostKey: studyKey, source: .claudeCode)
        require(model.selectedGroup == .pending)
        model.selectTask("task-sample-input")
        let pendingTask = model.snapshot.tasks.first(where: { $0.id == "task-sample-input" })!
        require(model.hasPendingHighlight(pendingTask), "viewing pending task must not clear yellow dot")
        require(model.highlights(for: pendingTask) == [.pending])
        model.markPendingTaskHandled("task-sample-input")
        require(!model.hasPendingHighlight(pendingTask), "handled pending task must lose yellow dot")
        require(model.agentSummary(hostKey: studyKey, source: .claudeCode)?.highlights.pending == 0)
        require(model.controlledHostSummaries.first(where: { $0.hostKey == studyKey })?.highlights.pending == 1)

        let refreshedPending = AgentMonitorTask(
            id: pendingTask.id,
            source: pendingTask.source,
            hostAlias: pendingTask.hostAlias,
            projectAlias: pendingTask.projectAlias,
            sessionAlias: pendingTask.sessionAlias,
            phase: .waitingInput,
            waitReason: .userInput,
            confidence: pendingTask.confidence,
            coverage: pendingTask.coverage,
            observedAt: pendingTask.observedAt,
            updatedAt: now.addingTimeInterval(2),
            lastProgressAt: pendingTask.lastProgressAt,
            actionable: true,
            stale: false,
            resolution: .active,
            authorizationID: pendingTask.authorizationID,
            authorizationRevision: pendingTask.authorizationRevision,
            turns: pendingTask.turns,
            timeline: pendingTask.timeline,
            projectLabel: pendingTask.projectLabel,
            taskLabel: pendingTask.taskLabel
        )
        let pendingDelta = AgentMonitorDelta(
            streamID: base.streamID,
            rangeID: 2,
            watermark: base.watermark + 2,
            observedAt: now.addingTimeInterval(2),
            sources: [],
            upsertedTasks: [refreshedPending],
            resolvedTaskIDs: [],
            revokedAuthorizationIDs: [],
            connection: nil
        )
        require(model.apply(delta: pendingDelta, now: now.addingTimeInterval(2)))
        let updatedPending = model.snapshot.tasks.first(where: { $0.id == "task-sample-input" })!
        require(model.hasPendingHighlight(updatedPending), "new pending update must re-arm yellow dot")

        // Escape walks back through hierarchy levels before dismissing the panel.
        model.navigateToControlledHosts()
        require(!model.handleEscape(), "root Escape still dismisses the panel")
        model.openHost(studyKey)
        require(model.handleEscape())
        require(model.selectedHostKey == nil)
        model.openHost(studyKey)
        model.openAgent(hostKey: studyKey, source: .codex)
        require(model.handleEscape())
        require(model.selectedHostKey == studyKey && model.selectedAgentSource == nil)
        require(model.handleEscape())
        require(model.selectedHostKey == nil)

        // Authorized host display alias replaces the masked host identity.
        let authorization = AgentMonitorAuthorization(
            id: "grant-device-alias",
            deviceAlias: "本机观察端",
            hostAlias: "主机 deadbeef",
            direction: .hostToObserver,
            purpose: .statusProjection,
            revision: 1,
            issuedAt: now,
            expiresAt: now.addingTimeInterval(3_600),
            scopes: ["status.read", "codex"],
            isMuted: false,
            revokedAt: nil,
            revokedReason: nil,
            runtimeRole: .observer,
            hostDeviceID: "remote-device-12345678"
        )
        var aliasSnapshot = AgentMonitorSnapshot.waitingForRuntime(now: now)
        aliasSnapshot.authorizations = [authorization]
        let aliasModel = AgentMonitorPanelModel(snapshot: aliasSnapshot, now: now)
        aliasModel.registerHostDisplayAlias(
            deviceID: "remote-device-12345678",
            alias: "公司 Mac"
        )
        require(aliasModel.displayHostName(forHostAlias: "主机 deadbeef") == "公司 Mac")
        let aliasHost = aliasModel.controlledHostSummaries.first
        require(aliasHost?.hostKey == "主机 deadbeef")
        require(aliasHost?.displayName == "公司 Mac")
        require(aliasHost?.agents.isEmpty == true)
        aliasModel.openHost("主机 deadbeef")
        require(aliasModel.selectedHostKey == "主机 deadbeef")

        // Hierarchy navigation does not auto-open task detail or clear red
        // highlights, and authorization expiry returns to the host root.
        let hierarchyModel = AgentMonitorPanelModel(snapshot: base, now: now)
        hierarchyModel.updateRunningApps(
            hostKey: studyKey,
            apps: [
                AgentMonitorRunningApp(bundleID: "com.openai.codex", name: "Codex"),
                AgentMonitorRunningApp(bundleID: "com.orcaproject.orca", name: "Orca"),
            ]
        )
        hierarchyModel.openHost(studyKey)
        hierarchyModel.openAgent(hostKey: studyKey, source: .orca)
        require(
            hierarchyModel.count(for: .all) == 1,
            "hierarchy all count must be scoped to the selected agent"
        )
        hierarchyModel.selectGroup(.all)
        require(
            hierarchyModel.hierarchyTasks(
                hostKey: studyKey,
                source: .orca,
                group: .all
            ).map(\.id) == ["task-sample-completed"],
            "agent all group must include all tasks from that agent only"
        )
        hierarchyModel.selectGroup(.ended)
        require(
            hierarchyModel.selectedTaskID == nil,
            "selecting a hierarchy group must wait for a task click"
        )
        let studyEnded = hierarchyModel.snapshot.tasks.first {
            $0.hostAlias == studyKey
                && $0.source == .orca
                && $0.group == .ended
        }
        require(studyEnded != nil)
        require(
            hierarchyModel.hasUnseenEndedHighlight(studyEnded!),
            "group navigation must preserve the ended reminder"
        )
        hierarchyModel.selectTask(studyEnded!.id)
        require(
            !hierarchyModel.hasUnseenEndedHighlight(studyEnded!),
            "explicit task viewing clears the ended reminder"
        )

        var shortGrant = authorization
        shortGrant.expiresAt = now.addingTimeInterval(2)
        var shortSnapshot = aliasSnapshot
        shortSnapshot.authorizations = [shortGrant]
        let expiryModel = AgentMonitorPanelModel(snapshot: shortSnapshot, now: now)
        expiryModel.openHost("主机 deadbeef")
        require(expiryModel.selectedHostKey == "主机 deadbeef")
        expiryModel.tick(now: now.addingTimeInterval(3))
        require(
            expiryModel.selectedHostKey == nil,
            "expired authorization must clear stale hierarchy navigation"
        )
    }

    static func testBundleFreshnessAndProjectionCopy() {
        let launch = AgentMonitorExecutableIdentity(
            path: "/Applications/OpenUU.app/Contents/MacOS/OpenUU",
            modificationTime: 100,
            fileSize: 4096,
            fileNumber: 11
        )
        let replaced = AgentMonitorExecutableIdentity(
            path: launch.path,
            modificationTime: 200,
            fileSize: 8192,
            fileNumber: 12
        )
        require(
            !AgentMonitorBundleFreshness.hasChanged(from: nil, to: replaced),
            "missing launch identity must not raise a false freshness warning"
        )
        require(
            !AgentMonitorBundleFreshness.hasChanged(from: launch, to: nil),
            "missing current identity must not raise a false freshness warning"
        )
        require(
            !AgentMonitorBundleFreshness.hasChanged(from: launch, to: launch),
            "unchanged executable must keep the current process valid"
        )
        require(
            AgentMonitorBundleFreshness.hasChanged(from: launch, to: replaced),
            "replaced on-disk executable must require an app restart"
        )
        require(
            AgentMonitorBundleFreshness.hasChanged(
                from: launch,
                to: AgentMonitorExecutableIdentity(
                    path: launch.path,
                    modificationTime: launch.modificationTime,
                    fileSize: launch.fileSize,
                    fileNumber: 99
                )
            ),
            "in-place bundle replacement must be detected even with preserved metadata"
        )

        let probeDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("openuu-bundle-freshness-\(UUID().uuidString)")
        let probePath = probeDirectory.appendingPathComponent("OpenUU").path
        try? FileManager.default.createDirectory(
            at: probeDirectory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: probeDirectory) }
        FileManager.default.createFile(atPath: probePath, contents: Data("old".utf8))
        let initialExecutable = AgentMonitorBundleFreshness.executableIdentity(atPath: probePath)
        try? FileManager.default.removeItem(atPath: probePath)
        FileManager.default.createFile(atPath: probePath, contents: Data("new-binary".utf8))
        let replacedExecutable = AgentMonitorBundleFreshness.executableIdentity(atPath: probePath)
        require(initialExecutable != nil && replacedExecutable != nil)
        require(
            AgentMonitorBundleFreshness.hasChanged(
                from: initialExecutable,
                to: replacedExecutable
            ),
            "real filesystem replacement must be detected from executable metadata"
        )

        let filtered = AgentMonitorProjectionCopy.taskEmptyStateMessage(
            .init(
                hasFilters: true,
                hasRuntimeObservation: true,
                hostReady: true,
                observerReady: true,
                hasProjectionStream: true,
                hasTasks: true
            )
        )
        require(filtered.contains("调整来源、未读或搜索条件"))

        let observerReady = AgentMonitorProjectionCopy.taskEmptyStateMessage(
            .init(
                hasFilters: false,
                hasRuntimeObservation: true,
                hostReady: false,
                observerReady: true,
                hasProjectionStream: false,
                hasTasks: false
            )
        )
        require(observerReady.contains("正在等待远端首帧"))
        require(observerReady.contains("完全退出并重新打开"))
        require(observerReady.contains("r6 或更新版本"))
        require(!observerReady.contains("尚未接入"))
        require(!observerReady.contains("未接入"))

        let hostReady = AgentMonitorProjectionCopy.taskEmptyStateMessage(
            .init(
                hasFilters: false,
                hasRuntimeObservation: true,
                hostReady: true,
                observerReady: false,
                hasProjectionStream: false,
                hasTasks: false
            )
        )
        require(hostReady.contains("Codex JSONL 只读采集已就绪"))
        require(hostReady.contains("不会展示样例或虚构任务"))

        let streamWithTasksElsewhere = AgentMonitorProjectionCopy.taskEmptyStateMessage(
            .init(
                hasFilters: false,
                hasRuntimeObservation: true,
                hostReady: false,
                observerReady: true,
                hasProjectionStream: true,
                hasTasks: true
            )
        )
        require(streamWithTasksElsewhere.contains("当前分组暂无可显示任务"))
        require(streamWithTasksElsewhere.contains("可切换分组查看"))

        let emptyProjection = AgentMonitorProjectionCopy.taskEmptyStateMessage(
            .init(
                hasFilters: false,
                hasRuntimeObservation: true,
                hostReady: false,
                observerReady: true,
                hasProjectionStream: true,
                hasTasks: false
            )
        )
        require(emptyProjection.contains("当前未发现可显示任务"))
        require(!emptyProjection.contains("尚未接入"))

        let preRuntime = AgentMonitorProjectionCopy.taskEmptyStateMessage(
            .init(
                hasFilters: false,
                hasRuntimeObservation: false,
                hostReady: false,
                observerReady: false,
                hasProjectionStream: false,
                hasTasks: false
            )
        )
        require(preRuntime.contains("不会推测缺失状态或展示样例"))
        require(!preRuntime.contains("尚未接入"))

        let disconnected = AgentMonitorProjectionCopy.taskEmptyStateMessage(
            .init(
                hasFilters: false,
                hasRuntimeObservation: true,
                hostReady: false,
                observerReady: false,
                hasProjectionStream: false,
                hasTasks: false
            )
        )
        require(disconnected.contains("等待连接、授权或真实任务"))
        require(!disconnected.contains("已就绪"))

        require(AgentMonitorProjectionCopy.capabilitySummary.contains("Snapshot/Delta 投影解码"))
        require(AgentMonitorProjectionCopy.capabilitySummary.contains("Codex JSONL 只读采集"))
        require(!AgentMonitorProjectionCopy.capabilitySummary.contains("投影解码尚未接入"))
        require(AgentMonitorProjectionCopy.capabilitySummary.contains("不展示样例或虚构任务"))
        require(!AgentMonitorProjectionCopy.projectionWaitingWatermark.contains("尚未接入"))

        let macosAppRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let appSource = try? String(
            contentsOfFile: macosAppRoot
                .appendingPathComponent("Sources/OpenUUApp/App/OpenUUApp.swift")
                .path,
            encoding: .utf8
        )
        require(
            appSource?.contains("AgentMonitorBundleFreshness.captureProcessLaunchExecutable()") == true,
            "app startup must snapshot the executable before an update can replace it"
        )
        require(
            appSource?.contains("build=\\(AppVersion.build)") == true,
            "launch log must include the running build number"
        )
        require(
            appSource?.contains("latestAppListPushTokenBySession[session] == pushToken") == true,
            "concurrent running-app list pushes must reject stale snapshots"
        )

        let peerSessionSource = try? String(
            contentsOfFile: macosAppRoot
                .appendingPathComponent("Sources/OpenUUApp/Client/RemotePeerSession.swift")
                .path,
            encoding: .utf8
        )
        require(
            peerSessionSource?.contains("case \"list_apps_resp\":") == true
                && peerSessionSource?.contains("self.phase.isConnected") == true,
            "late app-list responses after disconnect must be ignored"
        )
        let entryControllerSource = try? String(
            contentsOfFile: macosAppRoot
                .appendingPathComponent("Sources/OpenUUApp/App/AgentMonitorEntryController.swift")
                .path,
            encoding: .utf8
        )
        require(
            entryControllerSource?.contains("remoteDeviceIDBySessionID[sessionID] == remote") == true,
            "late app-list callbacks must match the active remote device"
        )

        let coordinatorSource = try? String(
            contentsOfFile: macosAppRoot
                .appendingPathComponent("Sources/OpenUUApp/App/AgentMonitorRuntimeCoordinator.swift")
                .path,
            encoding: .utf8
        )
        require(
            coordinatorSource?.contains("installedExecutableChangedSinceLaunch()") == true
                && coordinatorSource?.contains("bundle_replaced_requires_restart") == true,
            "runtime must detect and log an on-disk app update that still needs a restart"
        )
        require(
            coordinatorSource?.contains("AgentMonitorApprovalHookConfigInstaller.previewInstall()") == true
                && coordinatorSource?.contains("approval_hook_installed") == true,
            "approving native-action access must install the Codex permission hook"
        )
        require(
            coordinatorSource?.contains("observer_projection_decode") == true
                && coordinatorSource?.contains("host_projection_send") == true,
            "projection failures must emit privacy-safe stage codes"
        )

        let tasksSource = try? String(
            contentsOfFile: macosAppRoot
                .appendingPathComponent(
                    "Sources/OpenUUApp/Views/AgentMonitorPanel/AgentMonitorPanelTasksView.swift"
                )
                .path,
            encoding: .utf8
        )
        require(
            tasksSource?.contains("AgentMonitorProjectionCopy.taskEmptyStateMessage") == true,
            "task empty state must use the live projection capability copy"
        )
        require(
            tasksSource?.contains("投影解码尚未接入") == false,
            "task empty state must not claim projection decoding is missing"
        )

        let secondarySource = try? String(
            contentsOfFile: macosAppRoot
                .appendingPathComponent(
                    "Sources/OpenUUApp/Views/AgentMonitorPanel/AgentMonitorPanelSecondaryViews.swift"
                )
                .path,
            encoding: .utf8
        )
        require(
            secondarySource?.contains("AgentMonitorProjectionCopy.capabilitySummary") == true,
            "connection panel must describe the active projection capability"
        )
        require(
            secondarySource?.contains("任务投影解码尚未接入") == false,
            "connection panel must not retain the stale r4 capability disclaimer"
        )
    }

    static func testRemoteOpenActions() {
        let remoteDeviceID = "a83e2bee12345678"
        let hostKey = AgentMonitorRuntimeAlias.host(remoteDeviceID)
        let authorization = AgentMonitorAuthorization(
            id: "grant-remote-open",
            deviceAlias: "本机观察端",
            hostAlias: hostKey,
            direction: .hostToObserver,
            purpose: .statusProjection,
            revision: 1,
            issuedAt: now,
            expiresAt: now.addingTimeInterval(3_600),
            scopes: ["status.read", "metadata.read", "codex", "claude", "orca"],
            isMuted: false,
            revokedAt: nil,
            revokedReason: nil,
            runtimeRole: .observer,
            hostDeviceID: remoteDeviceID
        )
        var snapshot = AgentMonitorSnapshot.waitingForRuntime(now: now)
        snapshot.authorizations = [authorization]
        let model = AgentMonitorPanelModel(snapshot: snapshot, now: now)
        model.updateRunningApps(
            hostKey: hostKey,
            apps: [
                AgentMonitorRunningApp(
                    bundleID: "ai.usemagpie.claude-desktop",
                    name: "Claude Magpie"
                ),
                AgentMonitorRunningApp(
                    bundleID: "com.anthropic.claudefordesktop",
                    name: "Claude"
                ),
                AgentMonitorRunningApp(
                    bundleID: "com.openai.codex.helper",
                    name: "Codex Helper"
                ),
                AgentMonitorRunningApp(
                    bundleID: "com.openai.codex",
                    name: "Codex"
                ),
                AgentMonitorRunningApp(
                    bundleID: "com.stablyai.orca",
                    name: "Orca",
                    isInstalledOnly: true
                ),
            ]
        )

        let host = model.controlledHostSummaries.first(where: { $0.hostKey == hostKey })
        require(host?.hostDeviceID == remoteDeviceID, "host summary must expose observer issuer device id")
        require(host?.agents.count == 2, "only installed-only apps are excluded from started agents")
        require(
            model.runningApp(hostKey: hostKey, source: .claudeCode)?.bundleID
                == "com.anthropic.claudefordesktop",
            "native Claude Desktop must win over Claude Magpie when both are running"
        )
        require(
            model.runningApp(hostKey: hostKey, source: .codex)?.bundleID == "com.openai.codex",
            "exact canonical Codex bundle must win over helper bundles"
        )
        require(
            model.runningApp(hostKey: hostKey, source: .orca) == nil,
            "installed-only Orca must not expose an open-app action"
        )
        require(host != nil)
        let currentHost = host!

        // Missing handler fails closed and shows a banner instead of pretending success.
        let missingHandler = model.openRemoteDesktop(for: currentHost)
        require(!missingHandler.succeeded)
        require(model.banner?.style == .error)
        require(model.banner?.message.contains("尚未就绪") == true)

        var desktopCalls: [(String, String?)] = []
        model.openRemoteDesktopHandler = { key, deviceID in
            desktopCalls.append((key, deviceID))
            return .success("已在远端打开整台桌面。")
        }
        let desktopResult = model.openRemoteDesktop(for: currentHost)
        require(desktopResult.succeeded)
        require(desktopCalls.count == 1)
        require(desktopCalls[0].0 == hostKey)
        require(desktopCalls[0].1 == remoteDeviceID)
        require(model.banner?.style == .info)

        let claude = model.agentSummary(hostKey: hostKey, source: .claudeCode)
        require(claude != nil)
        var appCalls: [(String, String?, AgentMonitorSource, String, String)] = []
        model.openRemoteAppHandler = { key, deviceID, source, bundleID, appName in
            appCalls.append((key, deviceID, source, bundleID, appName))
            return .success("已请求在远端打开 \(appName)。")
        }
        let appResult = model.openRemoteApp(for: claude!, host: currentHost)
        require(appResult.succeeded)
        require(appCalls.count == 1)
        require(appCalls[0].0 == hostKey)
        require(appCalls[0].1 == remoteDeviceID)
        require(appCalls[0].2 == .claudeCode)
        require(appCalls[0].3 == "com.anthropic.claudefordesktop")
        require(appCalls[0].4 == "Claude")

        let notRunning = AgentMonitorAgentSummary(
            hostKey: hostKey,
            hostDisplayName: currentHost.displayName,
            source: .orca,
            taskCount: 0,
            highlights: AgentMonitorHighlightCounts(),
            latestUpdatedAt: now
        )
        let missingApp = model.openRemoteApp(for: notRunning, host: currentHost)
        require(!missingApp.succeeded)
        require(appCalls.count == 1, "missing running app must not call the remote opener")
        require(model.banner?.style == .error)

        model.openRemoteAppHandler = { _, _, _, _, _ in
            .failure("远端连接尚未建立。")
        }
        let failedApp = model.openRemoteApp(for: claude!, host: currentHost)
        require(!failedApp.succeeded)
        require(model.banner?.message == "远端连接尚未建立。")

        model.clearRunningApps(deviceID: remoteDeviceID)
        require(model.runningApp(hostKey: hostKey, source: .claudeCode) == nil)
        require(
            model.controlledHostSummaries.first(where: { $0.hostKey == hostKey })?
                .agents.isEmpty == true,
            "disconnect must clear started apps while authorization host remains listed"
        )

        let macosAppRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let entrySource = try? String(
            contentsOfFile: macosAppRoot
                .appendingPathComponent("Sources/OpenUUApp/App/AgentMonitorEntryController.swift")
                .path,
            encoding: .utf8
        )
        require(entrySource?.contains("model.openRemoteDesktopHandler =") == true)
        require(entrySource?.contains("model.openRemoteAppHandler =") == true)
        require(entrySource?.contains("performOpenRemoteDesktop(") == true)
        require(entrySource?.contains("performOpenRemoteApp(") == true)
        require(entrySource?.contains("resolveRemoteDeviceID(") == true)
        require(entrySource?.contains("reason: .remoteWindowOpened") == true)
        require(entrySource?.contains("openRemoteDesktopAction = openRemoteDesktop") == true)
        require(entrySource?.contains("openRemoteAppAction = openRemoteApp") == true)

        let appSource = try? String(
            contentsOfFile: macosAppRoot
                .appendingPathComponent("Sources/OpenUUApp/App/OpenUUApp.swift")
                .path,
            encoding: .utf8
        )
        require(appSource?.contains("openRemoteDesktop: { [weak state] hostKey, hostDeviceID in") == true)
        require(appSource?.contains("openRemoteApp: { [weak state] hostKey, hostDeviceID, source, bundleID, appName in") == true)
        require(appSource?.contains("state.openRemoteDesktop(") == true)
        require(appSource?.contains("state.openRemoteApp(") == true)
        require(appSource?.contains("session.openFullDesktop()") == true)
        require(appSource?.contains("connectDevice(device, autoOpenDesktop: true)") == true)
        require(appSource?.contains("session.openApp(existing)") == true)
        require(appSource?.contains("session.openAppByBundleID(cleanBundleID, fallbackName: appName)") == true)

        let controllerSource = try? String(
            contentsOfFile: macosAppRoot
                .appendingPathComponent(
                    "Sources/OpenUUApp/Views/AgentMonitorPanel/AgentMonitorPanelController.swift"
                )
                .path,
            encoding: .utf8
        )
        require(controllerSource?.contains("case remoteWindowOpened") == true)
    }

    // MARK: - r11 Multi-Source Wire & CLI Active Sessions

    static func testThirteenSourceWireAndCLIActiveSessions() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expectedRawValues = [
            "codex", "orca", "claude", "antigravity", "zcode",
            "minimax_code", "kimi_code", "cursor", "deepseek_harness",
            "workbuddy", "codebuddy", "trae", "t3_code", "gemini",
        ]
        require(
            AgentMonitorSource.allCases.map(\.rawValue) == expectedRawValues,
            "14 sources must keep the fixed FFI mask order"
        )
        let cliOnly: Set<AgentMonitorSource> = [.kimiCode, .deepseekHarness, .codebuddy, .t3Code]
        require(
            AgentMonitorSource.allCases.filter(\.isCLIOnly) == Array(cliOnly).sorted {
                expectedRawValues.firstIndex(of: $0.rawValue)!
                    < expectedRawValues.firstIndex(of: $1.rawValue)!
            },
            "only CLI-first sources use active-session launch inference"
        )

        let authorization = AgentMonitorAuthorization(
            id: "grant-r11",
            deviceAlias: "观察端",
            hostAlias: "主机 r11aaaa",
            direction: .hostToObserver,
            purpose: .statusProjection,
            revision: 1,
            issuedAt: now.addingTimeInterval(-10),
            expiresAt: now.addingTimeInterval(3_600),
            scopes: ["status.read", "metadata.read"] + expectedRawValues,
            isMuted: false,
            revokedAt: nil,
            revokedReason: nil,
            runtimeRole: .observer
        )
        let context = AgentMonitorProjectionMappingContext(
            preferredAuthorizationID: authorization.id,
            preferredAuthorizationRevision: authorization.revision,
            authorizations: [authorization],
            connection: AgentMonitorSnapshot.waitingForRuntime(now: now).connection,
            notifications: [],
            now: now,
            allowsSafeMetadata: true
        )
        let observedMs = UInt64(now.addingTimeInterval(-30).timeIntervalSince1970 * 1_000)
        func sourcePayload(_ source: AgentMonitorSource) -> [String: Any] {
            [
                "source": source.rawValue,
                "status": "ok",
                "host_version": "\(source.displayName) test",
                "coverage": "SQLite metadata (read-only - test)",
                "confidence": "reported",
                "observed_at_ms": Int(observedMs),
            ]
        }
        func recordPayload(
            _ source: AgentMonitorSource,
            id: String,
            phase: String,
            projectLabel: String?,
            taskLabel: String?
        ) -> [String: Any] {
            var value: [String: Any] = [
                "task_id": "task:\(id)",
                "canonical_session_id": "session:\(id)",
                "turn_id": "turn:\(id)",
                "source": source.rawValue,
                "host_alias": "主机 r11aaaa",
                "project_alias": "\(source.displayName) 项目 #\(id.prefix(8))",
                "session_alias": "会话 #\(id.prefix(8))",
                "phase": phase,
                "wait_reason": "unspecified",
                "confidence": "reported",
                "coverage": "SQLite metadata (read-only - test)",
                "observed_at_ms": Int(observedMs),
                "updated_at_ms": Int(observedMs),
                "last_progress_at_ms": Int(observedMs),
                "actionable": false,
                "stale": false,
            ]
            if let projectLabel { value["project_label"] = projectLabel }
            if let taskLabel { value["task_label"] = taskLabel }
            return value
        }
        let snapshotJSON: [String: Any] = [
            "frame_tag": 15,
            "snapshot": [
                "stream_id": "agent-monitor-r11-test",
                "watermark": 1,
                "earliest_replayable": 0,
                "generated_at_ms": Int(observedMs),
                "sources": AgentMonitorSource.allCases.map(sourcePayload),
                "records": [
                    recordPayload(
                        .kimiCode,
                        id: "aaaa1111",
                        phase: "running",
                        projectLabel: "kimi-proj",
                        taskLabel: "显式名称"
                    ),
                    recordPayload(
                        .workbuddy,
                        id: "bbbb2222",
                        phase: "running",
                        projectLabel: "workbuddy-proj",
                        taskLabel: nil
                    ),
                ],
            ],
        ]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: snapshotJSON),
              let json = String(data: jsonData, encoding: .utf8),
              case .snapshot(let payload)? = AgentMonitorProjectionWireCodec.decode(json),
              let mapped = AgentMonitorProjectionWireMapper.mapSnapshot(payload, context: context) else {
            fatalError("13-source snapshot must decode and map")
        }
        require(mapped.sources.map(\.source) == AgentMonitorSource.allCases)
        require(mapped.tasks.count == 2)
        require(mapped.tasks.allSatisfy { $0.projectLabel != nil })

        let model = AgentMonitorPanelModel(snapshot: mapped, now: now)
        let hostKey = mapped.tasks[0].hostAlias
        require(model.recentActiveSessionSources(hostKey: hostKey, now: now).contains(.kimiCode))
        require(!model.recentActiveSessionSources(hostKey: hostKey, now: now).contains(.workbuddy))
        require(model.startedSourceList(hostKey: hostKey).contains(.kimiCode),
                "recent CLI session must mark the agent as started")
        require(!model.startedSourceList(hostKey: hostKey).contains(.workbuddy),
                "GUI source must not be started without the running-app list")

        let workBuddy = AgentMonitorRunningApp(
            bundleID: "com.tencent.workbuddy.mac",
            name: "WorkBuddy"
        )
        let orcaInstalledOnly = AgentMonitorRunningApp(
            bundleID: "com.stablyai.orca",
            name: "Orca",
            isInstalledOnly: true
        )
        model.updateRunningApps(hostKey: hostKey, apps: [workBuddy, orcaInstalledOnly])
        require(model.startedSourceList(hostKey: hostKey).contains(.workbuddy))
        require(!model.startedSourceList(hostKey: hostKey).contains(.orca),
                "is_installed_only apps must not count as started")
        require(model.hostSummaries(filtered: false).first(where: { $0.hostKey == hostKey })?
            .agents.map(\.source).contains(.kimiCode) == true,
            "CLI active session must appear in the source hierarchy")

        let staleKimi = makeTask(
            base: mapped.tasks[0],
            id: mapped.tasks[0].id,
            source: .kimiCode,
            lastProgressAt: now.addingTimeInterval(-16 * 60)
        )
        let staleSnapshot = AgentMonitorSnapshot(
            streamID: mapped.streamID,
            watermark: mapped.watermark,
            earliestReplayable: mapped.earliestReplayable,
            generatedAt: mapped.generatedAt,
            sources: mapped.sources,
            tasks: [staleKimi],
            authorizations: mapped.authorizations,
            connection: mapped.connection,
            notifications: mapped.notifications
        )
        let staleModel = AgentMonitorPanelModel(snapshot: staleSnapshot, now: now)
        require(staleModel.recentActiveSessionSources(hostKey: hostKey, now: now).isEmpty,
                "CLI sessions older than 15 minutes must not count as started")
        require(!staleModel.startedSourceList(hostKey: hostKey).contains(.kimiCode))

        let appClassifierCases: [(String, String, AgentMonitorSource)] = [
            ("dev.zcode.app", "ZCode", .zcode),
            ("com.minimax.agent.cn", "MiniMax Code", .minimaxCode),
            ("com.todesktop.230313mzl4w4u92", "Cursor", .cursor),
            ("com.tencent.workbuddy.mac", "WorkBuddy", .workbuddy),
            ("com.trae.app", "TRAE", .trae),
            ("com.google.GeminiMacOS", "Gemini", .gemini),
        ]
        for (bundleID, name, source) in appClassifierCases {
            require(
                AgentMonitorRunningAppClassifier.source(
                    for: AgentMonitorRunningApp(bundleID: bundleID, name: name)
                ) == source,
                "\(name) bundle must classify as \(source)"
            )
        }
    }

    static func testAppIconsAndNativeSystemNotifications() {
        let now = Date(timeIntervalSince1970: 1_776_000_000)
        let baseSample = AgentMonitorSnapshot.waitingForRuntime(now: now)
        let model = AgentMonitorPanelModel(
            snapshot: baseSample,
            now: now
        )

        // 1. Running app icon base64 preservation & lookup
        let hostDeviceID = "device-macmini-01"
        let hostKey = AgentMonitorRuntimeAlias.host(hostDeviceID)
        model.registerHostDisplayAlias(deviceID: hostDeviceID, alias: "家里 mac mini")
        let fakeIconB64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        model.updateRunningApps(
            deviceID: hostDeviceID,
            apps: [
                AgentMonitorRunningApp(
                    bundleID: "com.google.antigravity",
                    name: "Antigravity",
                    isInstalledOnly: false,
                    iconPNGBase64: fakeIconB64
                ),
                AgentMonitorRunningApp(
                    bundleID: "com.stablyai.orca",
                    name: "Orca",
                    isInstalledOnly: false,
                    iconPNGBase64: nil
                ),
            ]
        )
        require(
            model.runningApp(hostKey: hostKey, source: .antigravity)?.iconPNGBase64 == fakeIconB64,
            "runningApp must preserve remote iconPNGBase64"
        )
        require(
            model.runningApp(for: .antigravity)?.iconPNGBase64 == fakeIconB64,
            "cross-host runningApp(for:) must resolve iconPNGBase64"
        )
        require(
            AgentMonitorRunningAppClassifier.canonicalBundleIDs(for: .antigravity) == ["com.google.antigravity"],
            "canonical bundle ID for Antigravity must match"
        )
        require(
            AgentMonitorRunningAppClassifier.canonicalBundleIDs(for: .orca) == ["com.stablyai.orca"],
            "canonical bundle ID for Orca must match"
        )

        // 2. Native system notifications: suppress historical completed on initial snapshot,
        // notify active transitions to waitingApproval & completed with explicit Agent/Project/Session.
        var received: [AgentMonitorSystemNotificationEvent] = []
        model.onSystemNotificationEvents = { events in
            received.append(contentsOf: events)
        }

        let validAuth = AgentMonitorAuthorization(
            id: "auth-notif-01",
            deviceAlias: "家里 mac mini",
            hostAlias: hostKey,
            direction: .hostToObserver,
            purpose: .statusProjection,
            revision: 1,
            issuedAt: now.addingTimeInterval(-300),
            expiresAt: now.addingTimeInterval(3600),
            scopes: ["status.read"],
            isMuted: false,
            revokedAt: nil,
            revokedReason: nil,
            runtimeRole: .observer,
            hostDeviceID: hostDeviceID
        )

        func makeNotifTask(
            id: String,
            source: AgentMonitorSource,
            project: String,
            session: String,
            phase: AgentMonitorPhase,
            coverage: String = "SQLite metadata (read-only)",
            updatedAt: Date
        ) -> AgentMonitorTask {
            AgentMonitorTask(
                id: id,
                source: source,
                hostAlias: hostKey,
                projectAlias: project,
                sessionAlias: session,
                phase: phase,
                waitReason: phase == .waitingApproval ? .approval : nil,
                confidence: .reported,
                coverage: coverage,
                observedAt: updatedAt,
                updatedAt: updatedAt,
                lastProgressAt: updatedAt,
                actionable: phase == .waitingApproval,
                stale: false,
                resolution: .active,
                authorizationID: validAuth.id,
                authorizationRevision: validAuth.revision,
                turns: [],
                timeline: [],
                projectLabel: project,
                taskLabel: session
            )
        }

        let initialCompleted = makeNotifTask(
            id: "task-old-done",
            source: .antigravity,
            project: "yc",
            session: "历史任务",
            phase: .completed,
            updatedAt: now.addingTimeInterval(-30)
        )
        let runningAgy = makeNotifTask(
            id: "task-agy-1",
            source: .antigravity,
            project: "OpenUU",
            session: "修复远程审批",
            phase: .running,
            updatedAt: now
        )
        let runningCodex = makeNotifTask(
            id: "task-codex-1",
            source: .codex,
            project: "OpenUU",
            session: "实现系统通知",
            phase: .running,
            updatedAt: now
        )

        let snap1 = snapshot(
            baseSample,
            tasks: [initialCompleted, runningAgy, runningCodex],
            authorizations: [validAuth],
            watermark: 10,
            streamID: "stream-notif-1"
        )
        require(model.apply(snapshot: snap1, now: now))
        require(
            received.isEmpty,
            "initial snapshot must NOT spam historical completed tasks"
        )

        // Transition: runningAgy -> waitingApproval, runningCodex -> completed
        let t2 = now.addingTimeInterval(5)
        let waitingAgy = makeNotifTask(
            id: "task-agy-1",
            source: .antigravity,
            project: "OpenUU",
            session: "修复远程审批",
            phase: .waitingApproval,
            coverage: "SQLite metadata (read-only) · 等待审批（执行命令）",
            updatedAt: t2
        )
        let completedCodex = makeNotifTask(
            id: "task-codex-1",
            source: .codex,
            project: "OpenUU",
            session: "实现系统通知",
            phase: .completed,
            updatedAt: t2
        )
        let snap2 = snapshot(
            baseSample,
            tasks: [initialCompleted, waitingAgy, completedCodex],
            authorizations: [validAuth],
            watermark: 11,
            streamID: "stream-notif-1"
        )
        require(model.apply(snapshot: snap2, now: t2))
        require(received.count == 2, "expected 2 notifications (waitingApproval + completed), got \(received.count)")

        let approvalEvent = received.first(where: { $0.kind == .waitingApproval })
        let completedEvent = received.first(where: { $0.kind == .completed })
        require(approvalEvent != nil, "must emit waitingApproval notification")
        require(completedEvent != nil, "must emit completed notification")
        require(approvalEvent?.notificationTitle == "Antigravity · 待审核")
        require(approvalEvent?.notificationSubtitle.contains("OpenUU") == true)
        require(approvalEvent?.notificationSubtitle.contains("家里 mac mini") == true)
        require(approvalEvent?.notificationBody.contains("Antigravity") == true)
        require(approvalEvent?.notificationBody.contains("OpenUU") == true)
        require(approvalEvent?.notificationBody.contains("修复远程审批") == true)
        require(approvalEvent?.notificationBody.contains("待审核") == true)
        require(approvalEvent?.notificationBody.contains("内容：等待审批（执行命令）") == true)

        // When waiting approval content is unavailable / generic placeholder, must show "请前往查看"
        let tNoContent = now.addingTimeInterval(6)
        let waitingNoContent = makeNotifTask(
            id: "task-agy-nocontent",
            source: .antigravity,
            project: "OpenUU",
            session: "未知审批内容会话",
            phase: .waitingApproval,
            coverage: "SQLite metadata (read-only)",
            updatedAt: tNoContent
        )
        let snapNoContent = snapshot(
            baseSample,
            tasks: [initialCompleted, waitingAgy, completedCodex, waitingNoContent],
            authorizations: [validAuth],
            watermark: 12,
            streamID: "stream-notif-1"
        )
        require(model.apply(snapshot: snapNoContent, now: tNoContent))
        let noContentEvent = received.last(where: { $0.taskID == "task-agy-nocontent" })
        require(noContentEvent != nil, "must emit notification even when approval detail is unavailable")
        require(
            noContentEvent?.notificationBody.contains("请前往查看") == true,
            "missing approval content must display 请前往查看, got: \(noContentEvent?.notificationBody ?? "nil")"
        )
        require(noContentEvent?.notificationBody.contains("未知审批内容会话") == true)
        require(noContentEvent?.notificationBody.contains("OpenUU") == true)
        require(noContentEvent?.notificationBody.contains("Antigravity") == true)

        require(completedEvent?.notificationTitle == "Codex · 已完成")
        require(completedEvent?.notificationBody.contains("Codex") == true)
        require(completedEvent?.notificationBody.contains("OpenUU") == true)
        require(completedEvent?.notificationBody.contains("实现系统通知") == true)
        require(completedEvent?.notificationBody.contains("已完成") == true)

        // Identical poll must NOT duplicate notifications
        let t3 = now.addingTimeInterval(7)
        let snap3 = snapshot(
            baseSample,
            tasks: [initialCompleted, waitingAgy, completedCodex, waitingNoContent],
            authorizations: [validAuth],
            watermark: 13,
            streamID: "stream-notif-1"
        )
        require(model.apply(snapshot: snap3, now: t3))
        require(received.count == 3, "repeated snapshot must not duplicate notifications")

        // Muting suppresses notifications
        model.toggleAllMuted()
        let t4 = now.addingTimeInterval(10)
        let completedAgy = makeNotifTask(
            id: "task-agy-1",
            source: .antigravity,
            project: "OpenUU",
            session: "修复远程审批",
            phase: .completed,
            updatedAt: t4
        )
        let snap4 = snapshot(
            baseSample,
            tasks: [initialCompleted, completedAgy, completedCodex, waitingNoContent],
            authorizations: [validAuth],
            watermark: 14,
            streamID: "stream-notif-1"
        )
        require(model.apply(snapshot: snap4, now: t4))
        require(received.count == 3, "isAllMuted must suppress system notifications")

        // Unmute and test focusTaskByID
        model.toggleAllMuted()
        require(model.focusTaskByID("task-agy-1"), "focusTaskByID must find existing task")
        require(model.selectedHostKey == hostKey)
        require(model.selectedAgentSource == .antigravity)
        require(model.selectedTaskID == "task-agy-1")
    }

    static func testMultiTurnAccumulationNotepadAndAgentSorting() {
        let now = Date(timeIntervalSince1970: 1_776_100_000)
        let hostDeviceID = "dev-sort-01"
        let hostKey = AgentMonitorRuntimeAlias.host(hostDeviceID)

        // 1. Turn number codec + Projection wire multi-turn decoding & accumulation
        let encodedTurn5 = AgentMonitorTurnNumberCodec.encode(turnNumber: 5, digest: "abcdef0123456789")
        require(AgentMonitorTurnNumberCodec.decodeTurnNumber(from: encodedTurn5) == 5, "must decode encoded turn number 5")

        let validAuth = AgentMonitorAuthorization(
            id: "auth-r17",
            deviceAlias: "Mac Mini",
            hostAlias: hostKey,
            direction: .hostToObserver,
            purpose: .statusProjection,
            revision: 1,
            issuedAt: now.addingTimeInterval(-300),
            expiresAt: now.addingTimeInterval(3600),
            scopes: ["status.read", "metadata.read"],
            isMuted: false,
            revokedAt: nil,
            revokedReason: nil,
            runtimeRole: .observer,
            hostDeviceID: hostDeviceID
        )
        let wireContext = AgentMonitorProjectionMappingContext(
            authorizations: [validAuth],
            connection: AgentMonitorSnapshot.waitingForRuntime(now: now).connection,
            now: now,
            allowsSafeMetadata: true
        )
        let t1Ms = UInt64((now.addingTimeInterval(-120).timeIntervalSince1970) * 1_000)
        let t2Ms = UInt64((now.addingTimeInterval(-60).timeIntervalSince1970) * 1_000)
        let t3Ms = UInt64((now.addingTimeInterval(-10).timeIntervalSince1970) * 1_000)
        let wireSnapshotJSON = """
        {
          "stream_id": "stream-turns-1",
          "watermark": 10,
          "earliest_replayable": 1,
          "generated_at_ms": \(t3Ms),
          "sources": [
            {"source": "codex", "status": "ok", "host_version": "Codex", "coverage": "Codex JSONL", "confidence": "reported", "observed_at_ms": \(t3Ms)},
            {"source": "antigravity", "status": "ok", "host_version": "Antigravity", "coverage": "SQLite", "confidence": "reported", "observed_at_ms": \(t3Ms)}
          ],
          "records": [
            {
              "task_id": "task:codex-turn-1",
              "canonical_session_id": "session:codex-multi",
              "turn_id": "turn:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
              "source": "codex",
              "host_alias": "\(hostKey)",
              "project_alias": "OpenUU",
              "session_alias": "会话 #multi",
              "phase": "completed",
              "wait_reason": "unspecified",
              "confidence": "reported",
              "coverage": "Codex JSONL",
              "observed_at_ms": \(t1Ms),
              "updated_at_ms": \(t1Ms),
              "last_progress_at_ms": \(t1Ms),
              "actionable": false,
              "stale": false
            },
            {
              "task_id": "task:codex-turn-2",
              "canonical_session_id": "session:codex-multi",
              "turn_id": "turn:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
              "source": "codex",
              "host_alias": "\(hostKey)",
              "project_alias": "OpenUU",
              "session_alias": "会话 #multi",
              "phase": "running",
              "wait_reason": "unspecified",
              "confidence": "reported",
              "coverage": "Codex JSONL",
              "observed_at_ms": \(t2Ms),
              "updated_at_ms": \(t2Ms),
              "last_progress_at_ms": \(t2Ms),
              "actionable": false,
              "stale": false
            },
            {
              "task_id": "task:agy-turn-5",
              "canonical_session_id": "session:agy-single",
              "turn_id": "\(encodedTurn5)",
              "source": "antigravity",
              "host_alias": "\(hostKey)",
              "project_alias": "OpenUU",
              "session_alias": "会话 #agy",
              "phase": "running",
              "wait_reason": "unspecified",
              "confidence": "reported",
              "coverage": "SQLite",
              "observed_at_ms": \(t3Ms),
              "updated_at_ms": \(t3Ms),
              "last_progress_at_ms": \(t3Ms),
              "actionable": false,
              "stale": false
            }
          ]
        }
        """
        let wireDecoder = JSONDecoder()
        wireDecoder.keyDecodingStrategy = .convertFromSnakeCase
        let decodedWire = try? wireDecoder.decode(
            AgentMonitorProjectionSnapshotPayload.self,
            from: Data(wireSnapshotJSON.utf8)
        )
        require(decodedWire != nil, "multi-turn wire snapshot must decode")
        let mappedSnap = AgentMonitorProjectionWireMapper.mapSnapshot(decodedWire!, context: wireContext)
        require(mappedSnap != nil, "multi-turn snapshot must map")

        let model = AgentMonitorPanelModel(
            snapshot: AgentMonitorSnapshot.waitingForRuntime(now: now),
            now: now
        )
        require(model.apply(snapshot: mappedSnap!, now: now))
        let codexTask2 = model.snapshot.tasks.first(where: { $0.id == "task:codex-turn-2" })!
        let codexTurns = model.sessionTurns(for: codexTask2)
        require(codexTurns.map(\.number) == [1, 2], "Codex multi-turn session must report turns [1, 2], got \(codexTurns.map(\.number))")

        let agyTask = model.snapshot.tasks.first(where: { $0.id == "task:agy-turn-5" })!
        let agyTurns = model.sessionTurns(for: agyTask)
        require(agyTurns.map(\.number) == [5], "Antigravity encoded turn 5 must report turn 5, got \(agyTurns.map(\.number))")

        // Next snapshot advances Antigravity to turn 6; model must accumulate turns [5, 6]!
        let encodedTurn6 = AgentMonitorTurnNumberCodec.encode(turnNumber: 6, digest: "fedcba9876543210")
        let t4 = now.addingTimeInterval(5)
        let agyTask6 = AgentMonitorTask(
            id: "task:agy-turn-6",
            source: .antigravity,
            hostAlias: hostKey,
            projectAlias: "OpenUU",
            sessionAlias: "会话 #agy",
            phase: .completed,
            waitReason: nil,
            confidence: .reported,
            coverage: "SQLite",
            observedAt: t4,
            updatedAt: t4,
            lastProgressAt: t4,
            actionable: false,
            stale: false,
            resolution: .active,
            authorizationID: validAuth.id,
            authorizationRevision: validAuth.revision,
            turns: [AgentMonitorTurn(id: encodedTurn6, number: 6, phase: .completed, waitReason: nil, startedAt: t4, endedAt: t4, confidence: .reported)],
            timeline: []
        )
        var snapNext = mappedSnap!
        snapNext.watermark = 11
        snapNext.tasks = [codexTask2, agyTask6]
        require(model.apply(snapshot: snapNext, now: t4))
        let agyAccumulated = model.sessionTurns(for: agyTask6)
        require(agyAccumulated.map(\.number) == [5, 6], "Antigravity turns must accumulate across snapshots [5, 6], got \(agyAccumulated.map(\.number))")

        // 1b. Earlier waitingApproval turn must automatically close as completed when a newer turn starts
        let agyTurn4WaitingStart = now.addingTimeInterval(-600)
        let agyTurn5Start = now.addingTimeInterval(-120)
        let agyTaskTurn4Waiting = AgentMonitorTask(
            id: "task-agy-waiting-fix",
            source: .antigravity,
            hostAlias: hostKey,
            projectAlias: "proj-openuu",
            sessionAlias: "sess-agy-waiting-fix",
            phase: .waitingApproval,
            waitReason: .approval,
            confidence: .reported,
            coverage: "SQLite",
            observedAt: agyTurn4WaitingStart,
            updatedAt: agyTurn4WaitingStart,
            lastProgressAt: agyTurn4WaitingStart,
            actionable: true,
            stale: false,
            resolution: .active,
            authorizationID: validAuth.id,
            authorizationRevision: validAuth.revision,
            turns: [
                AgentMonitorTurn(
                    id: "turn:n4:agy-wait",
                    number: 4,
                    phase: .waitingApproval,
                    waitReason: .approval,
                    startedAt: agyTurn4WaitingStart,
                    endedAt: nil,
                    confidence: .reported
                )
            ],
            timeline: [],
            projectLabel: "yc",
            taskLabel: "Liquid Glass Effect And Notepad"
        )
        var snapTurn4 = mappedSnap!
        snapTurn4.watermark = 14
        snapTurn4.tasks = [agyTaskTurn4Waiting]
        require(model.apply(snapshot: snapTurn4, now: agyTurn4WaitingStart))

        let agyTaskTurn5Done = AgentMonitorTask(
            id: "task-agy-waiting-fix",
            source: .antigravity,
            hostAlias: hostKey,
            projectAlias: "proj-openuu",
            sessionAlias: "sess-agy-waiting-fix",
            phase: .completed,
            waitReason: nil,
            confidence: .reported,
            coverage: "SQLite",
            observedAt: now,
            updatedAt: now,
            lastProgressAt: now,
            actionable: false,
            stale: false,
            resolution: .active,
            authorizationID: validAuth.id,
            authorizationRevision: validAuth.revision,
            turns: [
                AgentMonitorTurn(
                    id: "turn:n5:agy-done",
                    number: 5,
                    phase: .completed,
                    waitReason: nil,
                    startedAt: agyTurn5Start,
                    endedAt: now,
                    confidence: .reported
                )
            ],
            timeline: [],
            projectLabel: "yc",
            taskLabel: "Liquid Glass Effect And Notepad"
        )
        var snapTurn5 = mappedSnap!
        snapTurn5.watermark = 15
        snapTurn5.tasks = [agyTaskTurn5Done]
        require(model.apply(snapshot: snapTurn5, now: now))
        let reconciledTurns = model.sessionTurns(for: agyTaskTurn5Done)
        require(reconciledTurns.map(\.number) == [4, 5], "reconciled turns must keep [4, 5], got \(reconciledTurns.map(\.number))")
        require(
            reconciledTurns[0].phase == .completed
                && reconciledTurns[0].waitReason == nil
                && reconciledTurns[0].endedAt == agyTurn5Start,
            "superseded Turn 4 waitingApproval must close as completed with cleared waitReason and bounded endedAt, got phase=\(reconciledTurns[0].phase) wait=\(String(describing: reconciledTurns[0].waitReason)) endedAt=\(String(describing: reconciledTurns[0].endedAt))"
        )
        require(
            reconciledTurns[1].phase == .completed && reconciledTurns[1].waitReason == nil,
            "Turn 5 must remain completed"
        )

        // Verify Task Detail timeline section stays removed
        let tasksViewSource = try? String(
            contentsOfFile: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/OpenUUApp/Views/AgentMonitorPanel/AgentMonitorPanelTasksView.swift")
                .path,
            encoding: .utf8
        )
        require(
            tasksViewSource?.contains("title: \"时间线\"") == false,
            "task detail timeline section must stay removed"
        )

        // 2. Notepad CRUD, persistence, Host sync, completion toggle, and one-click copy text
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openuu-notes-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let observerNotesURL = tempDir.appendingPathComponent("observer-notes.json")
        let hostNotesURL = tempDir.appendingPathComponent("host-notes.json")
        let hostMirrorDir = tempDir.appendingPathComponent("notes-synced", isDirectory: true)

        model.enableNotePersistence(at: observerNotesURL)
        let hostModel = AgentMonitorPanelModel(
            snapshot: AgentMonitorSnapshot.waitingForRuntime(now: now),
            now: now
        )
        hostModel.enableNotePersistence(at: hostNotesURL)

        var syncedEnvelopes: [AgentMonitorNoteSyncEnvelope] = []
        model.onNoteSyncRequested = { envelope, _, _ in
            syncedEnvelopes.append(envelope)
            return hostModel.applyIncomingSyncedNote(
                envelope,
                writeHostMirror: true,
                mirrorDirectory: hostMirrorDir,
                now: now
            )
        }

        let projNote = model.saveNote(
            scope: .project,
            hostKey: hostKey,
            hostDeviceID: hostDeviceID,
            hostDisplayName: "Mac Mini",
            source: .codex,
            projectName: "OpenUU",
            sessionName: nil,
            taskID: nil,
            title: "优化通知交互",
            content: "点击横幅后直接定位到审批卡片",
            now: now
        )
        require(projNote != nil, "project note must save")
        require(projNote!.syncedToHostAt != nil, "saved note must mark syncedToHostAt when Host sync succeeds")
        require(
            projNote!.copyableText == "点击横幅后直接定位到审批卡片",
            "one-click copy must copy note content only without title, got: \(projNote!.copyableText)"
        )
        require(
            !projNote!.copyableText.contains("优化通知交互"),
            "one-click copy must not include note title"
        )
        let titleOnlyNote = AgentMonitorNote(
            hostKey: hostKey,
            hostDisplayName: "Mac Mini",
            scope: .project,
            projectName: "OpenUU",
            title: "仅标题记事本",
            content: "   \n  "
        )
        require(
            titleOnlyNote.copyableText.isEmpty,
            "one-click copy for title-only note must return empty string rather than falling back to title"
        )
        require(hostModel.notes.count == 1 && hostModel.notes[0].id == projNote!.id, "Host must receive synced project note")

        let sessNote = model.saveNote(
            scope: .session,
            hostKey: hostKey,
            hostDeviceID: hostDeviceID,
            hostDisplayName: "Mac Mini",
            source: .antigravity,
            projectName: "OpenUU",
            sessionName: "修复轮次显示",
            taskID: agyTask6.id,
            title: "验证多轮累加",
            content: "测试 Codex 和 Antigravity 轮次",
            now: now.addingTimeInterval(2)
        )
        require(sessNote != nil && sessNote!.scope == .session)
        require(model.toggleNoteCompleted(sessNote!.id, now: now.addingTimeInterval(4)))
        require(model.notes.first(where: { $0.id == sessNote!.id })?.isCompleted == true, "toggleNoteCompleted must mark note completed")
        require(hostModel.notes.first(where: { $0.id == sessNote!.id })?.isCompleted == true, "completion status must sync to Host")
        require(model.activeNoteCount == 1, "activeNoteCount must exclude completed notes")

        // Verify persistence reload
        let reloaded = AgentMonitorNoteStore.load(from: observerNotesURL)
        require(reloaded.count == 2, "notes must persist to disk")
        let mirrorFiles = (try? FileManager.default.contentsOfDirectory(
            at: hostMirrorDir.appendingPathComponent("OpenUU"),
            includingPropertiesForKeys: nil
        )) ?? []
        require(mirrorFiles.count == 2, "Host must write readable Markdown mirror files for synced notes")
        require(
            projNote!.targetDisplayLabel == "Codex · OpenUU",
            "note target display label must follow Coding Agent · Project order, got: \(projNote!.targetDisplayLabel)"
        )
        require(
            sessNote!.targetDisplayLabel == "Antigravity · OpenUU · 修复轮次显示",
            "session note target display label must follow Coding Agent · Project · Session order, got: \(sessNote!.targetDisplayLabel)"
        )

        // 2b. Optional associations (allow unassociated notes) & controlled-host selection defaults
        let noteRoutingModel = AgentMonitorPanelModel(
            snapshot: AgentMonitorSnapshot.waitingForRuntime(now: now),
            now: now
        )
        let hostDeviceA = "dev-host-alpha"
        let hostDeviceB = "dev-host-beta"
        noteRoutingModel.registerHostDisplayAlias(deviceID: hostDeviceA, alias: "Mac Studio")
        noteRoutingModel.registerHostDisplayAlias(deviceID: hostDeviceB, alias: "MacBook Pro")

        // Single connected controlled host -> defaults to syncing to that host, with optional associations empty
        noteRoutingModel.setConnectedRemoteDeviceIDs([hostDeviceA])
        noteRoutingModel.openNoteComposer()
        require(
            noteRoutingModel.noteDraft?.hostDeviceID == hostDeviceA
                && noteRoutingModel.noteDraft?.hostDisplayName == "Mac Studio"
                && noteRoutingModel.noteDraft?.requiresHostSelection == false,
            "single connected controlled host must be selected by default when creating a note"
        )
        require(
            noteRoutingModel.noteDraft?.source == nil
                && noteRoutingModel.noteDraft?.projectName.isEmpty == true
                && noteRoutingModel.noteDraft?.sessionName.isEmpty == true,
            "new note composer from Notes tab must keep Coding Agent, project, and session optional/empty"
        )

        // Multiple connected controlled hosts -> requires explicit user selection at creation time
        noteRoutingModel.setConnectedRemoteDeviceIDs([hostDeviceA, hostDeviceB])
        noteRoutingModel.openNoteComposer()
        require(
            noteRoutingModel.noteDraft?.hostKey.isEmpty == true
                && noteRoutingModel.noteDraft?.hostDeviceID == nil
                && noteRoutingModel.noteDraft?.requiresHostSelection == true,
            "multiple connected controlled hosts must prompt explicit target host selection at creation time"
        )

        // Unassociated local-only note (no Coding Agent, no project, no session, no sync host)
        var syncedTargetDeviceIDs: [String?] = []
        noteRoutingModel.onNoteSyncRequested = { _, _, targetDeviceID in
            syncedTargetDeviceIDs.append(targetDeviceID)
            return true
        }
        let unassociatedNote = noteRoutingModel.saveNote(
            hostKey: "",
            hostDeviceID: nil,
            hostDisplayName: "",
            source: nil,
            projectName: "",
            sessionName: nil,
            taskID: nil,
            title: "随手记",
            content: "先记录一个不关联任何项目与会话的想法",
            now: now
        )
        require(unassociatedNote != nil, "unassociated note must save")
        require(
            unassociatedNote!.scope == .general
                && unassociatedNote!.source == nil
                && unassociatedNote!.projectName.isEmpty
                && unassociatedNote!.sessionName == nil
                && unassociatedNote!.targetDisplayLabel == "未关联"
                && !unassociatedNote!.hasSyncTargetHost,
            "unassociated note must allow empty Coding Agent/project/session and local-only storage"
        )
        require(syncedTargetDeviceIDs.isEmpty, "local-only note must not trigger host sync")
        noteRoutingModel.syncPendingNotesToHost(
            hostKey: AgentMonitorRuntimeAlias.host(hostDeviceA),
            hostDeviceID: hostDeviceA
        )
        require(syncedTargetDeviceIDs.isEmpty, "syncPendingNotesToHost must not sync local-only notes")

        // Explicit host selection (Host B) with only Coding Agent associated
        let agentOnlyNote = noteRoutingModel.saveNote(
            hostKey: AgentMonitorRuntimeAlias.host(hostDeviceB),
            hostDeviceID: hostDeviceB,
            hostDisplayName: "MacBook Pro",
            source: .codex,
            projectName: "",
            sessionName: nil,
            taskID: nil,
            title: "Codex 通用提示词",
            content: "只关联 Coding Agent 并同步至指定被控端",
            now: now.addingTimeInterval(1)
        )
        require(
            agentOnlyNote != nil
                && agentOnlyNote!.targetDisplayLabel == "Codex"
                && agentOnlyNote!.hostDeviceID == hostDeviceB
                && syncedTargetDeviceIDs == [hostDeviceB],
            "note with explicit target host must sync specifically to that controlled host"
        )

        // 3. Coding Agent list sorting: 待处理 > 运行中 > 已结束(未消红点) > 无任务/已消红点无其他进行中任务
        let sortModel = AgentMonitorPanelModel(
            snapshot: AgentMonitorSnapshot.waitingForRuntime(now: now),
            now: now
        )
        sortModel.updateRunningApps(
            deviceID: hostDeviceID,
            apps: [
                AgentMonitorRunningApp(bundleID: "com.google.antigravity", name: "Antigravity"),
                AgentMonitorRunningApp(bundleID: "com.stablyai.orca", name: "Orca"),
                AgentMonitorRunningApp(bundleID: "com.openai.codex", name: "Codex"),
                AgentMonitorRunningApp(bundleID: "com.tencent.workbuddy.mac", name: "WorkBuddy"),
                AgentMonitorRunningApp(bundleID: "dev.zcode.app", name: "ZCode"),
            ]
        )
        func makeSortTask(id: String, source: AgentMonitorSource, phase: AgentMonitorPhase, updatedAt: Date) -> AgentMonitorTask {
            AgentMonitorTask(
                id: id,
                source: source,
                hostAlias: hostKey,
                projectAlias: "P",
                sessionAlias: "S-\(id)",
                phase: phase,
                waitReason: phase == .waitingApproval ? .approval : nil,
                confidence: .reported,
                coverage: "ok",
                observedAt: updatedAt,
                updatedAt: updatedAt,
                lastProgressAt: updatedAt,
                actionable: phase == .waitingApproval,
                stale: false,
                resolution: .active,
                authorizationID: validAuth.id,
                authorizationRevision: 1,
                turns: [],
                timeline: []
            )
        }
        let tWaiting = makeSortTask(id: "sort-wait", source: .workbuddy, phase: .waitingApproval, updatedAt: now.addingTimeInterval(-30))
        let tRunning = makeSortTask(id: "sort-run", source: .orca, phase: .running, updatedAt: now.addingTimeInterval(-20))
        let tEnded = makeSortTask(id: "sort-end", source: .zcode, phase: .completed, updatedAt: now.addingTimeInterval(-5))
        // Antigravity & Codex have 0 tasks.
        var sortSnap = AgentMonitorSnapshot.waitingForRuntime(now: now)
        sortSnap.streamID = "stream-sort"
        sortSnap.authorizations = [validAuth]
        sortSnap.tasks = [tWaiting, tRunning, tEnded]
        require(sortModel.apply(snapshot: sortSnap, now: now))

        let orderBefore = sortModel.controlledHostSummaries.first(where: { $0.hostKey == hostKey })?.agents.map(\.source) ?? []
        require(
            orderBefore == [.workbuddy, .orca, .zcode, .antigravity, .codex],
            "expected [待处理(workbuddy), 运行中(orca), 已结束未消红点(zcode), 无任务(antigravity, codex)], got \(orderBefore)"
        )

        // Viewing ZCode's ended session clears its red dot -> ZCode has no pending/running/unseen-ended tasks,
        // so it must be treated identically to 无任务状态 and sort alphabetically AFTER Antigravity & Codex!
        sortModel.selectTask(tEnded.id)
        let orderAfter = sortModel.controlledHostSummaries.first(where: { $0.hostKey == hostKey })?.agents.map(\.source) ?? []
        require(
            orderAfter == [.workbuddy, .orca, .antigravity, .codex, .zcode],
            "after clearing ended highlight, ZCode must sort in 无任务 tier [workbuddy, orca, antigravity, codex, zcode], got \(orderAfter)"
        )

        // 4. Session-level counts & filters: a session with 6 completed turns + 1 latest running turn
        // must count as 1 running session (0 ended), while preserving all 7 turns in sessionTurns(for:).
        var sessionInitSnap = AgentMonitorSnapshot.waitingForRuntime(now: now)
        sessionInitSnap.streamID = "stream-session-counts"
        sessionInitSnap.authorizations = [validAuth]
        let sessionModel = AgentMonitorPanelModel(
            snapshot: sessionInitSnap,
            now: now
        )
        sessionModel.updateRunningApps(
            deviceID: hostDeviceID,
            apps: [AgentMonitorRunningApp(bundleID: "com.openai.codex", name: "Codex")]
        )
        var multiTurnTasks: [AgentMonitorTask] = []
        for idx in 1...6 {
            let ts = now.addingTimeInterval(Double(-600 + idx * 60))
            multiTurnTasks.append(
                AgentMonitorTask(
                    id: "task-codex-s1-t\(idx)",
                    source: .codex,
                    hostAlias: hostKey,
                    projectAlias: "proj-game",
                    sessionAlias: "sess-game-1",
                    phase: .completed,
                    waitReason: nil,
                    confidence: .reported,
                    coverage: "Codex JSONL",
                    observedAt: ts,
                    updatedAt: ts,
                    lastProgressAt: ts,
                    actionable: false,
                    stale: false,
                    resolution: .active,
                    authorizationID: validAuth.id,
                    authorizationRevision: validAuth.revision,
                    turns: [
                        AgentMonitorTurn(
                            id: "turn:s1:\(idx)",
                            number: idx,
                            phase: .completed,
                            waitReason: nil,
                            startedAt: ts.addingTimeInterval(-30),
                            endedAt: ts,
                            confidence: .reported
                        )
                    ],
                    timeline: [],
                    projectLabel: "game",
                    taskLabel: "制作赛博朋克 H5 游戏第一关"
                )
            )
        }
        let runningLatest = AgentMonitorTask(
            id: "task-codex-s1-t7",
            source: .codex,
            hostAlias: hostKey,
            projectAlias: "proj-game",
            sessionAlias: "sess-game-1",
            phase: .running,
            waitReason: nil,
            confidence: .reported,
            coverage: "Codex JSONL",
            observedAt: now.addingTimeInterval(-50),
            updatedAt: now.addingTimeInterval(-50),
            lastProgressAt: now.addingTimeInterval(-50),
            actionable: false,
            stale: false,
            resolution: .active,
            authorizationID: validAuth.id,
            authorizationRevision: validAuth.revision,
            turns: [
                AgentMonitorTurn(
                    id: "turn:s1:7",
                    number: 7,
                    phase: .running,
                    waitReason: nil,
                    startedAt: now.addingTimeInterval(-50),
                    endedAt: nil,
                    confidence: .reported
                )
            ],
            timeline: [],
            projectLabel: "game",
            taskLabel: "制作赛博朋克 H5 游戏第一关"
        )
        multiTurnTasks.append(runningLatest)
        var multiTurnSnap = sessionModel.snapshot
        multiTurnSnap.watermark = 2
        multiTurnSnap.tasks = multiTurnTasks
        require(sessionModel.apply(snapshot: multiTurnSnap, now: now))
        sessionModel.openAgent(hostKey: hostKey, source: .codex)

        require(sessionModel.totalSessionCount == 1, "7 turns in 1 session must count as 1 session, got \(sessionModel.totalSessionCount)")
        require(sessionModel.count(for: .all) == 1, "all filter must count 1 session, got \(sessionModel.count(for: .all))")
        require(sessionModel.count(for: .running) == 1, "running filter must count 1 session, got \(sessionModel.count(for: .running))")
        require(sessionModel.count(for: .ended) == 0, "ended filter must count 0 when latest turn is running, got \(sessionModel.count(for: .ended))")
        require(sessionModel.hierarchyTasks(hostKey: hostKey, source: .codex, group: .ended).isEmpty, "running session must not appear in ended filter")
        let sessionHostSummary = sessionModel.controlledHostSummaries.first { $0.hostKey == hostKey }
        let codexSummary = sessionHostSummary?.agents.first { $0.source == .codex }
        let codexCount = codexSummary?.taskCount ?? -1
        require(codexCount == 1, "agent summary taskCount must be 1 session, got \(codexCount)")
        require(codexSummary?.highlights.running == 1 && codexSummary?.highlights.ended == 0, "agent summary highlights must reflect latest session state only")
        require(sessionModel.sessionTurns(for: runningLatest).count == 7, "detail view must still preserve all 7 turns")
    }

    static func main() {
        run("entry preferences", testEntryPreferences)
        run("menu bar routing", testMenuBarRouting)
        run("actionable badge policy", testActionableBadgePolicy)
        run("panel layout math", testPanelLayoutMath)
        run("grouping, search & source coverage", testGroupingSearchAndSourceCoverage)
        run("connection & cost policy", testConnectionAndCostPolicy)
        run("notification revalidation & revocation", testNotificationRevalidationAndRevocation)
        run("delta & staleness guards", testDeltaAndStalenessGuards)
        run("state preservation, overlays & lock", testStatePreservationOverlaysAndLock)
        run("waiting runtime & launch gate", testWaitingForRuntimeAndLaunchGate)
        run("runtime payload mapping & actions", testRuntimePayloadMappingAndActions)
        run("coding mode policy", testCodingModePolicy)
        run("coding mode policy transitions", testCodingModePolicyTransitions)
        run("projection wire decoding & mapping", testProjectionWireDecodingAndMapping)
        run(
            "projection authorization & notifications",
            testProjectionAuthorizationAndNotifications
        )
        run(
            "safe metadata projection & task display",
            testSafeMetadataProjectionAndTaskDisplay
        )
        run(
            "task hierarchy highlights & navigation",
            testTaskHierarchyHighlightsAndNavigation
        )
        run(
            "remote open actions for desktop and running app",
            testRemoteOpenActions
        )
        run("bundle freshness & projection copy", testBundleFreshnessAndProjectionCopy)
        run(
            "r11 13-source wire & CLI active sessions",
            testThirteenSourceWireAndCLIActiveSessions
        )
        run(
            "app icons & macOS native system notifications",
            testAppIconsAndNativeSystemNotifications
        )
        run(
            "multi-turn accumulation, host-synced notepad & agent sorting",
            testMultiTurnAccumulationNotepadAndAgentSorting
        )
        do {
            try testSampleSanitizationAndReadOnlyActions()
            print("  ok  sample sanitization & read-only actions")
        } catch {
            fputs("FAIL: unexpected error \(error)\n", stderr)
            fatalError("unexpected error \(error)")
        }
        print("AgentMonitorEntryTests: all assertions passed!")
    }
}
