import Combine
import Foundation

enum AgentMonitorPanelSection: String, CaseIterable, Identifiable, Sendable {
    case tasks
    case sources
    case authorizations
    case connection

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .tasks: return "任务"
        case .sources: return "来源"
        case .authorizations: return "授权"
        case .connection: return "连接"
        }
    }

    var symbolName: String {
        switch self {
        case .tasks: return "list.bullet.rectangle"
        case .sources: return "square.grid.2x2"
        case .authorizations: return "checkmark.shield"
        case .connection: return "point.3.connected.trianglepath.dotted"
        }
    }
}

enum AgentMonitorPanelOverlay: Equatable, Sendable {
    case settings
    case sourceDetail(AgentMonitorSource)
}

enum AgentMonitorConfirmation: Equatable, Sendable {
    case revokeAuthorization(id: String, deviceAlias: String)
    case disableMonitoring
}

struct AgentMonitorPanelBanner: Identifiable, Equatable, Sendable {
    enum Style: Equatable, Sendable {
        case info
        case warning
        case error
    }

    let id = UUID()
    let style: Style
    let message: String
}

@MainActor
final class AgentMonitorPanelModel: ObservableObject {
    @Published private(set) var snapshot: AgentMonitorSnapshot
    @Published private(set) var referenceTime: Date
    @Published var selectedSection: AgentMonitorPanelSection = .tasks
    @Published var selectedGroup: AgentMonitorTaskGroup = .pending
    @Published var selectedTaskID: String?
    @Published var searchText: String = ""
    @Published var unreadOnly: Bool = false
    @Published var sourceFilter: AgentMonitorSource?
    @Published private(set) var unreadTaskIDs: Set<String>
    @Published private(set) var mutedTaskIDs: Set<String> = []
    @Published private(set) var isAllMuted: Bool = false
    @Published private(set) var pendingConfirmation: AgentMonitorConfirmation?
    @Published var activeOverlay: AgentMonitorPanelOverlay?
    @Published private(set) var banner: AgentMonitorPanelBanner?
    @Published private(set) var isScreenLocked: Bool = false
    @Published private(set) var lastUnlockRevalidationAt: Date?
    @Published private(set) var lastAppliedRangeID: UInt64 = 0
    @Published private(set) var requiresSnapshotRebuild: Bool = false
    @Published private(set) var lastPanelHiddenAt: Date?
    @Published private(set) var hostRuntimeObservation: AgentMonitorRuntimeObservation?
    @Published private(set) var observerRuntimeObservation: AgentMonitorRuntimeObservation?
    @Published private(set) var pendingHostSubscription: AgentMonitorPendingSubscription?
    @Published var observerTarget: String = ""
    @Published var observerPortText: String = "39481"
    @Published var observerPIN: String = ""
    @Published var observerSubscriptionID: String
    @Published private(set) var observerConnectionRequestedAt: Date?
    @Published var leftClickOpensMenuPreference: Bool = false {
        didSet {
            guard oldValue != leftClickOpensMenuPreference else {
                return
            }
            onLeftClickPreferenceChanged?(leftClickOpensMenuPreference)
        }
    }

    var onLeftClickPreferenceChanged: ((Bool) -> Void)?
    var onDisableMonitoringRequested: (() -> Void)?
    var revokeAuthorizationHandler: ((AgentMonitorAuthorization) -> AgentMonitorRuntimeActionResult)?
    var approvePendingSubscriptionHandler: ((AgentMonitorPendingSubscription) -> AgentMonitorRuntimeActionResult)?
    var rejectPendingSubscriptionHandler: ((AgentMonitorPendingSubscription) -> AgentMonitorRuntimeActionResult)?
    var connectObserverHandler: ((AgentMonitorObserverConnectionRequest) -> AgentMonitorRuntimeActionResult)?
    var disconnectObserverHandler: (() -> AgentMonitorRuntimeActionResult)?
    var refreshRuntimeHandler: (() -> AgentMonitorRuntimeActionResult)?

    private var hasAppliedDelta = false
    private var hostAuthorizationIDs: Set<String> = []
    private var observerAuthorizationIDs: Set<String> = []

    init(snapshot: AgentMonitorSnapshot, now: Date = Date()) {
        self.snapshot = snapshot
        self.referenceTime = now
        self.observerSubscriptionID = "agent-\(UUID().uuidString.lowercased().prefix(12))"
        let actionable = AgentMonitorActionableBadge.actionableTasks(
            tasks: snapshot.tasks,
            authorizations: snapshot.authorizations,
            at: now
        )
        self.unreadTaskIDs = Set(actionable.map(\.id))
        self.selectedTaskID = nil
        self.selectFirstAvailableTaskInCurrentGroup(clearUnread: false)
    }

    // MARK: - Derived State

    var selectedTask: AgentMonitorTask? {
        guard let selectedTaskID else {
            return nil
        }
        return snapshot.tasks.first(where: { $0.id == selectedTaskID })
    }

    var actionableCount: Int {
        AgentMonitorActionableBadge.count(
            tasks: snapshot.tasks,
            authorizations: snapshot.authorizations,
            at: referenceTime
        )
    }

    var unreadCount: Int {
        unreadTaskIDs.count
    }

    var onlineDeviceCount: Int {
        let active = snapshot.authorizations.filter { $0.isValid(at: referenceTime) }
        return Set(active.map(\.deviceAlias)).count
    }

    var sourceCoverage: [AgentMonitorSourceHealth] {
        AgentMonitorSourceCoverage.normalized(
            snapshot.sources,
            generatedAt: snapshot.generatedAt
        )
    }

    var sourceCoverageSummary: AgentMonitorSourceCoverageSummary {
        AgentMonitorSourceCoverageSummary(
            items: sourceCoverage,
            generatedAt: snapshot.generatedAt
        )
    }

    var authorizations: [AgentMonitorAuthorization] {
        snapshot.authorizations
    }

    var connection: AgentMonitorConnectionSummary {
        snapshot.connection
    }

    var effectiveSyncStatus: AgentMonitorSyncStatus {
        snapshot.connection.effectiveSyncStatus(at: referenceTime)
    }

    var effectiveUnavailableReason: String? {
        snapshot.connection.effectiveUnavailableReason(at: referenceTime)
    }

