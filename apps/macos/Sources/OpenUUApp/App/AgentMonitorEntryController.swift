import AppKit
import Combine
import Foundation

/// Runtime orchestration for the ENTRY + MACUI slice.
///
/// This incremental build enables monitoring by default so a fresh install
/// opens the Agent panel from the status item on the first click. If the user
/// explicitly disables monitoring, no panel controller, timer, or notification
/// observers are created and the upstream status item/menu stays untouched.
/// Enabling installs the left-click route and actionable badge on the same
/// unique NSStatusItem, and lazily creates the anchored glass panel.
@MainActor
final class AgentMonitorEntryController: NSObject, ObservableObject {
    static let shared = AgentMonitorEntryController()

    private let defaults: UserDefaults
    private(set) var preferences: AgentMonitorEntryPreferences
    @Published private(set) var isMonitoringEnabled: Bool
    @Published private(set) var leftClickOpensMenu: Bool
    @Published private(set) var actionableCount: Int
    @Published private(set) var codingModeDeviceID: String?
    @Published private(set) var codingModePhase: AgentMonitorCodingModePhase = .idle

    private var panelModelStorage: AgentMonitorPanelModel?
    private var hostBridge: OpenUUBridge?
    private var runtimeCoordinator: AgentMonitorRuntimeCoordinator?
    private var remoteDeviceIDBySessionID: [String: String] = [:]
    private var runningAppsByRemoteDeviceID: [String: [AgentMonitorRunningApp]] = [:]

    /// Lazily created so the default-disabled launch path does not construct a
    /// panel model, sample projection, timers, panels, or Combine observers.
    var panelModel: AgentMonitorPanelModel {
        if let panelModelStorage {
            return panelModelStorage
        }
        let model = makePanelModel()
        panelModelStorage = model
        return model
    }

    var isPanelVisible: Bool {
        panelController?.isVisible == true
    }

    private var panelController: AgentMonitorPanelController?
    private var cancellables: Set<AnyCancellable> = []
    private var onOpenMainWindow: (@MainActor () -> Void)?
    private var openRemoteDesktopAction: (@MainActor (String, String?) -> AgentMonitorRuntimeActionResult)?
    private var openRemoteAppAction: (@MainActor (String, String?, AgentMonitorSource, String, String) -> AgentMonitorRuntimeActionResult)?
    private var syncAgentNoteAction: (@MainActor (String, String, String, String?) -> Bool)?
    private var didInstallCoordinatorHooks = false

    private override init() {
        let defaults = UserDefaults.standard
        let loaded = AgentMonitorEntryPreferences.load(from: defaults)
        self.defaults = defaults
        self.preferences = loaded
        self.isMonitoringEnabled = loaded.monitoringEnabled
        self.leftClickOpensMenu = loaded.leftClickOpensMenu
        self.actionableCount = 0
        super.init()
    }

