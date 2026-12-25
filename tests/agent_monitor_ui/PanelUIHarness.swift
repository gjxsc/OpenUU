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

        let hookRoot = URL(
            fileURLWithPath: "/private/tmp/openuu-agent-monitor-hook-ui-fixture",
            isDirectory: true
        )
        let installedHookSources: Set<AgentMonitorSource> = [.zcode, .kimiCode]
        model.hookConfigStatusProvider = { source in
            AgentMonitorHookInstallStatus(
                isInstalled: installedHookSources.contains(source),
                configURL: hookRoot
                    .appendingPathComponent(source.rawValue, isDirectory: true)
                    .appendingPathComponent("config.json"),
                detail: installedHookSources.contains(source) ? "已安装" : "未安装"
            )
        }
        model.openOverlay(.hookConfig)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        require(model.activeOverlay == .hookConfig, "hook config overlay must be presented")
        require(model.isInteractionBusy, "hook config overlay must guard panel dismissal")
        require(
            model.hookConfigStatuses[.zcode]?.isInstalled == true
                && model.hookConfigStatuses[.cursor]?.isInstalled == false,
            "hook config overlay must show injected fixture statuses"
        )
        requireFixedSize(panel, expected: expectedSize, label: "hook config")
        snapshot(
            contentView,
            to: outputDirectory.appendingPathComponent("harness-hook-config.png"),
            label: "hook config"
        )

        model.requestHookConfigChange(source: .zcode, install: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        require(
            model.pendingConfirmation == .uninstallHook(source: .zcode),
            "hook uninstall must require explicit confirmation"
        )
        requireFixedSize(panel, expected: expectedSize, label: "hook confirmation")
        snapshot(
            contentView,
            to: outputDirectory.appendingPathComponent("harness-hook-confirmation.png"),
            label: "hook confirmation"
        )
        model.cancelPendingAction()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        require(
            model.pendingConfirmation == nil && model.activeOverlay == .hookConfig,
            "cancelling hook confirmation must return to hook config"
        )
        require(model.handleEscape(), "escape must be consumed by hook config overlay")
        require(
            model.activeOverlay == .settings,
            "escape from hook config must return to settings"
        )
        model.closeOverlay()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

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

        let approvalNow = Date()
        let approvalNowMS = UInt64(max(0, approvalNow.timeIntervalSince1970 * 1_000).rounded())
        var approvalSnapshot = model.snapshot
        approvalSnapshot.authorizations.append(
            AgentMonitorAuthorization(
                id: "grant-ui-native-action",
                deviceAlias: "本机观察端",
                hostAlias: "书房 Mac",
                direction: .observerToHost,
                purpose: .nativeAction,
                revision: 1,
                issuedAt: approvalNow,
                expiresAt: approvalNow.addingTimeInterval(240),
                scopes: ["approval.read", "approval.decide"],
                isMuted: false,
                revokedAt: nil,
                revokedReason: nil,
                runtimeRole: .observer,
                hostDeviceID: "host-ui-approval"
            )
        )
        require(
            model.apply(snapshot: approvalSnapshot, now: approvalNow),
            "native-action grant fixture must apply"
        )
        let approvalGrantJSON = """
        {
          "pending": true,
          "subject_device_id": "subject-device-12345678",
          "scopes": ["approval.read", "approval.decide"],
          "expected_revision": 1,
          "expires_at_ms": \(approvalNowMS + 240_000),
          "direction": "observer_to_host",
          "purpose": "native_action",
          "host_generation": 1
        }
        """
        require(
            model.applyHostPendingApprovalGrantJSON(
                approvalGrantJSON,
                now: approvalNow
            ),
            "pending native-action grant must apply to the harness model"
        )
        let approvalRequest = AgentMonitorApprovalRequest(
            approvalID: "apr_ui_harness_001",
            taskID: "task-ui-pending",
            turnID: "turn-ui-pending",
            itemID: "item-ui-approval",
            kind: .command,
            title: "运行命令",
            detail: "swift test --filter AgentMonitorApprovalTests",
            revision: 1,
            createdAtMS: approvalNowMS,
            expiresAtMS: approvalNowMS + 240_000,
            projectLabel: "OpenUU",
            taskLabel: "审批层级面板",
            hostAlias: "书房 Mac"
        )
        require(
            model.upsertApprovalRequest(approvalRequest),
            "approval request must enter the harness model"
        )
        model.selectSection(.authorizations)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        requireFixedSize(panel, expected: expectedSize, label: "approval pending")
        snapshot(
            contentView,
            to: outputDirectory.appendingPathComponent("harness-approval-pending.png"),
            label: "approval pending"
        )
        require(
            model.beginApprovalDecision(approvalRequest.approvalID, choice: .approve),
            "approval request must enter single-action confirmation"
        )
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        requireFixedSize(panel, expected: expectedSize, label: "approval confirming")
        snapshot(
            contentView,
            to: outputDirectory.appendingPathComponent("harness-approval-confirming.png"),
            label: "approval confirming"
        )
        model.selectSection(.tasks)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        // MARK: - Synthetic hierarchy fixture (test-only, never product sample data)

        let fixtureNow = Date()
        func fixtureTask(
            id: String,
            source: AgentMonitorSource,
            host: String,
            phase: AgentMonitorPhase,
            project: String,
            task: String,
            sessionAlias: String,
            secondsAgo: TimeInterval
        ) -> AgentMonitorTask {
            let updated = fixtureNow.addingTimeInterval(-secondsAgo)
            return AgentMonitorTask(
                id: id,
                source: source,
                hostAlias: host,
                projectAlias: "项目别名",
                sessionAlias: sessionAlias,
                phase: phase,
                waitReason: phase == .waitingApproval ? .approval : nil,
                confidence: .reported,
                coverage: "测试夹具",
                observedAt: updated,
                updatedAt: updated,
                lastProgressAt: updated,
                actionable: phase.isWaitingForAction,
                stale: false,
                resolution: .active,
                authorizationID: "grant-ui-study",
                authorizationRevision: 2,
                turns: [],
                timeline: [],
                projectLabel: project,
                taskLabel: task
            )
        }

        var fixture = AgentMonitorSnapshot.waitingForRuntime(now: fixtureNow)
        fixture.streamID = "ui-hierarchy-fixture"
        fixture.watermark = 10
        fixture.generatedAt = fixtureNow
        fixture.sources = AgentMonitorSourceCoverage.normalized(
            [
                AgentMonitorSourceHealth(
                    source: .codex,
                    status: .ok,
                    hostVersion: "fixture",
                    coverage: "测试夹具",
                    confidence: .reported,
                    observedAt: fixtureNow,
                    detail: "测试夹具"
                ),
            ],
            generatedAt: fixtureNow
        )
        fixture.authorizations = [
            AgentMonitorAuthorization(
                id: "grant-ui-study",
                deviceAlias: "本机观察端",
                hostAlias: "书房 Mac",
                direction: .hostToObserver,
                purpose: .statusProjection,
                revision: 2,
                issuedAt: fixtureNow.addingTimeInterval(-600),
                expiresAt: fixtureNow.addingTimeInterval(3_600),
                scopes: ["status.read", "codex", "claude", "metadata.read"],
                isMuted: false,
                revokedAt: nil,
                revokedReason: nil,
                runtimeRole: .observer,
                hostDeviceID: "device-study-12345678"
            ),
            AgentMonitorAuthorization(
                id: "grant-ui-living",
                deviceAlias: "本机观察端",
                hostAlias: "客厅 Mac",
                direction: .hostToObserver,
                purpose: .statusProjection,
                revision: 1,
                issuedAt: fixtureNow.addingTimeInterval(-600),
                expiresAt: fixtureNow.addingTimeInterval(3_600),
                scopes: ["status.read", "orca"],
                isMuted: false,
                revokedAt: nil,
                revokedReason: nil,
                runtimeRole: .observer,
                hostDeviceID: "device-living-87654321"
            ),
        ]
        fixture.tasks = [
            fixtureTask(
                id: "task-ui-pending",
                source: .codex,
                host: "书房 Mac",
                phase: .waitingApproval,
                project: "OpenUU",
                task: "审批层级面板",
                sessionAlias: "会话-审批",
                secondsAgo: 12
            ),
            fixtureTask(
                id: "task-ui-pending-secondary",
                source: .codex,
                host: "书房 Mac",
                phase: .waitingApproval,
                project: "OpenUU",
                task: "审批结果回传",
                sessionAlias: "会话-回传",
                secondsAgo: 20
            ),
            fixtureTask(
                id: "task-ui-running",
                source: .codex,
                host: "书房 Mac",
                phase: .running,
                project: "OpenUU",
                task: "层级导航实现",
                sessionAlias: "会话-导航",
                secondsAgo: 30
            ),
            fixtureTask(
                id: "task-ui-running-secondary",
                source: .codex,
                host: "书房 Mac",
                phase: .running,
                project: "OpenUU",
                task: "层级导航实现",
                sessionAlias: "会话-导航",
                secondsAgo: 36
            ),
            fixtureTask(
                id: "task-ui-ended",
                source: .codex,
                host: "书房 Mac",
                phase: .completed,
                project: "OpenUU",
                task: "状态亮点验收",
                sessionAlias: "会话-验收",
                secondsAgo: 50
            ),
            fixtureTask(
                id: "task-ui-claude",
                source: .claudeCode,
                host: "书房 Mac",
                phase: .running,
                project: "OpenUU",
                task: "文档整理",
                sessionAlias: "会话-文档",
                secondsAgo: 80
            ),
            fixtureTask(
                id: "task-ui-orca-ended",
                source: .orca,
                host: "客厅 Mac",
                phase: .completed,
                project: "客厅项目",
                task: "周末脚本",
                sessionAlias: "会话-脚本",
                secondsAgo: 120
            ),
        ]

        require(
            model.apply(snapshot: fixture, now: fixtureNow),
            "hierarchy fixture snapshot must apply"
        )
        model.updateRunningApps(
            hostKey: "书房 Mac",
            apps: [
                AgentMonitorRunningApp(bundleID: "com.openai.codex", name: "Codex"),
                AgentMonitorRunningApp(bundleID: "com.anthropic.claudefordesktop", name: "Claude"),
            ]
        )
        model.updateRunningApps(
            hostKey: "客厅 Mac",
            apps: [
                AgentMonitorRunningApp(bundleID: "com.stablyai.orca", name: "Orca"),
            ]
        )
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        require(model.selectedHostKey == nil, "tasks tab defaults to the controlled-host list")
        let fixtureHosts = model.filteredHostSummaries
        require(
            Set(fixtureHosts.map(\.hostKey)) == ["书房 Mac", "客厅 Mac"],
            "controlled host list must include both authorized hosts"
        )
        let studyHost = fixtureHosts.first(where: { $0.hostKey == "书房 Mac" })
        require(
            studyHost?.agents.map(\.source).sorted(by: { $0.rawValue < $1.rawValue })
                == [.claudeCode, .codex].sorted(by: { $0.rawValue < $1.rawValue }),
            "only started coding agents may appear under a host"
        )
        require(studyHost?.highlights.pending == 2, "pending highlight must bubble to host row")
        require(studyHost?.highlights.running == 3, "running highlights must bubble to host row")
        require(studyHost?.highlights.ended == 1, "unseen ended highlight must bubble to host row")

        let codexTree = AgentMonitorTaskTreeBuilder.build(
            tasks: fixture.tasks.filter {
                $0.source == .codex && $0.hostAlias == "书房 Mac"
            },
            hostKey: "书房 Mac",
            source: .codex
        )
        require(codexTree.count == 1, "same project label must group into one project")
        require(codexTree.first?.title == "OpenUU", "project group title must use the safe project label")
        require(codexTree.first?.sessions.count == 4, "project must group sessions by session alias")
        let navSession = codexTree.first?.sessions.first(where: { $0.sessionAlias == "会话-导航" })
        require(navSession?.tasks.count == 2, "multiple tasks in one session must stay nested under that session")
        require(navSession?.title == "层级导航实现", "session title must use the safe task/session label")
        requireFixedSize(panel, expected: expectedSize, label: "hierarchy hosts")
        snapshot(
            contentView,
            to: outputDirectory.appendingPathComponent("harness-hierarchy-hosts.png"),
            label: "hierarchy hosts"
        )

        model.openHost("书房 Mac")
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        require(
            model.selectedHostKey == "书房 Mac" && model.selectedAgentSource == nil,
            "host drill-down must clear agent selection"
        )
        requireFixedSize(panel, expected: expectedSize, label: "hierarchy agents")
        snapshot(
            contentView,
            to: outputDirectory.appendingPathComponent("harness-hierarchy-agents.png"),
            label: "hierarchy agents"
        )

        model.openAgent(hostKey: "书房 Mac", source: .codex)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        require(model.selectedAgentSource == .codex, "agent drill-down must select the source")
        require(model.selectedGroup == .pending, "agent list opens on a non-empty group")
        require(model.count(for: .all) == 5, "all tab must count every task for the selected agent")
        require(
            model.hierarchyTasks(
                hostKey: "书房 Mac",
                source: .codex,
                group: .all
            ).count == 5,
            "codex all tab must include all five tasks for that agent"
        )
        requireFixedSize(panel, expected: expectedSize, label: "hierarchy tasks")
        snapshot(
            contentView,
            to: outputDirectory.appendingPathComponent("harness-hierarchy-tasks.png"),
            label: "hierarchy tasks"
        )

        model.selectGroup(.running)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        requireFixedSize(panel, expected: expectedSize, label: "hierarchy tasks running")
        snapshot(
            contentView,
            to: outputDirectory.appendingPathComponent("harness-hierarchy-tasks-running.png"),
            label: "hierarchy tasks running"
        )

        model.selectGroup(.all)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        require(model.selectedGroup == .all, "all tab must be selectable")
        require(
            model.selectedTaskID == nil,
            "selecting the all tab must wait for an explicit task click"
        )
        require(
            model.visibleTasks(for: .all).count == fixture.tasks.count,
            "all tab must expose the complete task list"
        )
        requireFixedSize(panel, expected: expectedSize, label: "hierarchy tasks all")
        snapshot(
            contentView,
            to: outputDirectory.appendingPathComponent("harness-hierarchy-tasks-all.png"),
            label: "hierarchy tasks all"
        )

        model.selectGroup(.ended)
        require(
            model.selectedTaskID == nil,
            "hierarchy group changes must wait for an explicit task click"
        )
        let endedTask = model.snapshot.tasks.first(where: { $0.id == "task-ui-ended" })
        require(
            endedTask.map(model.hasUnseenEndedHighlight) == true,
            "opening the ended list must not clear the red dot"
        )
        model.selectTask("task-ui-ended")
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        require(!model.hasUnseenEndedHighlight(model.selectedTask!), "viewing ended task must clear its red dot")
        require(
            model.agentSummary(hostKey: "书房 Mac", source: .codex)?.highlights.ended == 0,
            "agent ended highlight must clear after viewing"
        )
        require(
            model.controlledHostSummaries.first(where: { $0.hostKey == "书房 Mac" })?.highlights.ended == 0,
            "host ended highlight must clear after viewing its task"
        )
        requireFixedSize(panel, expected: expectedSize, label: "hierarchy ended viewed")
        snapshot(
            contentView,
            to: outputDirectory.appendingPathComponent("harness-hierarchy-ended-viewed.png"),
            label: "hierarchy ended viewed"
        )

        model.selectGroup(.pending)
        model.selectTask("task-ui-pending")
        require(model.hasPendingHighlight(model.selectedTask!), "viewing pending task must not clear yellow dot")
        model.markPendingTaskHandled("task-ui-pending")
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        require(!model.hasPendingHighlight(model.selectedTask!), "handling pending task must clear yellow dot")
        require(
            model.agentSummary(hostKey: "书房 Mac", source: .codex)?.highlights.pending == 1,
            "handling one pending task must clear its yellow dot without hiding other pending tasks"
        )

        model.selectSection(.sources)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let livingHost = model.controlledHostSummaries.first(where: { $0.hostKey == "客厅 Mac" })
        require(livingHost?.agents.map(\.source) == [.orca], "not-started agents must stay hidden")
        requireFixedSize(panel, expected: expectedSize, label: "controlled hosts sources")
        snapshot(
            contentView,
            to: outputDirectory.appendingPathComponent("harness-controlled-hosts.png"),
            label: "controlled hosts sources"
        )
        controller.stopMonitoring()

        // MARK: - Remote open actions (fixture handlers; real OpenUU windows are E2E-only)

        var desktopCalls: [(String, String?)] = []
        model.openRemoteDesktopHandler = { hostKey, hostDeviceID in
            desktopCalls.append((hostKey, hostDeviceID))
            return .success("已打开整台桌面")
        }
        let actionHost = model.controlledHostSummaries.first(where: { $0.hostKey == "书房 Mac" })
        require(actionHost != nil, "fixture host must exist for remote-open checks")
        let desktopResult = model.openRemoteDesktop(for: actionHost!)
        require(desktopResult.succeeded, "desktop handler success must propagate")
        require(
            desktopCalls.count == 1
                && desktopCalls[0].0 == "书房 Mac"
                && desktopCalls[0].1 == "device-study-12345678",
            "desktop action must forward host key and stable host device id"
        )

        var appCalls: [(String, String?, AgentMonitorSource, String, String)] = []
        model.openRemoteAppHandler = { hostKey, hostDeviceID, source, bundleID, appName in
            appCalls.append((hostKey, hostDeviceID, source, bundleID, appName))
            return .success("已打开应用")
        }
        let codexAgent = actionHost!.agents.first(where: { $0.source == .codex })
        require(codexAgent != nil, "running Codex agent must exist")
        let appResult = model.openRemoteApp(for: codexAgent!, host: actionHost!)
        require(appResult.succeeded, "app handler success must propagate")
        require(
            appCalls.count == 1
                && appCalls[0].0 == "书房 Mac"
                && appCalls[0].1 == "device-study-12345678"
                && appCalls[0].2 == .codex
                && appCalls[0].3 == "com.openai.codex"
                && appCalls[0].4 == "Codex",
            "app action must forward exact running bundle id and app name from list_apps_resp"
        )

        print("AgentMonitorPanelUIHarness: all assertions passed")
    }
}