    var isDirectOnlySelectable: Bool {
        AgentMonitorDirectOnlyCapability.isAvailable
    }

    var observerPort: UInt16? {
        let trimmed = observerPortText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = UInt16(trimmed), value > 0 else {
            return nil
        }
        return value
    }

    var isObserverSubscriptionIDValid: Bool {
        let value = observerSubscriptionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 64 else {
            return false
        }
        return value.utf8.allSatisfy { byte in
            (byte >= 48 && byte <= 57)
                || (byte >= 65 && byte <= 90)
                || (byte >= 97 && byte <= 122)
                || byte == 45
                || byte == 95
                || byte == 46
                || byte == 58
        }
    }

    var canRequestObserverConnection: Bool {
        !observerTarget.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && observerPort != nil
            && !observerPIN.isEmpty
            && isObserverSubscriptionIDValid
    }

    var isInteractionBusy: Bool {
        pendingConfirmation != nil || activeOverlay != nil
    }

    var canDismissPanel: Bool {
        !isInteractionBusy
    }

    var shouldObscureContent: Bool {
        isScreenLocked
    }

    var groupCounts: [AgentMonitorTaskGroup: Int] {
        var counts: [AgentMonitorTaskGroup: Int] = [:]
        for group in AgentMonitorTaskGroup.allCases {
            counts[group] = 0
        }
        for task in snapshot.tasks {
            counts[task.group, default: 0] += 1
        }
        return counts
    }

    func count(for group: AgentMonitorTaskGroup) -> Int {
        groupCounts[group] ?? 0
    }