    private func makePanelModel() -> AgentMonitorPanelModel {
        let now = Date()
        let model = AgentMonitorPanelModel(
            snapshot: AgentMonitorSnapshot.waitingForRuntime(now: now),
            now: now
        )
        for (deviceID, apps) in runningAppsByRemoteDeviceID {
            model.updateRunningApps(deviceID: deviceID, apps: apps)
        }
        model.setConnectedRemoteDeviceIDs(Set(remoteDeviceIDBySessionID.values))
        model.setRemoteApprovalAuthorizedDeviceIDs(
            preferences.remoteApprovalAuthorizedDeviceIDs
        )
        model.onRemoteApprovalAuthorizedDeviceIDsChanged = { [weak self] deviceIDs in
            self?.setRemoteApprovalAuthorizedDeviceIDs(deviceIDs)
        }
        model.leftClickOpensMenuPreference = leftClickOpensMenu
        model.onLeftClickPreferenceChanged = { [weak self] value in
            self?.setLeftClickOpensMenu(value)
        }
        model.allowToolDisplayTitlesPreference = preferences.allowToolDisplayTitles
        model.hideSessionTitlesPreference = preferences.hideSessionTitles
        model.onTitlePreferencesChanged = { [weak self] allowToolTitles, hideTitles in
            self?.setTitlePreferences(
                allowToolDisplayTitles: allowToolTitles,
                hideSessionTitles: hideTitles
            )
            self?.runtimeCoordinator?.requestHostProjectionRefresh()
        }
        model.onDisableMonitoringRequested = { [weak self] in
            self?.setMonitoringEnabled(false)
        }
        model.hookConfigStatusProvider = { source in
            AgentMonitorHookConfigInstaller.status(for: source)
        }
        model.installHookHandler = { [weak self] source in
            self?.installReadOnlyHook(for: source)
                ?? .failure("Agent 监控入口尚未就绪，未写入 Hook 配置。")
        }
        model.uninstallHookHandler = { [weak self] source in
            self?.uninstallReadOnlyHook(for: source)
                ?? .failure("Agent 监控入口尚未就绪，未移除 Hook 配置。")
        }
        model.revokeAuthorizationHandler = { [weak self] authorization in
            guard let self, let runtimeCoordinator = self.runtimeCoordinator else {
                return .failure("Agent 运行时尚未启动，未执行撤销。")
            }
            return runtimeCoordinator.revokeAuthorization(authorization)
        }
        model.approvePendingSubscriptionHandler = { [weak self] pending in
            guard let self, let runtimeCoordinator = self.runtimeCoordinator else {
                return .failure("Agent 运行时尚未启动，无法批准订阅。")
            }
            return runtimeCoordinator.approvePendingSubscription(pending)
        }
        model.rejectPendingSubscriptionHandler = { [weak self] pending in
            guard let self, let runtimeCoordinator = self.runtimeCoordinator else {
                return .failure("Agent 运行时尚未启动，无法拒绝订阅。")
            }
            return runtimeCoordinator.rejectPendingSubscription(pending)
        }
        model.approveApprovalGrantHandler = { [weak self] in
            guard let self, let runtimeCoordinator = self.runtimeCoordinator else {
                return .failure("Agent 运行时尚未启动，无法批准审批授权。")
            }
            return runtimeCoordinator.approvePendingApprovalGrant()
        }
        model.rejectApprovalGrantHandler = { [weak self] in
            guard let self, let runtimeCoordinator = self.runtimeCoordinator else {
                return .failure("Agent 运行时尚未启动，无法拒绝审批授权。")
            }
            return runtimeCoordinator.rejectPendingApprovalGrant()
        }
        model.requestObserverApprovalGrantHandler = { [weak self] ttlMS in
            guard let self, let runtimeCoordinator = self.runtimeCoordinator else {
                return .failure("Agent 运行时尚未启动，无法申请审批授权。")
            }
            return runtimeCoordinator.requestObserverApprovalGrant(ttlMS: ttlMS)
        }
        model.sendApprovalDecisionHandler = { [weak self] payload in
            guard let self, let runtimeCoordinator = self.runtimeCoordinator else {
                return .failure("Agent 运行时尚未启动，无法发送审批决定。")
            }
            return runtimeCoordinator.sendApprovalDecision(payload)
        }
        model.connectObserverHandler = { [weak self] request in
            guard let self, let runtimeCoordinator = self.runtimeCoordinator else {
                return .failure("Agent 运行时尚未启动，无法发起观察端连接。")
            }
            return runtimeCoordinator.connectObserver(request)
        }
        model.disconnectObserverHandler = { [weak self] in
            guard let self, let runtimeCoordinator = self.runtimeCoordinator else {
                return .failure("Agent 运行时尚未启动，无法断开观察端。")
            }
            return runtimeCoordinator.disconnectObserver()
        }
        model.refreshRuntimeHandler = { [weak self] in
            guard let self, let runtimeCoordinator = self.runtimeCoordinator else {
                return .failure("Agent 运行时尚未启动，无法刷新状态。")
            }
            return runtimeCoordinator.refreshRuntimeState(updateBannerOnFailure: true)
        }
        model.openRemoteDesktopHandler = { [weak self] hostKey, hostDeviceID in
            guard let self else {
                return .failure("Agent 监控入口尚未就绪，无法连接整台桌面。")
            }
            return self.performOpenRemoteDesktop(
                hostKey: hostKey,
                hostDeviceID: hostDeviceID
            )
        }
        model.openRemoteAppHandler = { [weak self] hostKey, hostDeviceID, source, bundleID, appName in
            guard let self else {
                return .failure("Agent 监控入口尚未就绪，无法打开远端应用。")
            }
            return self.performOpenRemoteApp(
                hostKey: hostKey,
                hostDeviceID: hostDeviceID,
                source: source,
                bundleID: bundleID,
                appName: appName
            )
        }
        model.onSystemNotificationEvents = { [weak self] events in
            self?.deliverSystemNotifications(events)
        }
        model.enableNotePersistence(at: AgentMonitorNoteStore.defaultFileURL)
        model.onNoteSyncRequested = { [weak self] envelope, hostKey, hostDeviceID in
            self?.performSyncAgentNote(
                envelope: envelope,
                hostKey: hostKey,
                hostDeviceID: hostDeviceID
            ) ?? false
        }
        return model
    }