    func visibleTasks(for group: AgentMonitorTaskGroup) -> [AgentMonitorTask] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = snapshot.tasks.filter { task in
            guard task.group == group else {
                return false
            }
            if let sourceFilter, task.source != sourceFilter {
                return false
            }
            if unreadOnly && !unreadTaskIDs.contains(task.id) {
                return false
            }
            guard !query.isEmpty else {
                return true
            }
            let searchable = [
                task.projectAlias,
                task.sessionAlias,
                task.hostAlias,
                task.source.displayName,
                task.phase.displayName,
                task.confidence.displayName,
                task.waitReason?.displayName ?? "",
                task.resolution.displayName,
            ]
            return searchable.contains { $0.lowercased().contains(query) }
        }
        return filtered.sorted { lhs, rhs in
            if group == .pending, lhs.phase != rhs.phase {
                if lhs.phase == .waitingApproval {
                    return true
                }
                if rhs.phase == .waitingApproval {
                    return false
                }
            }
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id < rhs.id
        }
    }

    func sourceHealth(for source: AgentMonitorSource) -> AgentMonitorSourceHealth {
        sourceCoverage.first(where: { $0.source == source })
            ?? AgentMonitorSourceHealth(
                source: source,
                status: .unknown,
                hostVersion: "—",
                coverage: "尚未收到该来源的任务状态投影",
                confidence: .unknown,
                observedAt: snapshot.generatedAt,
                detail: "无来源报告"
            )
    }

    func taskCount(forAuthorization authorizationID: String) -> Int {
        snapshot.tasks.filter { $0.authorizationID == authorizationID && $0.resolution == .active }.count
    }

    func isTaskUnread(_ taskID: String) -> Bool {
        unreadTaskIDs.contains(taskID)
    }

    func isTaskMuted(_ taskID: String) -> Bool {
        if isAllMuted || mutedTaskIDs.contains(taskID) {
            return true
        }
        guard let task = snapshot.tasks.first(where: { $0.id == taskID }),
              let authorization = snapshot.authorizations.first(where: { $0.id == task.authorizationID }) else {
            return false
        }
        return authorization.isMuted
    }

    func supportedLocalActions(for task: AgentMonitorTask) -> [AgentMonitorTaskLocalAction] {
        task.supportedLocalActions(isUnread: isTaskUnread(task.id))
    }

    // MARK: - UI Selection & Filters

    func selectSection(_ section: AgentMonitorPanelSection) {
        selectedSection = section
        if section == .tasks {
            ensureSelectionAvailable(clearUnread: false)
        }
    }

    func selectGroup(_ group: AgentMonitorTaskGroup) {
        selectedGroup = group
        if let selectedTask, selectedTask.group != group {
            selectedTaskID = nil
        }
        selectFirstAvailableTaskInCurrentGroup(clearUnread: false)
    }

    func selectTask(_ taskID: String?) {
        guard let taskID else {
            selectedTaskID = nil
            return
        }
        guard let task = snapshot.tasks.first(where: { $0.id == taskID }) else {
            selectedTaskID = nil
            return
        }
        selectedTaskID = task.id
        unreadTaskIDs.remove(task.id)
        banner = nil
    }

    func setSearchText(_ text: String) {
        searchText = text
    }

    func setSourceFilter(_ source: AgentMonitorSource?) {
        sourceFilter = source
    }

    func toggleUnreadOnly() {
        unreadOnly.toggle()
    }

    func clearTaskFilters() {
        searchText = ""
        sourceFilter = nil
        unreadOnly = false
    }

    // MARK: - Mute, Unread & Local Actions

    func toggleAllMuted() {
        isAllMuted.toggle()
        if isAllMuted {
            setBanner(.info, "已静音本地提醒；采集、待处理计数与未读继续更新。")
        } else {
            setBanner(.info, "已恢复本地提醒。")
        }
    }

    func toggleMuteTask(_ taskID: String) {
        guard let task = snapshot.tasks.first(where: { $0.id == taskID }),
              task.resolution == .active else {
            return
        }
        if mutedTaskIDs.contains(taskID) {
            mutedTaskIDs.remove(taskID)
        } else {
            mutedTaskIDs.insert(taskID)
        }
    }

    func markTaskRead(_ taskID: String) {
        unreadTaskIDs.remove(taskID)
    }

    func markAllTasksRead() {
        unreadTaskIDs.removeAll()
    }

    @discardableResult
    func performLocalAction(_ action: AgentMonitorTaskLocalAction, taskID: String) -> Bool {
        guard let task = snapshot.tasks.first(where: { $0.id == taskID }),
              task.resolution == .active,
              supportedLocalActions(for: task).contains(action) else {
            return false
        }
        switch action {
        case .muteTask:
            toggleMuteTask(taskID)
        case .markRead:
            markTaskRead(taskID)
        }
        return true
    }

    func toggleMuteAuthorization(_ authorizationID: String) {
        guard let index = snapshot.authorizations.firstIndex(where: { $0.id == authorizationID }),
              !snapshot.authorizations[index].isRevoked else {
            return
        }
        var updated = snapshot
        updated.authorizations[index].isMuted.toggle()
        snapshot = updated
    }

    // MARK: - Authorization Revocation

    func requestRevokeAuthorization(_ authorizationID: String) {
        guard let authorization = snapshot.authorizations.first(where: { $0.id == authorizationID }),
              !authorization.isRevoked else {
            return
        }
        pendingConfirmation = .revokeAuthorization(
            id: authorizationID,
            deviceAlias: authorization.deviceAlias
        )
    }

    func requestDisableMonitoring() {
        guard !isScreenLocked else {
            return
        }
        pendingConfirmation = .disableMonitoring
    }

    @discardableResult
    func confirmPendingAction(now: Date? = nil) -> Bool {
        let actionTime = now ?? referenceTime
        guard let confirmation = pendingConfirmation else {
            return false
        }
        pendingConfirmation = nil
        switch confirmation {
        case .revokeAuthorization(let id, let deviceAlias):
            guard let index = snapshot.authorizations.firstIndex(where: { $0.id == id }),
                  !snapshot.authorizations[index].isRevoked else {
                return false
            }
            guard let revokeAuthorizationHandler else {
                referenceTime = max(referenceTime, actionTime)
                setBanner(.error, "运行时未连接：未执行撤销，也不会在本地伪造撤销结果。")
                return false
            }
            let authorization = snapshot.authorizations[index]
            let result = revokeAuthorizationHandler(authorization)
            referenceTime = max(referenceTime, actionTime)
            revalidateUnread(at: referenceTime)
            reconcileConfirmationAndOverlay(now: referenceTime)
            ensureSelectionAvailable(clearUnread: false)
            if result.succeeded {
                setBanner(
                    .info,
                    result.message.isEmpty
                        ? "已撤销“\(deviceAlias)”的监控授权；原配对、远控与 Host 不受影响。"
                        : result.message
                )
            } else {
                setBanner(.error, result.message)
            }
            return result.succeeded
        case .disableMonitoring:
            activeOverlay = nil
            banner = nil
            onDisableMonitoringRequested?()
            return true
        }
    }

    func cancelPendingAction() {
        pendingConfirmation = nil
    }

    // MARK: - Overlays, Escape & Dismissal State

    func openOverlay(_ overlay: AgentMonitorPanelOverlay) {
        guard !isScreenLocked else {
            return
        }
        activeOverlay = overlay
    }

    func closeOverlay() {
        activeOverlay = nil
    }

    /// Returns true when the Escape key was consumed by a child interaction.
    /// Returning false lets the panel controller dismiss the panel itself.
    func handleEscape() -> Bool {
        if isScreenLocked {
            return true
        }
        if pendingConfirmation != nil {
            pendingConfirmation = nil
            return true
        }
        if activeOverlay != nil {
            activeOverlay = nil
            return true
        }
        return false
    }

    func handlePanelBecameVisible() {
        lastPanelHiddenAt = nil
    }

    func markPanelHidden(now: Date = Date()) {
        lastPanelHiddenAt = now
    }

    func prepareForDisable() {
        pendingConfirmation = nil
        activeOverlay = nil
        banner = nil
    }

    // MARK: - Banner

    func dismissBanner() {
        banner = nil
    }

    private func setBanner(_ style: AgentMonitorPanelBanner.Style, _ message: String) {
        banner = AgentMonitorPanelBanner(style: style, message: message)
    }

    // MARK: - Clock & Revalidation

    func tick(now: Date = Date()) {
        referenceTime = now
        revalidateUnread(at: now)
    }

    private func revalidateUnread(at now: Date) {
        let validIDs = Set(
            AgentMonitorActionableBadge.actionableTasks(
                tasks: snapshot.tasks,
                authorizations: snapshot.authorizations,
                at: now
            )
            .map(\.id)
        )
        unreadTaskIDs.formIntersection(validIDs)
    }

    // MARK: - Notification Opening

    @discardableResult
    func openNotification(
        _ reference: AgentMonitorNotificationReference,
        now: Date? = nil
    ) -> AgentMonitorNotificationOpenOutcome {
        let actionTime = now ?? referenceTime
        let validation = reference.validate(
            tasks: snapshot.tasks,
            authorizations: snapshot.authorizations,
            now: actionTime
        )
        switch validation {
        case .valid(let task):
            focusTask(task)
            return .opened(taskID: task.id)
        case .invalid(let reason):
            revalidateUnread(at: actionTime)
            if selectedTaskID == reference.taskID {
                selectedTaskID = nil
            }
            selectedSection = .tasks
            pendingConfirmation = nil
            activeOverlay = nil
            setBanner(
                .warning,
                "该通知已失效：\(reason.displayName)。未打开旧请求或旧操作。"
            )
            return .invalidated(reason: reason)
        }
    }

    private func focusTask(_ task: AgentMonitorTask) {
        selectedSection = .tasks
        selectedGroup = task.group
        selectedTaskID = task.id
        searchText = ""
        unreadOnly = false
        sourceFilter = nil
        pendingConfirmation = nil
        activeOverlay = nil
        banner = nil
        unreadTaskIDs.remove(task.id)
    }

    // MARK: - Screen Lock Privacy

    func setScreenLocked(_ locked: Bool, now: Date = Date()) {
        if locked {
            guard !isScreenLocked else {
                return
            }
            isScreenLocked = true
            pendingConfirmation = nil
            activeOverlay = nil
            referenceTime = now
            revalidateUnread(at: now)
            return
        }
        guard isScreenLocked else {
            return
        }
        isScreenLocked = false
        lastUnlockRevalidationAt = now
        referenceTime = now
        revalidateUnread(at: now)
        reconcileConfirmationAndOverlay(now: now)
    }

    // MARK: - Runtime FFI State

    func resetRuntimeState(now: Date = Date()) {
        hostRuntimeObservation = nil
        observerRuntimeObservation = nil
        pendingHostSubscription = nil
        observerConnectionRequestedAt = nil
        hostAuthorizationIDs.removeAll()
        observerAuthorizationIDs.removeAll()
        var updated = snapshot
        updated.authorizations.removeAll { $0.runtimeRole != nil }
        updated.connection = AgentMonitorSnapshot.waitingForRuntime(now: now).connection
        snapshot = updated
        referenceTime = now
        revalidateUnread(at: now)
        reconcileConfirmationAndOverlay(now: now)
        ensureSelectionAvailable(clearUnread: false)
    }

    func markMonitoringDisabled(now: Date = Date()) {
        pendingHostSubscription = nil
        observerConnectionRequestedAt = nil
        hostRuntimeObservation = nil
        observerRuntimeObservation = nil
        var updated = snapshot
        updated.connection.syncStatus = .offline
        updated.connection.unavailableReason = "Agent 监控已关闭"
        updated.connection.heartbeatAckAt = nil
        updated.connection.runtimeObservation = nil
        snapshot = updated
        referenceTime = now
        revalidateUnread(at: now)
    }

    @discardableResult
    func applyHostRuntimeState(
        statusJSON: String?,
        grantsJSON: String?,
        pendingJSON: String?,
        now: Date = Date()
    ) -> Bool {
        guard let status = AgentMonitorRuntimePayloadCodec.decodeStatus(statusJSON) else {
            reportRuntimeIssue("Host 运行时状态 JSON 无法解析；保留上次已知状态。")
            return false
        }
        let observation = AgentMonitorRuntimeObservation(
            role: .host,
            status: status,
            observedAt: now
        )
        hostRuntimeObservation = observation

        if let grantsPayload = AgentMonitorRuntimePayloadCodec.decodeGrants(grantsJSON) {
            replaceAuthorizations(
                role: .host,
                records: grantsPayload.grants,
                now: now
            )
        }
        if let pending = AgentMonitorRuntimePayloadCodec.decodePending(pendingJSON),
           pending.pending {
            pendingHostSubscription = pending
        } else {
            pendingHostSubscription = nil
        }

        reconcileRuntimeAuthorizations(at: now)
        refreshRuntimeConnection()
        referenceTime = now
        revalidateUnread(at: now)
        reconcileConfirmationAndOverlay(now: now)
        ensureSelectionAvailable(clearUnread: false)
        return true
    }

    @discardableResult
    func applyObserverRuntimeState(
        statusJSON: String?,
        grantsJSON: String?,
        now: Date = Date()
    ) -> Bool {
        guard let status = AgentMonitorRuntimePayloadCodec.decodeStatus(statusJSON) else {
            reportRuntimeIssue("观察端运行时状态 JSON 无法解析；保留上次已知状态。")
            return false
        }
        observerRuntimeObservation = AgentMonitorRuntimeObservation(
            role: .observer,
            status: status,
            observedAt: now
        )
        if let grantsPayload = AgentMonitorRuntimePayloadCodec.decodeGrants(grantsJSON) {
            replaceAuthorizations(
                role: .observer,
                records: grantsPayload.grants,
                now: now
            )
        }

        reconcileRuntimeAuthorizations(at: now)
        refreshRuntimeConnection()
        referenceTime = now
        revalidateUnread(at: now)
        reconcileConfirmationAndOverlay(now: now)
        ensureSelectionAvailable(clearUnread: false)
        return true
    }

    @discardableResult
    func approvePendingSubscription() -> Bool {
        guard let pending = pendingHostSubscription else {
            setBanner(.warning, "没有待审批的观察端订阅请求。")
            return false
        }
        guard let approvePendingSubscriptionHandler else {
            setBanner(.error, "运行时未连接：无法批准订阅，也不会伪造授权。")
            return false
        }
        let result = approvePendingSubscriptionHandler(pending)
        if result.succeeded {
            if pendingHostSubscription == pending {
                pendingHostSubscription = nil
            }
            setBanner(.info, result.message)
        } else {
            setBanner(.error, result.message)
        }
        return result.succeeded
    }

    @discardableResult
    func rejectPendingSubscription() -> Bool {
        guard let pending = pendingHostSubscription else {
            setBanner(.warning, "没有待审批的观察端订阅请求。")
            return false
        }
        guard let rejectPendingSubscriptionHandler else {
            setBanner(.error, "运行时未连接：无法拒绝订阅。")
            return false
        }
        let result = rejectPendingSubscriptionHandler(pending)
        if result.succeeded {
            if pendingHostSubscription == pending {
                pendingHostSubscription = nil
            }
            setBanner(.info, result.message)
        } else {
            setBanner(.error, result.message)
        }
        return result.succeeded
    }

    @discardableResult
    func requestObserverConnection(now: Date = Date()) -> Bool {
        let target = observerTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else {
            setBanner(.error, "请输入远端 Host 地址、设备码或 openuu:// 票据。")
            return false
        }
        guard let port = observerPort else {
            setBanner(.error, "端口无效；请输入 1–65535。")
            return false
        }
        let pin = observerPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pin.isEmpty else {
            setBanner(.error, "请输入本次连接 PIN；PIN 不会被保存。")
            return false
        }
        let subscriptionID = observerSubscriptionID
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard isObserverSubscriptionIDValid else {
            setBanner(.error, "订阅 ID 仅支持 1–64 位字母、数字及 - _ . :。")
            return false
        }
        guard let connectObserverHandler else {
            setBanner(.error, "运行时未连接：无法发起 Agent 观察端连接。")
            return false
        }

        let request = AgentMonitorObserverConnectionRequest(
            target: target,
            port: port,
            pin: pin,
            subscriptionID: subscriptionID
        )
        observerPIN = ""
        let result = connectObserverHandler(request)
        referenceTime = max(referenceTime, now)
        if result.succeeded {
            observerConnectionRequestedAt = now
            setBanner(.info, result.message)
        } else {
            setBanner(.error, result.message)
        }
        return result.succeeded
    }

    @discardableResult
    func disconnectObserver(now: Date = Date()) -> Bool {
        guard let disconnectObserverHandler else {
            setBanner(.error, "运行时未连接：无法断开 Agent 观察端。")
            return false
        }
        let result = disconnectObserverHandler()
        referenceTime = max(referenceTime, now)
        if result.succeeded {
            observerConnectionRequestedAt = nil
            setBanner(.info, result.message)
        } else {
            setBanner(.error, result.message)
        }
        return result.succeeded
    }

    func reportRuntimeIssue(_ message: String) {
        guard !message.isEmpty else { return }
        if banner?.style == .error && banner?.message == message {
            return
        }
        setBanner(.error, message)
    }

    func reportRuntimeInfo(_ message: String) {
        guard !message.isEmpty else { return }
        setBanner(.info, message)
    }

    private func replaceAuthorizations(
        role: AgentMonitorRuntimeRole,
        records: [AgentMonitorGrantRecordPayload],
        now: Date
    ) {
        let existingByID = Dictionary(
            snapshot.authorizations.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let mapped = records
            .filter { !$0.grantID.isEmpty }
            .map { mappedAuthorization($0, role: role, existing: existingByID[$0.grantID], now: now) }
        let mappedIDs = Set(mapped.map(\.id))

        var updated = snapshot
        switch role {
        case .host:
            updated.authorizations = updated.authorizations.filter {
                $0.runtimeRole == .observer
            } + mapped
            hostAuthorizationIDs = mappedIDs
        case .observer:
            updated.authorizations = updated.authorizations.filter {
                $0.runtimeRole == .host
            } + mapped
            observerAuthorizationIDs = mappedIDs
        }
        updated.authorizations.sort { lhs, rhs in
            if lhs.isRevoked != rhs.isRevoked {
                return !lhs.isRevoked
            }
            if lhs.revision != rhs.revision {
                return lhs.revision > rhs.revision
            }
            return lhs.id < rhs.id
        }
        snapshot = updated
    }

    private func mappedAuthorization(
        _ record: AgentMonitorGrantRecordPayload,
        role: AgentMonitorRuntimeRole,
        existing: AgentMonitorAuthorization?,
        now: Date
    ) -> AgentMonitorAuthorization {
        let revoked = record.status == "revoked" || record.revokedAtMS != nil
        let revokedAt: Date? = revoked
            ? millisecondsDate(record.revokedAtMS) ?? now
            : nil
        let deviceAlias: String
        let hostAlias: String
        switch role {
        case .host:
            deviceAlias = AgentMonitorRuntimeAlias.device(record.subjectDeviceID)
            hostAlias = "本机 OpenUU Host"
        case .observer:
            deviceAlias = "本机观察端"
            hostAlias = AgentMonitorRuntimeAlias.host(record.issuerDeviceID)
        }
        return AgentMonitorAuthorization(
            id: record.grantID,
            deviceAlias: deviceAlias,
            hostAlias: hostAlias,
            direction: record.direction == "host_to_observer"
                ? .hostToObserver
                : .observerToHost,
            purpose: record.purpose == "status_projection"
                ? .statusProjection
                : .nativeAction,
            revision: max(0, record.revision),
            issuedAt: millisecondsDate(record.issuedAtMS) ?? Date(timeIntervalSince1970: 0),
            expiresAt: millisecondsDate(record.expiresAtMS) ?? Date(timeIntervalSince1970: 0),
            scopes: record.scopes,
            isMuted: existing?.isMuted ?? false,
            revokedAt: revokedAt,
            revokedReason: record.revokeReason,
            runtimeRole: role
        )
    }

    private func reconcileRuntimeAuthorizations(at now: Date) {
        let revokedIDs = Set(
            snapshot.authorizations
                .filter(\.isRevoked)
                .map(\.id)
        )
        let validAuthorizationIDs = Set(
            snapshot.authorizations
                .filter { $0.isValid(at: now) }
                .map(\.id)
        )
        var updated = snapshot
        var changed = false
        for index in updated.tasks.indices {
            let authorizationID = updated.tasks[index].authorizationID
            if revokedIDs.contains(authorizationID) {
                if updated.tasks[index].resolution != .revoked
                    || updated.tasks[index].actionable {
                    updated.tasks[index].resolution = .revoked
                    updated.tasks[index].actionable = false
                    changed = true
                }
            } else if !validAuthorizationIDs.contains(authorizationID),
                      updated.tasks[index].actionable {
                updated.tasks[index].actionable = false
                changed = true
            }
        }
        if changed {
            snapshot = updated
        }
    }

    private func refreshRuntimeConnection() {
        guard let observation = observerRuntimeObservation ?? hostRuntimeObservation else {
            var waiting = AgentMonitorSnapshot.waitingForRuntime(now: referenceTime).connection
            waiting.lastRetryAt = snapshot.connection.lastRetryAt
            var updated = snapshot
            updated.connection = waiting
            snapshot = updated
            return
        }

        let status = observation.status
        let path = verifiedRuntimePath(status)
        let (syncStatus, unavailableReason) = runtimeSyncStatus(
            status,
            role: observation.role
        )
        var connection = snapshot.connection
        connection.mode = .followOpenUU
        connection.verifiedPath = path
        connection.lastVerifiedAt = status.connected ? observation.observedAt : nil
        connection.directOnlySendConfirmed = false
        connection.heartbeatAckAt = nil
        connection.syncStatus = syncStatus
        connection.unavailableReason = unavailableReason
        connection.queuedProjectionCount = max(0, status.outboxPending)
        connection.agentRelayBytes = 0
        connection.isAgentRelayByteCountMeasured = false
        connection.runtimeObservation = observation
        connection.upstreamPathSummary = runtimePathSummary(status, role: observation.role)

        var updated = snapshot
        updated.connection = connection
        snapshot = updated
    }

    private func verifiedRuntimePath(_ status: AgentMonitorRuntimeStatus) -> AgentMonitorVerifiedPath {
        switch status.linkMode {
        case "lan":
            return .lanDirect
        case "wan_direct":
            return .directPeerToPeer
        case "wan_relay":
            return .relay
        default:
            return .unknown
        }
    }

    private func runtimeSyncStatus(
        _ status: AgentMonitorRuntimeStatus,
        role: AgentMonitorRuntimeRole
    ) -> (AgentMonitorSyncStatus, String?) {
        if status.grantState == "revoked" {
            return (.unauthorized, "授权已撤销")
        }
        if status.grantState == "expired" {
            return (.unauthorized, "授权已过期，需要重新订阅批准")
        }
        if role == .host && !status.hostAgentEnabled {
            return (.offline, "Host Agent 能力尚未启用")
        }
        if !status.connected {
            return (
                .offline,
                role == .host ? "尚未连接观察端" : "尚未连接远端 Host"
            )
        }
        if !status.logicalOpen {
            return (.syncing, "已连接，正在协商 Agent 会话")
        }
        if status.pendingSubscription {
            return (.unauthorized, "等待本机批准观察端订阅")
        }
        if status.authorized {
            return (
                status.outboxPending > 0 ? .syncing : .synced,
                status.outboxPending > 0 ? "Agent 发送队列中仍有待发帧" : nil
            )
        }
        if status.grantState == "invalid" {
            return (.unauthorized, "授权校验未通过")
        }
        switch role {
        case .host:
            if status.helloReceived {
                return (.unauthorized, "观察端已连接，等待发起或批准订阅")
            }
            return (.syncing, "已连接，等待观察端 Hello")
        case .observer:
            if status.helloAckAccepted {
                return (.unauthorized, "握手已接受，等待 Host 批准订阅")
            }
            return (.unauthorized, "握手尚未接受或等待 Host 响应")
        }
    }

    private func runtimePathSummary(
        _ status: AgentMonitorRuntimeStatus,
        role: AgentMonitorRuntimeRole
    ) -> String {
        let linkMode = status.linkMode ?? "未报告"
        let transport = status.linkTransport ?? "未报告"
        let rtt = status.rttMS.map { "\($0) ms" } ?? "未报告"
        let physicalLAN = status.physicalLAN.map { $0 ? "是" : "否" } ?? "未报告"
        return "真实运行时（\(role.displayName)）：链路模式 \(linkMode)，传输 \(transport)，RTT \(rtt)，物理局域网 \(physicalLAN)。核心未提供心跳 ACK 时间或 Agent 中继字节计量，面板不会用轮询时间替代。"
    }

    private func millisecondsDate(_ milliseconds: Int?) -> Date? {
        guard let milliseconds, milliseconds > 0 else {
            return nil
        }
        return Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1_000)
    }

    // MARK: - Connection Mode

    @discardableResult
    func requestConnectionMode(_ mode: AgentMonitorConnectionMode, now: Date? = nil) -> Bool {
        let actionTime = now ?? referenceTime
        switch mode {
        case .followOpenUU:
            if snapshot.connection.runtimeObservation != nil {
                referenceTime = max(referenceTime, actionTime)
                guard let refreshRuntimeHandler else {
                    setBanner(.info, "当前已跟随 OpenUU 运行时；没有可调用的刷新处理器。")
                    return true
                }
                let result = refreshRuntimeHandler()
                setBanner(
                    result.succeeded ? .info : .warning,
                    result.message
                )
                return result.succeeded
            }
            var connection = snapshot.connection
            connection.mode = .followOpenUU
            connection.lastRetryAt = actionTime
            if connection.syncStatus == .unauthorized {
                // Keep the authorization failure visible until reauthorization.
            } else if connection.heartbeatTimedOut(at: actionTime) {
                connection.syncStatus = .offline
                connection.unavailableReason = nil
            } else {
                connection.syncStatus = connection.queuedProjectionCount > 0 ? .syncing : .synced
                connection.unavailableReason = nil
            }
            saveConnection(connection)
            referenceTime = actionTime
            setBanner(.info, "已切回 follow_openuu，Agent 复用 OpenUU 现有路径。")
            return true
        case .directOnly:
            guard isDirectOnlySelectable else {
                setBanner(
                    .warning,
                    "\(AgentMonitorDirectOnlyCapability.unavailableSummary)，未切换模式。"
                )
                return false
            }
            guard snapshot.connection.directOnlySendConfirmed else {
                setBanner(
                    .warning,
                    "严格直连未开放：尚未确认发送时的直连路径，未切换模式。"
                )
                return false
            }
            var connection = snapshot.connection
            connection.mode = .directOnly
            connection.lastRetryAt = actionTime
            if connection.heartbeatTimedOut(at: actionTime) {
                connection.syncStatus = .offline
                connection.unavailableReason = nil
            } else if connection.verifiedPath.isConfirmedDirect {
                connection.syncStatus = connection.queuedProjectionCount > 0 ? .syncing : .synced
                connection.unavailableReason = nil
            } else {
                connection.syncStatus = .pausedUnavailable
                connection.unavailableReason = "当前不可直连：路径为中继或未知，严格直连下 Agent 未同步"
            }
            saveConnection(connection)
            referenceTime = actionTime
            if connection.syncStatus == .pausedUnavailable {
                setBanner(.warning, "已切换 direct_only；当前不是已确认直连，监控已暂停并等待可用直连路径。")
            } else {
                setBanner(.info, "已切换 direct_only：仅使用已确认的直连发送路径。")
            }
            return true
        }
    }

    @discardableResult
    func retrySync(now: Date? = nil) -> Bool {
        let actionTime = now ?? referenceTime
        if snapshot.connection.runtimeObservation != nil {
            guard let refreshRuntimeHandler else {
                setBanner(.error, "运行时未连接：无法刷新 Agent 状态。")
                return false
            }
            let result = refreshRuntimeHandler()
            referenceTime = max(referenceTime, actionTime)
            var connection = snapshot.connection
            connection.lastRetryAt = actionTime
            saveConnection(connection)
            let liveStatus = connection.effectiveSyncStatus(at: actionTime)
            let isLive = liveStatus == .synced || liveStatus == .syncing
            setBanner(
                isLive ? .info : .warning,
                result.message
            )
            return result.succeeded && isLive
        }
        var connection = snapshot.connection
        connection.lastRetryAt = actionTime
        referenceTime = actionTime
        let status = connection.effectiveSyncStatus(at: actionTime)
        switch status {
        case .synced, .syncing, .idle:
            saveConnection(connection)
            setBanner(.info, "路径保持可用；未改变当前监控模式。")
            return true
        case .pausedUnavailable:
            connection.syncStatus = .pausedUnavailable
            connection.queuedProjectionCount = max(connection.queuedProjectionCount, 1)
            saveConnection(connection)
            setBanner(.warning, "仍不可直连；Agent 投影继续暂存，等待可用直连路径。")
            return false
        case .offline:
            connection.syncStatus = .offline
            saveConnection(connection)
            setBanner(.warning, "仍处于离线：45 秒内没有有效心跳响应，等待重新连接。")
            return false
        case .unauthorized:
            saveConnection(connection)
            setBanner(.warning, "监控授权无效，需要重新授权后才能同步。")
            return false
        }
    }

    private func saveConnection(_ connection: AgentMonitorConnectionSummary) {
        var updated = snapshot
        updated.connection = connection
        snapshot = updated
    }

    // MARK: - Snapshot & Delta Application

    @discardableResult
    func apply(snapshot incoming: AgentMonitorSnapshot, now: Date = Date()) -> Bool {
        if incoming.streamID == snapshot.streamID && incoming.watermark < snapshot.watermark {
            setBanner(.warning, "收到较旧的快照，已忽略并保留当前状态。")
            return false
        }

        let previousStreamID = snapshot.streamID
        let previousTaskIDs = Set(snapshot.tasks.map(\.id))
        let previousSelectedGroupHadTasks = snapshot.tasks.contains {
            $0.group == selectedGroup
        }
        let previousActionableIDs = Set(
            AgentMonitorActionableBadge.actionableTasks(
                tasks: snapshot.tasks,
                authorizations: snapshot.authorizations,
                at: now
            )
            .map(\.id)
        )

        var mergedAuthorizations = incoming.authorizations
        for index in mergedAuthorizations.indices {
            if let existing = snapshot.authorizations.first(where: { $0.id == mergedAuthorizations[index].id }) {
                mergedAuthorizations[index].isMuted = existing.isMuted
                if existing.isRevoked,
                   mergedAuthorizations[index].revokedAt == nil || mergedAuthorizations[index].revision < existing.revision {
                    mergedAuthorizations[index].revokedAt = existing.revokedAt
                    mergedAuthorizations[index].revokedReason = existing.revokedReason
                    mergedAuthorizations[index].revision = max(existing.revision, mergedAuthorizations[index].revision)
                }
            }
        }
        for existing in snapshot.authorizations
        where existing.isRevoked && !mergedAuthorizations.contains(where: { $0.id == existing.id }) {
            mergedAuthorizations.append(existing)
        }

        var mergedTasks = incoming.tasks
        for index in mergedTasks.indices {
            let authorization = mergedAuthorizations.first(where: { $0.id == mergedTasks[index].authorizationID })
            if let previous = snapshot.tasks.first(where: { $0.id == mergedTasks[index].id }) {
                if previous.resolution == .revoked {
                    mergedTasks[index].resolution = .revoked
                    mergedTasks[index].actionable = false
                } else if previous.resolution == .resolved, mergedTasks[index].resolution == .active {
                    mergedTasks[index].resolution = .resolved
                    mergedTasks[index].actionable = false
                }
            }
            if authorization?.isRevoked == true {
                mergedTasks[index].resolution = .revoked
                mergedTasks[index].actionable = false
            } else if authorization?.isValid(at: now) != true {
                // Expired or unsupported grants cannot expose pending actions.
                mergedTasks[index].actionable = false
            }
        }

        var updated = incoming
        updated.authorizations = mergedAuthorizations
        updated.tasks = mergedTasks
        updated.notifications = filteredNotifications(
            incoming.notifications,
            tasks: mergedTasks,
            authorizations: mergedAuthorizations,
            now: now
        )
        snapshot = updated
        referenceTime = now
        lastAppliedRangeID = 0
        hasAppliedDelta = false
        requiresSnapshotRebuild = false
        mutedTaskIDs.formIntersection(Set(mergedTasks.map(\.id)))

        let validActionableIDs = Set(
            AgentMonitorActionableBadge.actionableTasks(
                tasks: mergedTasks,
                authorizations: mergedAuthorizations,
                at: now
            )
            .map(\.id)
        )
        var reconciledUnread = unreadTaskIDs.intersection(validActionableIDs)
        for task in mergedTasks where !previousTaskIDs.contains(task.id) && validActionableIDs.contains(task.id) {
            reconciledUnread.insert(task.id)
        }
        for task in mergedTasks
        where validActionableIDs.contains(task.id) && !previousActionableIDs.contains(task.id) {
            reconciledUnread.insert(task.id)
        }
        unreadTaskIDs = reconciledUnread
        reconcileConfirmationAndOverlay(now: now)
        autoSelectVisibleGroupIfNeeded(
            tasks: mergedTasks,
            shouldSwitchWhenCurrentGroupEmpty: previousTaskIDs.isEmpty
                || previousStreamID != incoming.streamID
                || previousSelectedGroupHadTasks
        )
        ensureSelectionAvailable(clearUnread: false)
        return true
    }

    @discardableResult
    func apply(delta: AgentMonitorDelta, now: Date = Date()) -> Bool {
        guard delta.streamID == snapshot.streamID else {
            setBanner(.warning, "增量来自其他监控流，已忽略。")
            return false
        }
        if requiresSnapshotRebuild {
            setBanner(.warning, "需要先重建快照，当前增量不会应用。")
            return false
        }
        guard delta.watermark > snapshot.watermark else {
            return false
        }
        if hasAppliedDelta {
            if delta.rangeID <= lastAppliedRangeID {
                return false
            }
            if delta.rangeID != lastAppliedRangeID + 1 {
                requiresSnapshotRebuild = true
                setBanner(.warning, "检测到增量缺口，请重建快照；不会推测缺失状态。")
                return false
            }
        }

        let previousActionableIDs = Set(
            AgentMonitorActionableBadge.actionableTasks(
                tasks: snapshot.tasks,
                authorizations: snapshot.authorizations,
                at: now
            )
            .map(\.id)
        )
        let previousSelectedGroupHadTasks = snapshot.tasks.contains {
            $0.group == selectedGroup
        }

        var updated = snapshot
        updated.generatedAt = delta.observedAt
        updated.watermark = delta.watermark
        if let connection = delta.connection {
            updated.connection = connection
        }
        for sourceHealth in delta.sources {
            if let index = updated.sources.firstIndex(where: { $0.source == sourceHealth.source }) {
                updated.sources[index] = sourceHealth
            } else {
                updated.sources.append(sourceHealth)
            }
        }

        let revokedIDs = Set(delta.revokedAuthorizationIDs)
        for index in updated.authorizations.indices where revokedIDs.contains(updated.authorizations[index].id) {
            if updated.authorizations[index].revokedAt == nil {
                updated.authorizations[index].revokedAt = delta.observedAt
                updated.authorizations[index].revokedReason = "来源报告撤销"
                updated.authorizations[index].revision += 1
            }
        }
        let revokedAuthorizationIDs = Set(
            updated.authorizations
                .filter { $0.isRevoked }
                .map(\.id)
        )

        let resolvedIDs = Set(delta.resolvedTaskIDs)
        for index in updated.tasks.indices {
            if resolvedIDs.contains(updated.tasks[index].id) {
                updated.tasks[index].resolution = .resolved
                updated.tasks[index].actionable = false
            }
            if revokedAuthorizationIDs.contains(updated.tasks[index].authorizationID) {
                updated.tasks[index].resolution = .revoked
                updated.tasks[index].actionable = false
            }
        }

        for incomingTask in delta.upsertedTasks {
            var task = incomingTask
            if let authorization = updated.authorizations.first(where: { $0.id == task.authorizationID }) {
                if authorization.isRevoked {
                    task.resolution = .revoked
                    task.actionable = false
                } else if !authorization.isValid(at: now) {
                    task.actionable = false
                }
            } else {
                task.actionable = false
            }
            if let existingIndex = updated.tasks.firstIndex(where: { $0.id == task.id }) {
                let existing = updated.tasks[existingIndex]
                if existing.resolution == .revoked {
                    task.resolution = .revoked
                    task.actionable = false
                }
                if existing.resolution == .resolved, task.resolution == .active {
                    // A replay must never revive an already-resolved task,
                    // regardless of the incoming phase.
                    task.resolution = .resolved
                    task.actionable = false
                }
                updated.tasks[existingIndex] = task
            } else {
                updated.tasks.append(task)
            }
        }
        updated.notifications = filteredNotifications(
            updated.notifications + delta.notifications,
            tasks: updated.tasks,
            authorizations: updated.authorizations,
            now: now
        )

        let afterActionableIDs = Set(
            AgentMonitorActionableBadge.actionableTasks(
                tasks: updated.tasks,
                authorizations: updated.authorizations,
                at: now
            )
            .map(\.id)
        )
        var reconciledUnread = unreadTaskIDs.intersection(afterActionableIDs)
        for task in updated.tasks
        where afterActionableIDs.contains(task.id) && !previousActionableIDs.contains(task.id) {
            reconciledUnread.insert(task.id)
        }

        snapshot = updated
        unreadTaskIDs = reconciledUnread
        lastAppliedRangeID = delta.rangeID
        hasAppliedDelta = true
        requiresSnapshotRebuild = false
        referenceTime = now
        mutedTaskIDs.formIntersection(Set(updated.tasks.map(\.id)))
        reconcileConfirmationAndOverlay(now: now)
        autoSelectVisibleGroupIfNeeded(
            tasks: updated.tasks,
            shouldSwitchWhenCurrentGroupEmpty: previousSelectedGroupHadTasks
        )
        ensureSelectionAvailable(clearUnread: false)
        return true
    }

    // MARK: - Private Reconciliation

    private func filteredNotifications(
        _ references: [AgentMonitorNotificationReference],
        tasks: [AgentMonitorTask],
        authorizations: [AgentMonitorAuthorization],
        now: Date
    ) -> [AgentMonitorNotificationReference] {
        var result: [AgentMonitorNotificationReference] = []
        var seenDedupeKeys: Set<String> = []
        for reference in references {
            guard notificationReferenceIsCurrent(
                reference,
                tasks: tasks,
                authorizations: authorizations,
                now: now
            ) else {
                continue
            }
            guard seenDedupeKeys.insert(reference.dedupeKey).inserted else {
                continue
            }
            result.append(reference)
            if result.count >= 256 {
                break
            }
        }
        return result
    }

    private func notificationReferenceIsCurrent(
        _ reference: AgentMonitorNotificationReference,
        tasks: [AgentMonitorTask],
        authorizations: [AgentMonitorAuthorization],
        now: Date
    ) -> Bool {
        guard !reference.dedupeKey.isEmpty,
              let task = tasks.first(where: { $0.id == reference.taskID }),
              task.resolution == .active,
              let authorization = authorizations.first(where: {
                  $0.id == reference.authorizationID
              }),
              !authorization.isRevoked,
              authorization.isValid(at: now),
              authorization.runtimeRole == nil || authorization.runtimeRole == .observer,
              authorization.revision == reference.authorizationRevision,
              task.authorizationID == reference.authorizationID,
              task.authorizationRevision == reference.authorizationRevision else {
            return false
        }
        if reference.actionable {
            guard task.actionable, task.isActionableCandidate else {
                return false
            }
        }
        return true
    }

    private func autoSelectVisibleGroupIfNeeded(
        tasks: [AgentMonitorTask],
        shouldSwitchWhenCurrentGroupEmpty: Bool
    ) {
        guard shouldSwitchWhenCurrentGroupEmpty,
              !tasks.isEmpty,
              !tasks.contains(where: { $0.group == selectedGroup }),
              let fallback = [AgentMonitorTaskGroup.pending, .running, .abnormal, .ended]
                  .first(where: { group in tasks.contains { $0.group == group } }) else {
            return
        }
        selectedGroup = fallback
    }

    private func reconcileConfirmationAndOverlay(now: Date) {
        if let confirmation = pendingConfirmation {
            switch confirmation {
            case .revokeAuthorization(let id, _):
                if snapshot.authorizations.first(where: { $0.id == id })?.isRevoked != false {
                    pendingConfirmation = nil
                }
            case .disableMonitoring:
                break
            }
        }
    }

    private func selectFirstAvailableTaskInCurrentGroup(clearUnread: Bool) {
        guard selectedTaskID == nil
                || !(selectedTask.map { $0.group == selectedGroup } ?? false) else {
            return
        }
        let first = visibleTasks(for: selectedGroup).first
        selectedTaskID = first?.id
        if clearUnread, let id = selectedTaskID {
            unreadTaskIDs.remove(id)
        }
    }

    private func ensureSelectionAvailable(clearUnread: Bool) {
        if let selectedTask, selectedTask.group == selectedGroup {
            return
        }
        selectedTaskID = nil
        selectFirstAvailableTaskInCurrentGroup(clearUnread: clearUnread)
    }
}