    private func performSyncAgentNote(
        envelope: AgentMonitorNoteSyncEnvelope,
        hostKey: String,
        hostDeviceID: String?
    ) -> Bool {
        let hasTarget = !hostKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !(hostDeviceID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        guard hasTarget, let payloadJSON = envelope.encodedJSON else {
            return false
        }
        let hash = "\(AgentMonitorNoteSyncEnvelope.hashPrefix)\(envelope.noteID):\(envelope.sentAtMS)"
        let resolvedDeviceID = resolveRemoteDeviceID(hostKey: hostKey, hostDeviceID: hostDeviceID)
        if let action = syncAgentNoteAction,
           action(hash, payloadJSON, hostKey, resolvedDeviceID) {
            return true
        }
        // If running on Host with connected clients, push update back to clients as well.
        if let hostBridge {
            hostBridge.sendClipboardText(hash: hash, text: payloadJSON)
            return true
        }
        return false
    }

    func handleIncomingSyncedNote(
        hash: String,
        text: String?,
        fromHost: Bool
    ) {
        if hash.hasPrefix(AgentMonitorNoteSyncEnvelope.ackHashPrefix) {
            if let text, let ack = AgentMonitorNoteSyncAck.decode(from: text) {
                panelModel.markNoteSyncedToHost(
                    noteID: ack.noteID,
                    at: Date(timeIntervalSince1970: Double(ack.receivedAtMS) / 1_000)
                )
            } else {
                let noteID = String(hash.dropFirst(AgentMonitorNoteSyncEnvelope.ackHashPrefix.count))
                if !noteID.isEmpty {
                    panelModel.markNoteSyncedToHost(noteID: noteID)
                }
            }
            return
        }
        guard hash.hasPrefix(AgentMonitorNoteSyncEnvelope.hashPrefix),
              let text,
              let envelope = AgentMonitorNoteSyncEnvelope.decode(from: text) else {
            return
        }
        let applied = panelModel.applyIncomingSyncedNote(
            envelope,
            writeHostMirror: !fromHost
        )
        if applied && !fromHost, let hostBridge {
            let ack = AgentMonitorNoteSyncAck(
                noteID: envelope.noteID,
                receivedAtMS: UInt64(max(1, Date().timeIntervalSince1970 * 1_000))
            )
            if let ackJSON = ack.encodedJSON {
                hostBridge.sendClipboardText(
                    hash: "\(AgentMonitorNoteSyncEnvelope.ackHashPrefix)\(envelope.noteID)",
                    text: ackJSON
                )
            }
        }
    }

    private func deliverSystemNotifications(
        _ events: [AgentMonitorSystemNotificationEvent]
    ) {
        guard isMonitoringEnabled else {
            return
        }
        for event in events {
            let runningApp = panelModelStorage?.runningApp(
                for: event.source,
                preferredHostKey: event.hostKey
            )
            let icon = AgentMonitorAppIconResolver.resolveIcon(
                for: event.source,
                remoteIconBase64: runningApp?.iconPNGBase64,
                bundleID: runningApp?.bundleID
            )
            ClientNotificationManager.shared.presentAgentMonitorNotification(
                identifier: "openuu-agent-\(event.dedupeKey)",
                taskID: event.taskID,
                title: event.notificationTitle,
                subtitle: event.notificationSubtitle,
                body: event.notificationBody,
                icon: icon
            )
        }
    }

    private func handleClickedAgentMonitorNotification(taskID: String) {
        guard isMonitoringEnabled else {
            return
        }
        presentMonitoringPanel()
        _ = panelModel.focusTaskByID(taskID)
    }

    private func installReadOnlyHook(
        for source: AgentMonitorSource
    ) -> AgentMonitorRuntimeActionResult {
        do {
            let preview = try AgentMonitorHookConfigInstaller.previewInstall(
                for: source
            )
            try AgentMonitorHookConfigInstaller.apply(preview)
            runtimeCoordinator?.requestHostProjectionRefresh()
            return .success(
                preview.changed
                    ? "已备份并写入 \(source.displayName) 只读 Hook 配置；可在同一页面卸载还原。"
                    : "\(source.displayName) 只读 Hook 已经是当前配置。"
            )
        } catch {
            return .failure(
                "写入 \(source.displayName) 只读 Hook 失败：\(Self.describeHookConfigError(error))。未覆盖现有配置。"
            )
        }
    }

    private func uninstallReadOnlyHook(
        for source: AgentMonitorSource
    ) -> AgentMonitorRuntimeActionResult {
        do {
            let preview = try AgentMonitorHookConfigInstaller.previewUninstall(
                for: source
            )
            try AgentMonitorHookConfigInstaller.apply(preview)
            runtimeCoordinator?.requestHostProjectionRefresh()
            return .success(
                preview.changed
                    ? "已移除 \(source.displayName) 的 OpenUU 只读 Hook，并保留原有配置。"
                    : "\(source.displayName) 没有需要移除的 OpenUU 只读 Hook。"
            )
        } catch {
            return .failure(
                "移除 \(source.displayName) 只读 Hook 失败：\(Self.describeHookConfigError(error))。"
            )
        }
    }

    private static func describeHookConfigError(_ error: Error) -> String {
        switch error as? AgentMonitorHookConfigError {
        case .unsupportedConfigShape:
            return "当前配置结构不受支持"
        case .invalidJSON:
            return "现有 JSON 配置无法解析"
        case .stalePreview:
            return "配置在确认前已发生变化"
        case .backupFailed:
            return "无法创建配置备份"
        case .writeFailed:
            return "无法写入配置"
        case nil:
            return "发生未知错误"
        }
    }

    // MARK: - Wiring

    /// Called once by `OpenUUAppDelegate` after the upstream menu coordinator
    /// is configured. `onOpenMainWindow` must call the original
    /// `MainPanelCoordinator.shared.showMainPanel(isAutoTriggered: false)`.
    func configure(
        hostBridge: OpenUUBridge,
        onOpenMainWindow: @escaping @MainActor () -> Void,
        openRemoteDesktop: (@MainActor (String, String?) -> AgentMonitorRuntimeActionResult)? = nil,
        openRemoteApp: (@MainActor (String, String?, AgentMonitorSource, String, String) -> AgentMonitorRuntimeActionResult)? = nil,
        syncAgentNote: (@MainActor (String, String, String, String?) -> Bool)? = nil
    ) {
        self.hostBridge = hostBridge
        self.onOpenMainWindow = onOpenMainWindow
        self.openRemoteDesktopAction = openRemoteDesktop
        self.openRemoteAppAction = openRemoteApp
        self.syncAgentNoteAction = syncAgentNote
        installCoordinatorHooksIfNeeded()
        if AgentMonitorEntryPreferences.launchRequestsEnable(),
           !isMonitoringEnabled {
            isMonitoringEnabled = true
            preferences.monitoringEnabled = true
            preferences.save(to: defaults)
        }
        if isMonitoringEnabled {
            activateMonitoringIfNeeded()
        } else {
            applyToCoordinator()
        }
    }

    private func installCoordinatorHooksIfNeeded() {
        guard !didInstallCoordinatorHooks else { return }
        didInstallCoordinatorHooks = true
        let coordinator = MenuBarAndDockCoordinator.shared

        coordinator.onToggleAgentPanel = { [weak self] button in
            MainActor.assumeIsolated {
                self?.handleStatusItemToggle(button)
            }
        }
        coordinator.onBeforeStatusMenuPresentation = { [weak self] in
            MainActor.assumeIsolated {
                self?.panelController?.requestDismiss(reason: .statusMenu)
            }
        }
        coordinator.onShowAgentPanelFromMenu = { [weak self] button in
            MainActor.assumeIsolated {
                self?.showPanelFromMenu(button)
            }
        }
        coordinator.onSetAgentLeftClickOpensMenu = { [weak self] value in
            MainActor.assumeIsolated {
                self?.setLeftClickOpensMenu(value)
            }
        }
        coordinator.onStatusItemRemoved = { [weak self] in
            MainActor.assumeIsolated {
                self?.panelController?.requestDismiss(reason: .statusItemRemoved, allowBusy: true)
            }
        }
    }

    private func ensurePanelController() -> AgentMonitorPanelController {
        if let panelController {
            return panelController
        }
        let controller = AgentMonitorPanelController(model: panelModel)
        controller.anchorRectProvider = {
            MainActor.assumeIsolated {
                MenuBarAndDockCoordinator.shared.currentStatusButtonRectOnScreen()
            }
        }
        controller.onOpenOriginalWorkspace = { [weak self] in
            MainActor.assumeIsolated {
                self?.onOpenMainWindow?()
            }
        }
        controller.onVisibilityChanged = { visible in
            if visible {
                MainPanelCoordinator.shared.noteAgentMonitorPanelPresented()
            }
        }
        panelController = controller
        return controller
    }

    // MARK: - Enable / Disable

    func setMonitoringEnabled(_ enabled: Bool) {
        guard isMonitoringEnabled != enabled else {
            return
        }
        isMonitoringEnabled = enabled
        preferences.monitoringEnabled = enabled
        preferences.save(to: defaults)

        if enabled {
            activateMonitoringIfNeeded()
        } else {
            panelController?.stopMonitoring()
            cancellables.removeAll()
            runtimeCoordinator?.stop()
            runtimeCoordinator = nil
            codingModeDeviceID = nil
            codingModePhase = .idle
            panelModelStorage?.prepareForDisable()
            actionableCount = 0
            applyToCoordinator()
        }
    }

    private func activateMonitoringIfNeeded() {
        let model = panelModel
        ClientNotificationManager.shared.requestPermissionIfNeeded()
        ClientNotificationManager.shared.onAgentMonitorNotificationClicked = { [weak self] taskID in
            self?.handleClickedAgentMonitorNotification(taskID: taskID)
        }
        startProjectionObservationIfNeeded()
        if runtimeCoordinator == nil {
            guard let hostBridge else {
                model.reportRuntimeIssue("无法启动 Agent 运行时：Host bridge 尚未配置。")
                applyToCoordinator()
                return
            }
            model.resetRuntimeState(now: Date())
            let coordinator = AgentMonitorRuntimeCoordinator(
                hostBridge: hostBridge,
                model: model
            )
            coordinator.onCodingModePhaseChanged = { [weak self] deviceID, phase in
                self?.applyCodingModeState(deviceID: deviceID, phase: phase)
            }
            runtimeCoordinator = coordinator
            coordinator.start()
        } else {
            runtimeCoordinator?.refreshRuntimeState()
        }
        model.tick(now: Date())
        let controller = ensurePanelController()
        controller.startMonitoring()
        actionableCount = AgentMonitorActionableBadge.count(
            tasks: model.snapshot.tasks,
            authorizations: model.snapshot.authorizations,
            at: model.referenceTime
        )
        applyToCoordinator()
    }

    func setLeftClickOpensMenu(_ opensMenu: Bool) {
        guard leftClickOpensMenu != opensMenu else {
            return
        }
        leftClickOpensMenu = opensMenu
        preferences.leftClickOpensMenu = opensMenu
        preferences.save(to: defaults)
        if let panelModelStorage,
           panelModelStorage.leftClickOpensMenuPreference != opensMenu {
            panelModelStorage.leftClickOpensMenuPreference = opensMenu
        }
        applyToCoordinator()
    }

    func setTitlePreferences(
        allowToolDisplayTitles: Bool,
        hideSessionTitles: Bool
    ) {
        guard preferences.allowToolDisplayTitles != allowToolDisplayTitles
            || preferences.hideSessionTitles != hideSessionTitles else {
            return
        }
        preferences.allowToolDisplayTitles = allowToolDisplayTitles
        preferences.hideSessionTitles = hideSessionTitles
        preferences.save(to: defaults)
        if let panelModelStorage {
            if panelModelStorage.allowToolDisplayTitlesPreference != allowToolDisplayTitles {
                panelModelStorage.allowToolDisplayTitlesPreference = allowToolDisplayTitles
            }
            if panelModelStorage.hideSessionTitlesPreference != hideSessionTitles {
                panelModelStorage.hideSessionTitlesPreference = hideSessionTitles
            }
        }
    }

    func setRemoteApprovalAuthorizedDeviceIDs(_ deviceIDs: Set<String>) {
        let normalized = Set(
            deviceIDs
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        guard preferences.remoteApprovalAuthorizedDeviceIDs != normalized else {
            return
        }
        preferences.remoteApprovalAuthorizedDeviceIDs = normalized
        preferences.save(to: defaults)
        if let panelModelStorage,
           panelModelStorage.remoteApprovalAuthorizedDeviceIDs != normalized {
            panelModelStorage.setRemoteApprovalAuthorizedDeviceIDs(normalized)
        }
    }

    private func applyToCoordinator() {
        MenuBarAndDockCoordinator.shared.updateAgentMonitorEntry(
            enabled: isMonitoringEnabled,
            leftClickOpensMenu: leftClickOpensMenu,
            actionableCount: isMonitoringEnabled ? actionableCount : 0
        )
    }

    // MARK: - Projection Updates

    private func startProjectionObservationIfNeeded() {
        guard cancellables.isEmpty else { return }
        let model = panelModel
        model.$snapshot
            .combineLatest(model.$referenceTime)
            .sink { [weak self] snapshot, referenceTime in
                MainActor.assumeIsolated {
                    self?.updateActionableCount(
                        tasks: snapshot.tasks,
                        authorizations: snapshot.authorizations,
                        now: referenceTime
                    )
                }
            }
            .store(in: &cancellables)
    }

    private func updateActionableCount(
        tasks: [AgentMonitorTask],
        authorizations: [AgentMonitorAuthorization],
        now: Date
    ) {
        let count = AgentMonitorActionableBadge.count(
            tasks: tasks,
            authorizations: authorizations,
            at: now
        )
        if actionableCount != count {
            actionableCount = count
        }
        applyToCoordinator()
    }

    /// Replay/backend ingestion entry points. They update the same sanitized
    /// projection model used by the native panel and badge.
    func apply(snapshot: AgentMonitorSnapshot, now: Date = Date()) {
        _ = panelModel.apply(snapshot: snapshot, now: now)
    }

    func apply(delta: AgentMonitorDelta, now: Date = Date()) {
        _ = panelModel.apply(delta: delta, now: now)
    }

    /// Launch-only QA entry point (`--open-agent-monitor-panel` or
    /// `OPENUU_AGENT_MONITOR_OPEN_PANEL=1`). Presents the exact same anchored
    /// panel as the status item click and is a no-op unless monitoring is
    /// already enabled.
    func presentPanelForLaunchVerification() {
        guard isMonitoringEnabled else {
            return
        }
        presentMonitoringPanel()
    }

    /// Presents the same anchored glass panel as the status item click.
    func presentMonitoringPanel() {
        guard isMonitoringEnabled else {
            return
        }
        let controller = ensurePanelController()
        controller.present(
            anchorRectOnScreen: MenuBarAndDockCoordinator.shared.currentStatusButtonRectOnScreen(),
            statusButtonWindow: nil
        )
    }

    // MARK: - Coding Mode (Device List one-click monitor authorization)

    private func resolveRemoteDeviceID(
        hostKey: String,
        hostDeviceID: String?
    ) -> String? {
        if let direct = hostDeviceID?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !direct.isEmpty {
            return direct
        }
        if let matched = remoteDeviceIDBySessionID.values.first(where: {
            AgentMonitorRuntimeAlias.host($0) == hostKey
        }) {
            return matched
        }
        return runningAppsByRemoteDeviceID.keys.first(where: {
            AgentMonitorRuntimeAlias.host($0) == hostKey
        })
    }

    private func dismissPanelAfterOpeningRemoteWindow() {
        panelController?.requestDismiss(
            reason: .remoteWindowOpened,
            allowBusy: true
        )
    }

    private func performOpenRemoteDesktop(
        hostKey: String,
        hostDeviceID: String?
    ) -> AgentMonitorRuntimeActionResult {
        guard let action = openRemoteDesktopAction else {
            return .failure("OpenUU 远控动作尚未配置，未执行整台桌面连接。")
        }
        let result = action(
            hostKey,
            resolveRemoteDeviceID(hostKey: hostKey, hostDeviceID: hostDeviceID)
        )
        if result.succeeded {
            dismissPanelAfterOpeningRemoteWindow()
        }
        return result
    }

    private func performOpenRemoteApp(
        hostKey: String,
        hostDeviceID: String?,
        source: AgentMonitorSource,
        bundleID: String,
        appName: String
    ) -> AgentMonitorRuntimeActionResult {
        guard let action = openRemoteAppAction else {
            return .failure("OpenUU 远控动作尚未配置，未执行远端应用打开。")
        }
        let result = action(
            hostKey,
            resolveRemoteDeviceID(hostKey: hostKey, hostDeviceID: hostDeviceID),
            source,
            bundleID,
            appName
        )
        if result.succeeded {
            dismissPanelAfterOpeningRemoteWindow()
        }
        return result
    }

    func codingModePhase(for deviceID: String) -> AgentMonitorCodingModePhase {
        guard codingModeDeviceID == deviceID else {
            return .idle
        }
        return codingModePhase
    }

    /// Starts the Coding-mode Agent Observer for a device that already has a
    /// successfully connected OpenUU remote-control session. The Host
    /// auto-approves only when its active remote-control Viewer session belongs
    /// to the same device identity (see `openuu_agent_approve_coding_grant`).
    @discardableResult
    func startCodingMode(
        for device: ManagedRemoteDevice,
        session: RemotePeerSession?
    ) -> AgentMonitorRuntimeActionResult {
        guard let session else {
            return recordCodingModeFailure(
                deviceID: device.id,
                message: "该设备尚未建立原远控会话，请先连接后再启动 Coding 模式。"
            )
        }
        guard session.phase.isConnected else {
            return recordCodingModeFailure(
                deviceID: device.id,
                message: "原远控连接尚未成功，无法启动 Coding 模式。"
            )
        }
        if case .revoked(let message) = codingModePhase(for: device.id) {
            return .failure(message)
        }
        let sessionRemoteID = session.remoteDeviceID
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let savedRemoteID = device.remoteDeviceID
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let remoteIdentity = sessionRemoteID.isEmpty ? savedRemoteID : sessionRemoteID
        guard !remoteIdentity.isEmpty else {
            return recordCodingModeFailure(
                deviceID: device.id,
                message: AgentMonitorCodingModeError.missingDeviceIdentity.message
            )
        }
        panelModel.registerHostDisplayAlias(
            deviceID: remoteIdentity,
            alias: device.alias
        )
        let sessionPIN = session.lastConnectPassword
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let savedPIN = device.savedPassword
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let effectivePIN = sessionPIN.isEmpty ? savedPIN : sessionPIN
        let request: AgentMonitorObserverConnectionRequest
        switch AgentMonitorCodingMode.makeRequest(
            deviceID: remoteIdentity,
            target: session.target,
            port: session.port,
            pin: effectivePIN,
            subscriptionID: AgentMonitorCodingMode.makeSubscriptionID()
        ) {
        case .success(let value):
            request = value
        case .failure(let error):
            return recordCodingModeFailure(deviceID: device.id, message: error.message)
        }

        if !isMonitoringEnabled {
            setMonitoringEnabled(true)
        }
        guard isMonitoringEnabled, let runtimeCoordinator else {
            return recordCodingModeFailure(
                deviceID: device.id,
                message: "无法启动 Agent 监控运行时。"
            )
        }
        let result = runtimeCoordinator.startCodingObserver(
            deviceID: device.id,
            request: request
        )
        if !result.succeeded {
            recordCodingModeFailure(deviceID: device.id, message: result.message)
        }
        return result
    }

    func remoteSessionDidDisconnect(deviceID: String) {
        if let remoteDeviceID = remoteDeviceIDBySessionID.removeValue(
            forKey: deviceID
        ) {
            if !remoteDeviceIDBySessionID.values.contains(remoteDeviceID) {
                runningAppsByRemoteDeviceID.removeValue(forKey: remoteDeviceID)
                panelModelStorage?.clearRunningApps(deviceID: remoteDeviceID)
            }
        }
        panelModelStorage?.setConnectedRemoteDeviceIDs(
            Set(remoteDeviceIDBySessionID.values)
        )
        guard codingModeDeviceID == deviceID else {
            return
        }
        runtimeCoordinator?.stopCodingObserverIfNeeded(deviceID: deviceID)
        if codingModeDeviceID == deviceID {
            applyCodingModeState(deviceID: nil, phase: .idle)
        }
    }

    func remoteSessionDidConnect(
        sessionID: String,
        remoteDeviceID: String,
        alias: String? = nil
    ) {
        let remote = remoteDeviceID.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !remote.isEmpty else {
            return
        }
        if let previous = remoteDeviceIDBySessionID[sessionID],
           previous != remote {
            panelModelStorage?.clearRunningApps(deviceID: previous)
        }
        remoteDeviceIDBySessionID[sessionID] = remote
        runningAppsByRemoteDeviceID[remote] = []
        panelModelStorage?.updateRunningApps(deviceID: remote, apps: [])
        panelModelStorage?.setConnectedRemoteDeviceIDs(
            Set(remoteDeviceIDBySessionID.values)
        )
        if let alias, !alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            panelModelStorage?.registerHostDisplayAlias(deviceID: remote, alias: alias)
        }
        panelModelStorage?.syncPendingNotesToHost(
            hostKey: AgentMonitorRuntimeAlias.host(remote),
            hostDeviceID: remote
        )
    }

    func remoteSessionDidUpdateApps(
        sessionID: String,
        remoteDeviceID: String,
        apps: [RemoteAppSummary]
    ) {
        let remote = remoteDeviceID.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !remote.isEmpty else {
            return
        }
        guard remoteDeviceIDBySessionID[sessionID] == remote else {
            return
        }
        let descriptors = apps.map {
            AgentMonitorRunningApp(
                bundleID: $0.bundle_id,
                name: $0.name,
                isInstalledOnly: $0.is_installed_only,
                iconPNGBase64: $0.icon_png_b64
            )
        }
        runningAppsByRemoteDeviceID[remote] = descriptors
        panelModelStorage?.updateRunningApps(
            deviceID: remote,
            apps: descriptors
        )
    }

    @discardableResult
    private func recordCodingModeFailure(
        deviceID: String,
        message: String
    ) -> AgentMonitorRuntimeActionResult {
        applyCodingModeState(deviceID: deviceID, phase: .failed(message))
        return .failure(message)
    }

    private func applyCodingModeState(
        deviceID: String?,
        phase: AgentMonitorCodingModePhase
    ) {
        if codingModeDeviceID != deviceID {
            codingModeDeviceID = deviceID
        }
        if codingModePhase != phase {
            codingModePhase = phase
        }
    }

    // MARK: - Entry & Notification Actions

    private func handleStatusItemToggle(_ button: NSStatusBarButton?) {
        guard isMonitoringEnabled else {
            return
        }
        let controller = ensurePanelController()
        let anchor = Self.anchorRectOnScreen(for: button)
            ?? MenuBarAndDockCoordinator.shared.currentStatusButtonRectOnScreen()
        controller.toggle(
            anchorRectOnScreen: anchor,
            statusButtonWindow: button?.window
        )
    }

    private func showPanelFromMenu(_ button: NSStatusBarButton?) {
        guard isMonitoringEnabled else {
            return
        }
        Task { @MainActor [weak self] in
            guard let self, self.isMonitoringEnabled else { return }
            let controller = self.ensurePanelController()
            let anchor = Self.anchorRectOnScreen(for: button)
                ?? MenuBarAndDockCoordinator.shared.currentStatusButtonRectOnScreen()
            controller.present(
                anchorRectOnScreen: anchor,
                statusButtonWindow: button?.window
            )
        }
    }

    /// Notification click entry: validates the notification against current
    /// task + authorization revision before opening. Invalidated references
    /// may open the panel only to show the safe expired notice, never the old
    /// request or old actions.
    @discardableResult
    func openNotification(
        _ reference: AgentMonitorNotificationReference,
        now: Date = Date()
    ) -> AgentMonitorNotificationOpenOutcome {
        guard isMonitoringEnabled else {
            return .invalidated(reason: .monitoringDisabled)
        }
        let outcome = panelModel.openNotification(reference, now: now)
        let controller = ensurePanelController()
        controller.present(
            anchorRectOnScreen: MenuBarAndDockCoordinator.shared.currentStatusButtonRectOnScreen(),
            statusButtonWindow: nil
        )
        return outcome
    }

    /// Future Settings UI can call this to expose the same persisted preference.
    var leftClickOpensMenuPreference: Bool {
        leftClickOpensMenu
    }

    static func anchorRectOnScreen(for button: NSStatusBarButton?) -> CGRect? {
        guard let button, let window = button.window else {
            return nil
        }
        let rectInWindow = button.convert(button.bounds, to: nil)
        return window.convertToScreen(rectInWindow)
    }
}
