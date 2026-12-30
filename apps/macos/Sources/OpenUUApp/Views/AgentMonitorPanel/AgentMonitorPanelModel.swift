import Combine
import Foundation

enum AgentMonitorPanelSection: String, CaseIterable, Identifiable, Sendable {
    case tasks
    case notes
    case sources
    case authorizations
    case connection

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .tasks: return "任务"
        case .notes: return "记事本"
        case .sources: return "来源"
        case .authorizations: return "授权"
        case .connection: return "连接"
        }
    }

    var symbolName: String {
        switch self {
        case .tasks: return "list.bullet.rectangle"
        case .notes: return "note.text"
        case .sources: return "square.grid.2x2"
        case .authorizations: return "checkmark.shield"
        case .connection: return "point.3.connected.trianglepath.dotted"
        }
    }
}

struct AgentMonitorNoteSyncTargetHost: Identifiable, Equatable, Hashable, Sendable {
    let hostKey: String
    let hostDeviceID: String?
    let displayName: String
    let isConnected: Bool

    var id: String { hostDeviceID ?? hostKey }
}

struct AgentMonitorNoteDraft: Equatable, Sendable {
    var editingNoteID: String?
    var scope: AgentMonitorNoteScope
    var hostKey: String
    var hostDeviceID: String?
    var hostDisplayName: String
    var requiresHostSelection: Bool = false
    var source: AgentMonitorSource?
    var projectName: String
    var sessionName: String
    var taskID: String?
    var title: String
    var content: String
}

enum AgentMonitorPanelOverlay: Equatable, Sendable {
    case settings
    case hookConfig
    case sourceDetail(AgentMonitorSource)
}

enum AgentMonitorConfirmation: Equatable, Sendable {
    case revokeAuthorization(id: String, deviceAlias: String)
    case disableMonitoring
    case installHook(source: AgentMonitorSource)
    case uninstallHook(source: AgentMonitorSource)
    case enableRemoteApproval(deviceID: String, deviceName: String)
}

/// Consolidated per-device authorization card shown in the Authorizations tab:
/// one row per device, merging status-projection + remote-approval state, hiding
/// expired historical grants, and following the live OpenUU connection state.
struct AgentMonitorDeviceAuthorizationSummary: Identifiable, Equatable, Sendable {
    let id: String
    let deviceID: String?
    let runtimeRole: AgentMonitorRuntimeRole?
    let displayName: String
    let subtitle: String
    let primaryAuthorization: AgentMonitorAuthorization
    let approvalAuthorization: AgentMonitorAuthorization?
    let isConnected: Bool
    let isRemoteApprovalPersistedEnabled: Bool
    let isRemoteApprovalActive: Bool
    let canManageRemoteApproval: Bool
    let taskCount: Int
    let isMuted: Bool

    var effectiveScopes: [String] {
        var combined = primaryAuthorization.scopes
        if isRemoteApprovalActive, let approval = approvalAuthorization {
            for scope in approval.scopes where !combined.contains(scope) {
                combined.append(scope)
            }
        }
        return combined
    }

    var scopeSummary: String {
        effectiveScopes.isEmpty ? "未声明范围" : effectiveScopes.joined(separator: "、")
    }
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
    @Published private(set) var hostDisplayAliases: [String: String] = [:]
    @Published private(set) var connectedRemoteDeviceIDs: Set<String> = []
    @Published private(set) var remoteApprovalAuthorizedDeviceIDs: Set<String> = []
    @Published private(set) var viewedEndedTaskKeys: Set<String> = []
    @Published private(set) var handledPendingTaskKeys: Set<String> = []
    @Published private(set) var runningHostSources: [String: Set<AgentMonitorSource>] = [:]
    @Published private(set) var runningAppsByHostSource: [String: [AgentMonitorSource: AgentMonitorRunningApp]] = [:]
    @Published private(set) var selectedHostKey: String?
    @Published private(set) var selectedAgentSource: AgentMonitorSource?
    @Published private(set) var pendingApprovalGrant: AgentMonitorPendingApprovalGrant?
    @Published private(set) var approvalItems: [AgentMonitorApprovalItem] = []
    @Published private(set) var notes: [AgentMonitorNote] = []
    @Published var noteFilter: AgentMonitorNoteFilter = .all
    @Published var noteScopeFilter: AgentMonitorNoteScope? = nil
    @Published var noteSourceFilter: AgentMonitorSource? = nil
    @Published var noteSearchText: String = ""
    @Published var noteDraft: AgentMonitorNoteDraft? = nil
    @Published var observerTarget: String = ""
    @Published var observerPortText: String = "39481"
    @Published var observerPIN: String = ""
    @Published var observerSubscriptionID: String
    @Published private(set) var observerConnectionRequestedAt: Date?
    @Published private(set) var hookConfigStatuses: [AgentMonitorSource: AgentMonitorHookInstallStatus] = [:]
    @Published var leftClickOpensMenuPreference: Bool = false {
        didSet {
            guard oldValue != leftClickOpensMenuPreference else {
                return
            }
            onLeftClickPreferenceChanged?(leftClickOpensMenuPreference)
        }
    }
    @Published var allowToolDisplayTitlesPreference: Bool = AgentMonitorEntryPreferences.defaultAllowToolDisplayTitles {
        didSet {
            guard oldValue != allowToolDisplayTitlesPreference else {
                return
            }
            onTitlePreferencesChanged?(
                allowToolDisplayTitlesPreference,
                hideSessionTitlesPreference
            )
        }
    }
    @Published var hideSessionTitlesPreference: Bool = false {
        didSet {
            guard oldValue != hideSessionTitlesPreference else {
                return
            }
            onTitlePreferencesChanged?(
                allowToolDisplayTitlesPreference,
                hideSessionTitlesPreference
            )
        }
    }

    var onLeftClickPreferenceChanged: ((Bool) -> Void)?
    var onTitlePreferencesChanged: ((Bool, Bool) -> Void)?
    var onRemoteApprovalAuthorizedDeviceIDsChanged: ((Set<String>) -> Void)?
    var onDisableMonitoringRequested: (() -> Void)?
    var hookConfigStatusProvider: ((AgentMonitorSource) -> AgentMonitorHookInstallStatus)?
    var installHookHandler: ((AgentMonitorSource) -> AgentMonitorRuntimeActionResult)?
    var uninstallHookHandler: ((AgentMonitorSource) -> AgentMonitorRuntimeActionResult)?
    var revokeAuthorizationHandler: ((AgentMonitorAuthorization) -> AgentMonitorRuntimeActionResult)?
    var approvePendingSubscriptionHandler: ((AgentMonitorPendingSubscription) -> AgentMonitorRuntimeActionResult)?
    var rejectPendingSubscriptionHandler: ((AgentMonitorPendingSubscription) -> AgentMonitorRuntimeActionResult)?
    var connectObserverHandler: ((AgentMonitorObserverConnectionRequest) -> AgentMonitorRuntimeActionResult)?
    var disconnectObserverHandler: (() -> AgentMonitorRuntimeActionResult)?
    var refreshRuntimeHandler: (() -> AgentMonitorRuntimeActionResult)?
    var approveApprovalGrantHandler: (() -> AgentMonitorRuntimeActionResult)?
    var rejectApprovalGrantHandler: (() -> AgentMonitorRuntimeActionResult)?
    var requestObserverApprovalGrantHandler: ((UInt64) -> AgentMonitorRuntimeActionResult)?
    var sendApprovalDecisionHandler: ((AgentMonitorApprovalDecisionPayload) -> AgentMonitorRuntimeActionResult)?
    var openRemoteDesktopHandler: ((String, String?) -> AgentMonitorRuntimeActionResult)?
    var openRemoteAppHandler: ((String, String?, AgentMonitorSource, String, String) -> AgentMonitorRuntimeActionResult)?
    var onSystemNotificationEvents: (([AgentMonitorSystemNotificationEvent]) -> Void)?
    var onNoteSyncRequested: ((AgentMonitorNoteSyncEnvelope, String, String?) -> Bool)?

    private var noteStorageURL: URL?
    private var hasAppliedDelta = false
    private var hostAuthorizationIDs: Set<String> = []
    private var observerAuthorizationIDs: Set<String> = []
    private var establishedNotificationStreamID: String?
    private var emittedSystemNotificationKeys: Set<String> = []
    private var recentlyNotifiedApprovalTaskIDs: [String: Date] = [:]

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

    var sessionTasks: [AgentMonitorTask] {
        Self.latestTaskPerSession(from: snapshot.tasks)
    }

    var totalSessionCount: Int {
        sessionTasks.count
    }

    var actionableCount: Int {
        AgentMonitorActionableBadge.count(
            tasks: sessionTasks,
            authorizations: snapshot.authorizations,
            at: referenceTime
        )
    }

    var unreadCount: Int {
        unreadTaskIDs.count
    }

    var onlineDeviceCount: Int {
        if hostRuntimeObservation != nil || observerRuntimeObservation != nil {
            var count = controlledHostSummaries.count
            if let hostStatus = hostRuntimeObservation?.status,
               hostStatus.connected,
               hostStatus.authorized {
                count += 1
            }
            return count
        }
        let active = snapshot.authorizations.filter { $0.isValid(at: referenceTime) }
        return Set(active.map(\.deviceAlias)).count
    }

    var installedHookCount: Int {
        AgentMonitorHookConfigInstaller.supportedSources.filter {
            hookConfigStatuses[$0]?.isInstalled == true
        }.count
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

    /// Consolidated, deduplicated per-device authorization list for the UI.
    /// Shows at most one row per device, hides expired/stale historical grants,
    /// and binds active display to live OpenUU connection status when runtime
    /// observations are present.
    var deviceAuthorizations: [AgentMonitorDeviceAuthorizationSummary] {
        let hasLiveRuntime = hostRuntimeObservation != nil || observerRuntimeObservation != nil
        var statusByKey: [String: AgentMonitorAuthorization] = [:]
        var approvalByKey: [String: AgentMonitorAuthorization] = [:]
        var orderedKeys: [String] = []

        func keyFor(_ authorization: AgentMonitorAuthorization) -> String {
            switch authorization.runtimeRole {
            case .observer:
                let devID = authorization.hostDeviceID?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let token = (devID?.isEmpty == false) ? devID! : authorization.hostAlias
                return "observer|\(token)"
            case .host:
                return "host|\(authorization.deviceAlias)"
            case .none:
                return "sample|\(authorization.hostAlias)|\(authorization.deviceAlias)"
            }
        }

        for authorization in snapshot.authorizations {
            guard !authorization.isRevoked,
                  referenceTime < authorization.expiresAt else {
                continue
            }
            if hasLiveRuntime {
                switch authorization.runtimeRole {
                case .observer:
                    guard isObserverAuthorizationConnected(authorization) else {
                        continue
                    }
                case .host:
                    guard isHostAuthorizationConnected(authorization) else {
                        continue
                    }
                case .none:
                    break
                }
            }

            let key = keyFor(authorization)
            if !orderedKeys.contains(key) {
                orderedKeys.append(key)
            }
            switch authorization.purpose {
            case .statusProjection:
                if let existing = statusByKey[key] {
                    if authorization.revision > existing.revision
                        || (authorization.revision == existing.revision
                            && authorization.issuedAt > existing.issuedAt) {
                        statusByKey[key] = authorization
                    }
                } else {
                    statusByKey[key] = authorization
                }
            case .nativeAction:
                if let existing = approvalByKey[key] {
                    if authorization.revision > existing.revision
                        || (authorization.revision == existing.revision
                            && authorization.issuedAt > existing.issuedAt) {
                        approvalByKey[key] = authorization
                    }
                } else {
                    approvalByKey[key] = authorization
                }
            }
        }

        var summaries: [AgentMonitorDeviceAuthorizationSummary] = []
        summaries.reserveCapacity(orderedKeys.count)
        for key in orderedKeys {
            guard let primary = statusByKey[key] ?? approvalByKey[key] else {
                continue
            }
            let approval = approvalByKey[key]
            let isObserver = primary.runtimeRole == .observer
            let deviceID = isObserver
                ? primary.hostDeviceID?.trimmingCharacters(in: .whitespacesAndNewlines)
                : nil
            let cleanDeviceID = (deviceID?.isEmpty == false) ? deviceID : nil
            let displayName: String
            let subtitle: String
            switch primary.runtimeRole {
            case .observer:
                displayName = displayHostName(forHostAlias: primary.hostAlias)
                subtitle = "被控主机 · 跟随 OpenUU 连接"
            case .host:
                displayName = primary.deviceAlias
                subtitle = "远端观察端 · 跟随 OpenUU 连接"
            case .none:
                displayName = primary.deviceAlias
                subtitle = "\(primary.hostAlias) · \(primary.direction.displayName)"
            }

            let connected: Bool
            if hasLiveRuntime {
                connected = isObserver
                    ? isObserverAuthorizationConnected(primary)
                    : isHostAuthorizationConnected(primary)
            } else {
                connected = primary.isValid(at: referenceTime)
            }

            let persistedEnabled = cleanDeviceID.map {
                isRemoteApprovalEnabled(for: $0)
            } ?? false
            let approvalActive = isObserver
                && connected
                && persistedEnabled
                && approval != nil
                && (observerRuntimeObservation?.status.connected == true)
                && (observerRuntimeObservation?.status.logicalOpen == true)
                && (observerRuntimeObservation?.status.authorized == true)
            let canManageApproval = isObserver && cleanDeviceID != nil && connected

            summaries.append(
                AgentMonitorDeviceAuthorizationSummary(
                    id: key,
                    deviceID: cleanDeviceID,
                    runtimeRole: primary.runtimeRole,
                    displayName: displayName,
                    subtitle: subtitle,
                    primaryAuthorization: primary,
                    approvalAuthorization: approval,
                    isConnected: connected,
                    isRemoteApprovalPersistedEnabled: persistedEnabled,
                    isRemoteApprovalActive: approvalActive,
                    canManageRemoteApproval: canManageApproval,
                    taskCount: taskCount(forAuthorization: primary.id),
                    isMuted: primary.isMuted
                )
            )
        }
        return summaries
    }

    private func isObserverAuthorizationConnected(
        _ authorization: AgentMonitorAuthorization
    ) -> Bool {
        let devID = authorization.hostDeviceID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let devID, !devID.isEmpty {
            if connectedRemoteDeviceIDs.contains(devID) {
                return true
            }
            if let status = observerRuntimeObservation?.status,
               status.connected {
                if let peerID = status.peerDeviceID?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                    !peerID.isEmpty {
                    return peerID == devID
                }
                if let activeGrantID = status.grantID, !activeGrantID.isEmpty {
                    return authorization.id == activeGrantID
                        || (authorization.purpose == .nativeAction
                            && snapshot.authorizations.contains {
                                $0.id == activeGrantID && $0.hostDeviceID == devID
                            })
                }
                return true
            }
            // When connectedRemoteDeviceIDs is populated or observer is explicitly
            // disconnected, stale offline grants must not appear as active.
            if observerRuntimeObservation != nil || !connectedRemoteDeviceIDs.isEmpty {
                return false
            }
            return true
        }
        if let status = observerRuntimeObservation?.status {
            return status.connected
        }
        return true
    }

    private func isHostAuthorizationConnected(
        _ authorization: AgentMonitorAuthorization
    ) -> Bool {
        guard let status = hostRuntimeObservation?.status else {
            return true
        }
        guard status.connected else {
            return false
        }
        if let peerID = status.peerDeviceID?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !peerID.isEmpty {
            return authorization.deviceAlias == AgentMonitorRuntimeAlias.device(peerID)
        }
        if let activeGrantID = status.grantID, !activeGrantID.isEmpty {
            return authorization.id == activeGrantID
        }
        return true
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
        let scopedTasks: [AgentMonitorTask]
        if let hostKey = selectedHostKey,
           let source = selectedAgentSource {
            scopedTasks = sessionTasks.filter {
                $0.hostAlias == hostKey && $0.source == source
            }
        } else {
            scopedTasks = sessionTasks
        }
        var counts: [AgentMonitorTaskGroup: Int] = [:]
        for group in AgentMonitorTaskGroup.allCases {
            counts[group] = 0
        }
        for task in scopedTasks {
            counts[task.group, default: 0] += 1
        }
        counts[.all] = scopedTasks.count
        return counts
    }

    func count(for group: AgentMonitorTaskGroup) -> Int {
        groupCounts[group] ?? 0
    }

    func visibleTasks(for group: AgentMonitorTaskGroup) -> [AgentMonitorTask] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = sessionTasks.filter { task in
            guard group.includes(task.group) else {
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
                task.displayProjectName,
                task.displayTaskName,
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
            taskSortPrecedes(lhs, rhs, group: group)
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

    // MARK: - Controlled Host → Coding Agent → Task Hierarchy

    var hasActiveTaskFilters: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || sourceFilter != nil
            || unreadOnly
    }

    /// Controlled hosts (authorized Observer hosts + hosts with active task
    /// projections) with their currently started Coding Agents and highlight
    /// counts. `filtered` applies the search/source/unread filters used by the
    /// Tasks tab; the Sources tab uses the unfiltered view.
    func hostSummaries(filtered: Bool) -> [AgentMonitorHostSummary] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tasks = sessionTasks.filter { task in
            if filtered {
                return taskMatchesCurrentFilters(task, query: query)
            }
            return task.resolution == .active
        }
        var authorizedHostKeys = Set<String>()
        var authorizedHostDeviceIDs: [String: String] = [:]
        var authorizedIssuedAtByHostKey: [String: Date] = [:]
        for authorization in snapshot.authorizations {
            guard authorization.runtimeRole == .observer,
                  authorization.isValid(at: referenceTime),
                  !authorization.hostAlias.isEmpty,
                  isObserverAuthorizationConnected(authorization) else {
                continue
            }
            authorizedHostKeys.insert(authorization.hostAlias)
            guard let deviceID = authorization.hostDeviceID?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !deviceID.isEmpty else {
                continue
            }
            if let existing = authorizedIssuedAtByHostKey[authorization.hostAlias],
               existing >= authorization.issuedAt {
                continue
            }
            authorizedHostDeviceIDs[authorization.hostAlias] = deviceID
            authorizedIssuedAtByHostKey[authorization.hostAlias] = authorization.issuedAt
        }
        var hostKeys = authorizedHostKeys
        hostKeys.formUnion(runningHostSources.keys)
        for task in tasks where !task.hostAlias.isEmpty {
            hostKeys.insert(task.hostAlias)
        }

        var summaries: [AgentMonitorHostSummary] = []
        summaries.reserveCapacity(hostKeys.count)
        for hostKey in hostKeys {
            let hostTasks = tasks.filter { $0.hostAlias == hostKey }
            let displayName = displayHostName(forHostAlias: hostKey)
            var agents: [AgentMonitorAgentSummary] = []
            var includedTasks: [AgentMonitorTask] = []
            let runningSources = startedSources(hostKey: hostKey, now: referenceTime)
            for source in AgentMonitorSource.allCases where runningSources.contains(source) {
                let sourceTasks = hostTasks.filter { $0.source == source }
                if filtered && hasActiveTaskFilters && sourceTasks.isEmpty {
                    continue
                }
                includedTasks.append(contentsOf: sourceTasks)
                let agentHighlights = highlightCounts(for: sourceTasks)
                let activeTierUpdatedAt = activeStatusLatestUpdatedAt(
                    for: sourceTasks,
                    highlights: agentHighlights
                )
                agents.append(
                    AgentMonitorAgentSummary(
                        hostKey: hostKey,
                        hostDisplayName: displayName,
                        source: source,
                        taskCount: sourceTasks.count,
                        highlights: agentHighlights,
                        latestUpdatedAt: activeTierUpdatedAt
                    )
                )
            }
            agents.sort { lhs, rhs in
                let lhsPriority = Self.highlightPriority(lhs.highlights)
                let rhsPriority = Self.highlightPriority(rhs.highlights)
                if lhsPriority != rhsPriority {
                    return lhsPriority < rhsPriority
                }
                // Within active tiers (待处理 / 运行中 / 未消亮点已结束), sort by newest active task.
                // Within tier 3 (已消亮点无其他进行中任务 & 无任务), treat identically as 无任务状态.
                if lhsPriority < 3, lhs.latestUpdatedAt != rhs.latestUpdatedAt {
                    return lhs.latestUpdatedAt > rhs.latestUpdatedAt
                }
                let nameOrder = lhs.displayName.localizedStandardCompare(rhs.displayName)
                if nameOrder != .orderedSame {
                    return nameOrder == .orderedAscending
                }
                return lhs.source.rawValue < rhs.source.rawValue
            }
            if filtered && hasActiveTaskFilters && agents.isEmpty {
                let hostNameMatches = !query.isEmpty
                    && (displayName.lowercased().contains(query)
                        || hostKey.lowercased().contains(query))
                guard hostNameMatches else {
                    continue
                }
            }
            let totals = agents.reduce(AgentMonitorHighlightCounts()) { $0 + $1.highlights }
            summaries.append(
                AgentMonitorHostSummary(
                    hostKey: hostKey,
                    hostDeviceID: authorizedHostDeviceIDs[hostKey],
                    displayName: displayName,
                    agents: agents,
                    highlights: totals,
                    latestUpdatedAt: includedTasks.map(\.updatedAt).max(),
                    isAuthorized: authorizedHostKeys.contains(hostKey)
                )
            )
        }
        summaries.sort { lhs, rhs in
            let lhsPriority = Self.highlightPriority(lhs.highlights)
            let rhsPriority = Self.highlightPriority(rhs.highlights)
            if lhsPriority != rhsPriority {
                return lhsPriority < rhsPriority
            }
            let lhsLatest = lhs.latestUpdatedAt ?? .distantPast
            let rhsLatest = rhs.latestUpdatedAt ?? .distantPast
            if lhsLatest != rhsLatest {
                return lhsLatest > rhsLatest
            }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
        return summaries
    }

    func updateRunningApps(
        deviceID: String,
        apps: [AgentMonitorRunningApp]
    ) {
        let trimmed = deviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }
        updateRunningApps(
            hostKey: AgentMonitorRuntimeAlias.host(trimmed),
            apps: apps
        )
    }

    func updateRunningApps(
        hostKey: String,
        apps: [AgentMonitorRunningApp]
    ) {
        var nextApps: [AgentMonitorSource: AgentMonitorRunningApp] = [:]
        for source in AgentMonitorSource.allCases {
            if let app = AgentMonitorRunningAppClassifier.preferredApp(
                for: source,
                among: apps
            ) {
                nextApps[source] = app
            }
        }
        let sources = Set(nextApps.keys)
        guard runningHostSources[hostKey] != sources
            || runningAppsByHostSource[hostKey] != nextApps else {
            return
        }
        if sources.isEmpty {
            runningHostSources.removeValue(forKey: hostKey)
            runningAppsByHostSource.removeValue(forKey: hostKey)
        } else {
            runningHostSources[hostKey] = sources
            runningAppsByHostSource[hostKey] = nextApps
        }
        reconcileHierarchyNavigation(tasks: snapshot.tasks)
    }

    func clearRunningApps(deviceID: String) {
        let trimmed = deviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }
        let hostKey = AgentMonitorRuntimeAlias.host(trimmed)
        let removedSources = runningHostSources.removeValue(forKey: hostKey) != nil
        let removedApps = runningAppsByHostSource.removeValue(forKey: hostKey) != nil
        guard removedSources || removedApps else {
            return
        }
        reconcileHierarchyNavigation(tasks: snapshot.tasks)
    }

    func runningApp(
        hostKey: String,
        source: AgentMonitorSource
    ) -> AgentMonitorRunningApp? {
        runningAppsByHostSource[hostKey]?[source]
    }

    func runningApp(
        for source: AgentMonitorSource,
        preferredHostKey: String? = nil
    ) -> AgentMonitorRunningApp? {
        if let preferredHostKey,
           let direct = runningAppsByHostSource[preferredHostKey]?[source] {
            if let icon = direct.iconPNGBase64,
               !icon.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return direct
            }
            if let withIcon = runningAppsByHostSource.values
                .compactMap({ $0[source] })
                .first(where: {
                    if let icon = $0.iconPNGBase64 {
                        return !icon.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    }
                    return false
                }) {
                return withIcon
            }
            return direct
        }
        if let withIcon = runningAppsByHostSource.values
            .compactMap({ $0[source] })
            .first(where: {
                if let icon = $0.iconPNGBase64 {
                    return !icon.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                return false
            }) {
            return withIcon
        }
        return runningAppsByHostSource.values.compactMap({ $0[source] }).first
    }

    /// CLI-only tools are considered started when they have an active session
    /// in the recent 10–15 minute window (we use 15 minutes). GUI sources are
    /// still driven by the remote OpenUU running-app list.
    func recentActiveSessionSources(
        hostKey: String,
        now: Date = Date()
    ) -> Set<AgentMonitorSource> {
        let window: TimeInterval = 15 * 60
        var result = Set<AgentMonitorSource>()
        for task in snapshot.tasks where task.hostAlias == hostKey
            && task.source.isCLIOnly
            && task.resolution == .active {
            let activePhase: Bool
            switch task.phase {
            case .loaded, .running, .waitingApproval, .waitingInput, .background:
                activePhase = true
            default:
                activePhase = false
            }
            guard activePhase else {
                continue
            }
            let progressAge = now.timeIntervalSince(task.lastProgressAt)
            if progressAge >= -60, progressAge <= window {
                result.insert(task.source)
            }
        }
        return result
    }

    func startedSources(
        hostKey: String,
        now: Date = Date()
    ) -> Set<AgentMonitorSource> {
        var sources = runningHostSources[hostKey] ?? []
        sources.formUnion(recentActiveSessionSources(hostKey: hostKey, now: now))
        return sources
    }

    func startedSourceList(hostKey: String) -> [AgentMonitorSource] {
        let started = startedSources(hostKey: hostKey, now: referenceTime)
        return AgentMonitorSource.allCases.filter { started.contains($0) }
    }

    func runningApp(
        for agent: AgentMonitorAgentSummary,
        host: AgentMonitorHostSummary
    ) -> AgentMonitorRunningApp? {
        runningApp(hostKey: host.hostKey, source: agent.source)
    }

    var controlledHostSummaries: [AgentMonitorHostSummary] {
        hostSummaries(filtered: false)
    }

    var filteredHostSummaries: [AgentMonitorHostSummary] {
        hostSummaries(filtered: true)
    }

    func agentSummary(
        hostKey: String,
        source: AgentMonitorSource
    ) -> AgentMonitorAgentSummary? {
        hostSummaries(filtered: false)
            .first(where: { $0.hostKey == hostKey })?
            .agents
            .first(where: { $0.source == source })
    }

    func displayHostName(forHostAlias alias: String) -> String {
        if let mapping = snapshot.authorizations.first(where: {
            $0.runtimeRole == .observer && $0.hostAlias == alias
        }),
            let deviceID = mapping.hostDeviceID,
            let mapped = hostDisplayAliases[deviceID],
            !mapped.isEmpty {
            return mapped
        }
        if let mapped = hostDisplayAliases[alias], !mapped.isEmpty {
            return mapped
        }
        return alias
    }

    func registerHostDisplayAlias(deviceID: String, alias: String) {
        let trimmedID = deviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            return
        }
        let normalized = alias
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard !normalized.isEmpty,
              normalized.count <= 80 else {
            return
        }
        guard hostDisplayAliases[trimmedID] != normalized else {
            return
        }
        hostDisplayAliases[trimmedID] = normalized
    }

    func setConnectedRemoteDeviceIDs(_ deviceIDs: Set<String>) {
        let normalized = Set(
            deviceIDs
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        guard connectedRemoteDeviceIDs != normalized else {
            return
        }
        connectedRemoteDeviceIDs = normalized
        reconcileHierarchyNavigation(tasks: snapshot.tasks)
    }

    func setRemoteApprovalAuthorizedDeviceIDs(
        _ deviceIDs: Set<String>,
        notify: Bool = false
    ) {
        let normalized = Set(
            deviceIDs
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        guard remoteApprovalAuthorizedDeviceIDs != normalized else {
            return
        }
        remoteApprovalAuthorizedDeviceIDs = normalized
        if notify {
            onRemoteApprovalAuthorizedDeviceIDsChanged?(normalized)
        }
    }

    func isRemoteApprovalEnabled(for deviceID: String?) -> Bool {
        guard let trimmed = deviceID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return false
        }
        return remoteApprovalAuthorizedDeviceIDs.contains(trimmed)
    }

    func requestEnableRemoteApproval(deviceID: String, deviceName: String) {
        let trimmedID = deviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isScreenLocked, !trimmedID.isEmpty else {
            return
        }
        let cleanName = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingConfirmation = .enableRemoteApproval(
            deviceID: trimmedID,
            deviceName: cleanName.isEmpty ? AgentMonitorRuntimeAlias.host(trimmedID) : cleanName
        )
    }

    func disableRemoteApproval(for deviceID: String) {
        let trimmedID = deviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            return
        }
        var updated = remoteApprovalAuthorizedDeviceIDs
        let removed = updated.remove(trimmedID) != nil
        if removed {
            setRemoteApprovalAuthorizedDeviceIDs(updated, notify: true)
        }
        approvalItems.removeAll()
        let hostName = displayHostName(
            forHostAlias: AgentMonitorRuntimeAlias.host(trimmedID)
        )
        setBanner(.info, "已关闭“\(hostName)”的远程审批授权；后续连接需重新确认开启。")
    }

    func hierarchyTasks(
        hostKey: String,
        source: AgentMonitorSource,
        group: AgentMonitorTaskGroup? = nil
    ) -> [AgentMonitorTask] {
        let targetGroup = group ?? selectedGroup
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = sessionTasks.filter { task in
            guard task.hostAlias == hostKey,
                  task.source == source,
                  taskMatchesCurrentFilters(task, query: query),
                  targetGroup.includes(task.group) else {
                return false
            }
            return true
        }
        return filtered.sorted { lhs, rhs in
            taskSortPrecedes(lhs, rhs, group: targetGroup)
        }
    }

    private func taskSortPrecedes(
        _ lhs: AgentMonitorTask,
        _ rhs: AgentMonitorTask,
        group: AgentMonitorTaskGroup
    ) -> Bool {
        if group == .pending || group == .all {
            let lhsWaitingApproval = lhs.phase == .waitingApproval
            let rhsWaitingApproval = rhs.phase == .waitingApproval
            if lhsWaitingApproval != rhsWaitingApproval {
                return lhsWaitingApproval
            }
        }
        if lhs.updatedAt != rhs.updatedAt {
            return lhs.updatedAt > rhs.updatedAt
        }
        return lhs.id < rhs.id
    }

    func openHost(_ hostKey: String) {
        guard controlledHostSummaries.contains(where: { $0.hostKey == hostKey }) else {
            return
        }
        selectedHostKey = hostKey
        selectedAgentSource = nil
        selectedTaskID = nil
    }

    func openAgent(hostKey: String, source: AgentMonitorSource) {
        guard let host = controlledHostSummaries.first(where: { $0.hostKey == hostKey }),
              host.agents.contains(where: { $0.source == source }) else {
            return
        }
        selectedHostKey = hostKey
        selectedAgentSource = source
        selectedTaskID = nil
        selectPreferredGroupForSelectedAgent()
    }

    @discardableResult
    func openRemoteDesktop(
        for host: AgentMonitorHostSummary
    ) -> AgentMonitorRuntimeActionResult {
        guard let currentHost = controlledHostSummaries.first(where: {
            $0.hostKey == host.hostKey
        }) else {
            let message = "该被控端当前不在主机列表中，未执行整台桌面连接。"
            setBanner(.error, message)
            return .failure(message)
        }
        guard let handler = openRemoteDesktopHandler else {
            let message = "OpenUU 远控尚未就绪，无法连接整台桌面。"
            setBanner(.error, message)
            return .failure(message)
        }
        let result = handler(currentHost.hostKey, currentHost.hostDeviceID)
        if result.succeeded {
            setBanner(.info, result.message)
        } else {
            setBanner(.error, result.message)
        }
        return result
    }

    @discardableResult
    func openRemoteApp(
        for agent: AgentMonitorAgentSummary,
        host: AgentMonitorHostSummary
    ) -> AgentMonitorRuntimeActionResult {
        guard let currentHost = controlledHostSummaries.first(where: {
            $0.hostKey == host.hostKey
        }) else {
            let message = "该被控端当前不在主机列表中，未执行应用打开。"
            setBanner(.error, message)
            return .failure(message)
        }
        guard let app = runningApp(
            hostKey: currentHost.hostKey,
            source: agent.source
        ) else {
            let message = "\(agent.displayName) 当前没有在远端运行的应用。"
            setBanner(.error, message)
            return .failure(message)
        }
        guard let handler = openRemoteAppHandler else {
            let message = "OpenUU 远控尚未就绪，无法打开远端应用。"
            setBanner(.error, message)
            return .failure(message)
        }
        let result = handler(
            currentHost.hostKey,
            currentHost.hostDeviceID,
            agent.source,
            app.bundleID,
            app.name
        )
        if result.succeeded {
            setBanner(.info, result.message)
        } else {
            setBanner(.error, result.message)
        }
        return result
    }

    func navigateToControlledHosts() {
        selectedHostKey = nil
        selectedAgentSource = nil
        selectedTaskID = nil
    }

    func navigateToHostAgents() {
        selectedAgentSource = nil
        selectedTaskID = nil
    }

    func hasUnseenEndedHighlight(_ task: AgentMonitorTask) -> Bool {
        task.resolution == .active
            && task.group == .ended
            && !viewedEndedTaskKeys.contains(endedHighlightKey(for: task))
    }

    func hasPendingHighlight(_ task: AgentMonitorTask) -> Bool {
        guard task.resolution == .active else {
            return false
        }
        if approvalItems(for: task).contains(where: { $0.isActionable(at: referenceTime) }) {
            return true
        }
        return task.group == .pending
            && !handledPendingTaskKeys.contains(pendingHighlightKey(for: task))
    }

    func highlights(for task: AgentMonitorTask) -> [AgentMonitorTaskHighlight] {
        guard task.resolution == .active else {
            return []
        }
        if hasPendingHighlight(task) {
            return [.pending]
        }
        if task.group == .running {
            return [.running]
        }
        if hasUnseenEndedHighlight(task) {
            return [.ended]
        }
        return []
    }

    func highlightCounts(for tasks: [AgentMonitorTask]) -> AgentMonitorHighlightCounts {
        let deduplicated = Self.latestTaskPerSession(from: tasks)
        var counts = AgentMonitorHighlightCounts()
        for task in deduplicated where task.resolution == .active {
            if hasPendingHighlight(task) {
                counts.pending += 1
            } else if task.group == .running {
                counts.running += 1
            } else if hasUnseenEndedHighlight(task) {
                counts.ended += 1
            }
        }
        return counts
    }

    static func latestTaskPerSession(
        from tasks: [AgentMonitorTask]
    ) -> [AgentMonitorTask] {
        var order: [String] = []
        var bestBySession: [String: AgentMonitorTask] = [:]
        order.reserveCapacity(tasks.count)
        bestBySession.reserveCapacity(tasks.count)

        for task in tasks {
            let key: String
            if task.sessionAlias.isEmpty {
                key = task.id
            } else {
                key = "\(task.hostAlias)|\(task.source.rawValue)|\(task.sessionAlias)"
            }
            if let existing = bestBySession[key] {
                if isMoreRecentSessionRepresentative(task, than: existing) {
                    bestBySession[key] = task
                }
            } else {
                order.append(key)
                bestBySession[key] = task
            }
        }
        return order.compactMap { bestBySession[$0] }
    }

    private static func isMoreRecentSessionRepresentative(
        _ candidate: AgentMonitorTask,
        than existing: AgentMonitorTask
    ) -> Bool {
        if candidate.resolution != existing.resolution {
            return candidate.resolution == .active
        }
        if candidate.updatedAt != existing.updatedAt {
            return candidate.updatedAt > existing.updatedAt
        }
        let candidateRank = sessionPhasePrecedence(candidate.group)
        let existingRank = sessionPhasePrecedence(existing.group)
        if candidateRank != existingRank {
            return candidateRank < existingRank
        }
        let candidateMaxTurn = candidate.turns.map(\.number).max() ?? 0
        let existingMaxTurn = existing.turns.map(\.number).max() ?? 0
        if candidateMaxTurn != existingMaxTurn {
            return candidateMaxTurn > existingMaxTurn
        }
        return candidate.id < existing.id
    }

    private static func sessionPhasePrecedence(_ group: AgentMonitorTaskGroup) -> Int {
        switch group {
        case .pending: return 0
        case .running: return 1
        case .abnormal: return 2
        case .ended: return 3
        case .all: return 4
        }
    }

    /// Marks a pending task as handled (for example after a remote approval
    /// decision was applied) so its yellow highlight clears immediately.
    func markPendingTaskHandled(
        _ taskID: String,
        matchingTurnID turnID: String? = nil
    ) {
        for task in snapshot.tasks where task.group == .pending {
            let matchesID = task.id == taskID
            let matchesTurn = turnID.map { expected in
                task.turns.contains(where: { $0.id == expected })
            } ?? false
            if matchesID || matchesTurn {
                handledPendingTaskKeys.insert(pendingHighlightKey(for: task))
            }
        }
    }

    private func taskMatchesCurrentFilters(
        _ task: AgentMonitorTask,
        query: String
    ) -> Bool {
        guard task.resolution == .active else {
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
        let hostName = displayHostName(forHostAlias: task.hostAlias)
        let searchable = [
            task.displayProjectName,
            task.displayTaskName,
            task.projectAlias,
            task.sessionAlias,
            hostName,
            task.hostAlias,
            task.source.displayName,
            task.phase.displayName,
            task.confidence.displayName,
            task.waitReason?.displayName ?? "",
            task.resolution.displayName,
        ]
        return searchable.contains { $0.lowercased().contains(query) }
    }

    private func endedHighlightKey(for task: AgentMonitorTask) -> String {
        let updatedMS = Int64((task.updatedAt.timeIntervalSince1970 * 1_000).rounded())
        return "\(task.id)|\(updatedMS)|\(task.phase.rawValue)"
    }

    private func pendingHighlightKey(for task: AgentMonitorTask) -> String {
        endedHighlightKey(for: task)
    }

    private func activeStatusLatestUpdatedAt(
        for tasks: [AgentMonitorTask],
        highlights: AgentMonitorHighlightCounts
    ) -> Date {
        if highlights.pending > 0 {
            return tasks
                .filter { hasPendingHighlight($0) }
                .map(\.updatedAt)
                .max() ?? .distantPast
        }
        if highlights.running > 0 {
            return tasks
                .filter { $0.resolution == .active && $0.group == .running }
                .map(\.updatedAt)
                .max() ?? .distantPast
        }
        if highlights.ended > 0 {
            return tasks
                .filter { hasUnseenEndedHighlight($0) }
                .map(\.updatedAt)
                .max() ?? .distantPast
        }
        return .distantPast
    }

    private func recordTaskViewed(_ task: AgentMonitorTask) {
        if hasUnseenEndedHighlight(task) {
            viewedEndedTaskKeys.insert(endedHighlightKey(for: task))
        }
        // In the 2-level Project -> Session hierarchy, viewing a session clears
        // ended highlights for all completed turns belonging to that session.
        for peer in snapshot.tasks
        where peer.hostAlias == task.hostAlias
            && peer.source == task.source
            && peer.sessionAlias == task.sessionAlias
            && hasUnseenEndedHighlight(peer) {
            viewedEndedTaskKeys.insert(endedHighlightKey(for: peer))
        }
    }

    func sessionTurns(for task: AgentMonitorTask) -> [AgentMonitorTurn] {
        var byID: [String: AgentMonitorTurn] = [:]
        var orderedIDs: [String] = []
        let relatedTasks = snapshot.tasks.filter {
            $0.hostAlias == task.hostAlias
                && $0.source == task.source
                && $0.sessionAlias == task.sessionAlias
        }
        let allTasks = relatedTasks.isEmpty ? [task] : relatedTasks
        for item in allTasks {
            for turn in item.turns {
                if let existing = byID[turn.id] {
                    let resolvedWaitReason: AgentMonitorWaitReason? = turn.phase.isWaitingForAction
                        ? (turn.waitReason ?? existing.waitReason)
                        : turn.waitReason
                    byID[turn.id] = AgentMonitorTurn(
                        id: turn.id,
                        number: max(existing.number, turn.number),
                        phase: turn.phase,
                        waitReason: resolvedWaitReason,
                        startedAt: min(existing.startedAt, turn.startedAt),
                        endedAt: turn.endedAt ?? existing.endedAt,
                        confidence: turn.confidence
                    )
                } else {
                    byID[turn.id] = turn
                    orderedIDs.append(turn.id)
                }
            }
        }
        let latestTask = allTasks.max(by: { $0.updatedAt < $1.updatedAt }) ?? task
        return Self.reconcileSupersededTurns(
            orderedIDs.compactMap { byID[$0] },
            currentTaskPhase: latestTask.phase,
            currentTaskUpdatedAt: latestTask.updatedAt
        )
    }

    private func reconcileHighlightTracking(tasks: [AgentMonitorTask]) {
        let endedKeys = Set(
            tasks
                .filter { $0.resolution == .active && $0.group == .ended }
                .map(endedHighlightKey)
        )
        viewedEndedTaskKeys.formIntersection(endedKeys)
        let pendingKeys = Set(
            tasks
                .filter { $0.resolution == .active && $0.group == .pending }
                .map(pendingHighlightKey)
        )
        handledPendingTaskKeys.formIntersection(pendingKeys)
    }

    private func reconcileHierarchyNavigation(tasks: [AgentMonitorTask]) {
        guard let hostKey = selectedHostKey else {
            return
        }
        let authorizedHostKeys = Set(
            snapshot.authorizations.compactMap { authorization -> String? in
                guard authorization.runtimeRole == .observer,
                      authorization.isValid(at: referenceTime),
                      !authorization.hostAlias.isEmpty,
                      isObserverAuthorizationConnected(authorization) else {
                    return nil
                }
                return authorization.hostAlias
            }
        )
        let taskHostKeys = Set(
            tasks
                .filter { $0.resolution == .active }
                .map(\.hostAlias)
        )
        let runningHostKeys = Set(runningHostSources.keys)
        if !authorizedHostKeys
            .union(taskHostKeys)
            .union(runningHostKeys)
            .contains(hostKey) {
            navigateToControlledHosts()
            return
        }
        guard let source = selectedAgentSource else {
            return
        }
        let agentStillPresent = startedSources(hostKey: hostKey, now: referenceTime).contains(source)
        if !agentStillPresent {
            selectedAgentSource = nil
            selectedTaskID = nil
        }
    }

    private func selectPreferredGroupForSelectedAgent() {
        guard let hostKey = selectedHostKey,
              let source = selectedAgentSource else {
            return
        }
        let agentTasks = sessionTasks.filter {
            $0.resolution == .active
                && $0.hostAlias == hostKey
                && $0.source == source
        }
        if agentTasks.contains(where: { selectedGroup.includes($0.group) }) {
            return
        }
        if let fallback = [AgentMonitorTaskGroup.pending, .running, .abnormal, .ended]
            .first(where: { group in agentTasks.contains { $0.group == group } }) {
            selectedGroup = fallback
        }
    }

    private static func highlightPriority(
        _ counts: AgentMonitorHighlightCounts
    ) -> Int {
        if counts.pending > 0 {
            return 0
        }
        if counts.running > 0 {
            return 1
        }
        if counts.ended > 0 {
            return 2
        }
        return 3
    }

    func taskCount(forAuthorization authorizationID: String) -> Int {
        sessionTasks.filter { $0.authorizationID == authorizationID && $0.resolution == .active }.count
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

    // MARK: - Approval Grant & Remote Approval Items

    var activeApprovalGrant: AgentMonitorAuthorization? {
        if let status = observerRuntimeObservation?.status {
            guard status.connected, status.logicalOpen, status.authorized else {
                return nil
            }
            let peerID = status.peerDeviceID?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return snapshot.authorizations.first { authorization in
                guard authorization.purpose == .nativeAction
                    && authorization.direction == .observerToHost
                    && authorization.runtimeRole == .observer
                    && authorization.revokedAt == nil
                    && referenceTime < authorization.expiresAt
                    && authorization.scopes.contains("approval.read")
                    && authorization.scopes.contains("approval.decide") else {
                    return false
                }
                if let peerID, !peerID.isEmpty {
                    guard authorization.hostDeviceID == peerID else {
                        return false
                    }
                    return isRemoteApprovalEnabled(for: peerID)
                }
                if let hostID = authorization.hostDeviceID, !hostID.isEmpty {
                    return isRemoteApprovalEnabled(for: hostID)
                }
                return true
            }
        }
        return snapshot.authorizations.first { authorization in
            authorization.purpose == .nativeAction
                && authorization.direction == .observerToHost
                && authorization.runtimeRole == .observer
                && authorization.revokedAt == nil
                && referenceTime < authorization.expiresAt
                && authorization.scopes.contains("approval.read")
                && authorization.scopes.contains("approval.decide")
        }
    }

    var hasActiveApprovalGrant: Bool {
        activeApprovalGrant != nil
    }

    var canRequestObserverApprovalGrant: Bool {
        guard let status = observerRuntimeObservation?.status,
              status.connected,
              status.logicalOpen,
              status.authorized,
              !hasActiveApprovalGrant,
              let features = status.negotiatedFeatures else {
            return false
        }
        return (features & (1 << 7)) != 0
    }

    var actionableApprovalItems: [AgentMonitorApprovalItem] {
        approvalItems.filter { $0.isActionable(at: referenceTime) }
    }

    var pendingApprovalGrantIsActive: Bool {
        pendingApprovalGrant?.isActive(at: referenceTime) ?? false
    }

    @discardableResult
    func applyHostPendingApprovalGrantJSON(
        _ json: String?,
        now: Date = Date()
    ) -> Bool {
        let decoded: AgentMonitorPendingApprovalGrant?
        if let json,
           let data = json.data(using: .utf8),
           json.utf8.count <= 16 * 1024 {
            decoded = try? JSONDecoder().decode(
                AgentMonitorPendingApprovalGrant.self,
                from: data
            )
        } else {
            decoded = nil
        }
        let next = decoded.flatMap { $0.isActive(at: now) ? $0 : nil }
        guard next != pendingApprovalGrant else {
            return false
        }
        let wasPending = pendingApprovalGrant != nil
        pendingApprovalGrant = next
        referenceTime = max(referenceTime, now)
        if next != nil, !wasPending {
            setBanner(
                .info,
                "观察端请求远程审批授权（仅审批内容，最长 4 分钟）；请在“授权”中批准或拒绝。"
            )
        }
        return true
    }

    @discardableResult
    func approvePendingApprovalGrant() -> Bool {
        guard let pending = pendingApprovalGrant,
              pending.isActive(at: referenceTime) else {
            setBanner(.error, "审批授权请求已失效，未执行批准。")
            return false
        }
        guard let approveApprovalGrantHandler else {
            setBanner(.error, "Agent 运行时尚未就绪，未执行批准。")
            return false
        }
        let result = approveApprovalGrantHandler()
        if result.succeeded {
            pendingApprovalGrant = nil
            setBanner(.info, result.message)
        } else {
            setBanner(.error, result.message)
        }
        return result.succeeded
    }

    @discardableResult
    func rejectPendingApprovalGrant() -> Bool {
        guard pendingApprovalGrant != nil else {
            setBanner(.error, "没有待处理的审批授权请求。")
            return false
        }
        guard let rejectApprovalGrantHandler else {
            setBanner(.error, "Agent 运行时尚未就绪，未执行拒绝。")
            return false
        }
        let result = rejectApprovalGrantHandler()
        if result.succeeded {
            pendingApprovalGrant = nil
            setBanner(.info, result.message)
        } else {
            setBanner(.error, result.message)
        }
        return result.succeeded
    }

    @discardableResult
    func requestObserverApprovalGrant(
        ttlMS: UInt64 = 240_000
    ) -> AgentMonitorRuntimeActionResult {
        guard let requestObserverApprovalGrantHandler else {
            let result = AgentMonitorRuntimeActionResult.failure(
                "Agent 观察端运行时尚未就绪，未申请审批授权。"
            )
            setBanner(.error, result.message)
            return result
        }
        let result = requestObserverApprovalGrantHandler(ttlMS)
        if result.succeeded {
            setBanner(.info, result.message)
        } else {
            setBanner(.error, result.message)
        }
        return result
    }

    @discardableResult
    func upsertApprovalRequest(
        _ rawRequest: AgentMonitorApprovalRequest
    ) -> Bool {
        guard !approvalItems.contains(where: { $0.id == rawRequest.approvalID }) else {
            return false
        }
        let request = enrichedApprovalRequest(rawRequest)
        approvalItems.insert(
            AgentMonitorApprovalItem(request: request),
            at: 0
        )
        if approvalItems.count > 24 {
            approvalItems.removeLast(approvalItems.count - 24)
        }
        emitSystemNotificationIfNeeded(for: request, now: referenceTime)
        return true
    }

    func approvalItems(for task: AgentMonitorTask) -> [AgentMonitorApprovalItem] {
        approvalItems.filter { item in
            approvalRequestMatchesTask(item.request, task: task)
        }
    }

    func beginApprovalDecision(
        _ approvalID: String,
        choice: AgentMonitorApprovalChoice,
        optionLabel: String? = nil
    ) -> Bool {
        guard let index = approvalItems.firstIndex(where: { $0.id == approvalID }),
              approvalItems[index].isActionable(at: referenceTime) else {
            return false
        }
        approvalItems[index].selectedOptionLabel = nonEmptyTrimmed(optionLabel) ?? choice.displayName
        approvalItems[index].state = .confirming(choice)
        return true
    }

    func cancelApprovalDecision(_ approvalID: String) {
        guard let index = approvalItems.firstIndex(where: { $0.id == approvalID }),
              approvalItems[index].isPendingConfirmation else {
            return
        }
        approvalItems[index].selectedOptionLabel = nil
        approvalItems[index].state = .pending
    }

    @discardableResult
    func confirmApprovalDecision(
        _ approvalID: String
    ) -> AgentMonitorRuntimeActionResult {
        guard let index = approvalItems.firstIndex(where: { $0.id == approvalID }) else {
            return .failure("审批请求已不存在。")
        }
        guard case .confirming(let choice) = approvalItems[index].state else {
            return .failure("请先选择批准或拒绝，再确认。")
        }
        let request = approvalItems[index].request
        guard !request.isExpired(at: referenceTime) else {
            approvalItems[index].state = .localFailure("审批请求已过期，未发送决定。")
            return .failure("审批请求已过期，未发送决定。")
        }
        guard hasActiveApprovalGrant else {
            let message = "远程审批授权无效或已过期，未发送决定；请重新申请授权。"
            approvalItems[index].state = .localFailure(message)
            return .failure(message)
        }
        guard let sendApprovalDecisionHandler else {
            let message = "Agent 观察端运行时尚未就绪，未发送决定。"
            approvalItems[index].state = .localFailure(message)
            return .failure(message)
        }
        let payload = AgentMonitorApprovalDecisionPayload(
            approvalID: approvalID,
            expectedRevision: request.revision,
            choice: choice,
            idempotencyKey: "apr-\(UUID().uuidString.lowercased())"
        )
        approvalItems[index].state = .sending(choice)
        let result = sendApprovalDecisionHandler(payload)
        if !result.succeeded {
            approvalItems[index].state = .localFailure(result.message)
        }
        return result
    }

    func applyApprovalResult(_ result: AgentMonitorApprovalResult) {
        guard let index = approvalItems.firstIndex(where: { $0.id == result.approvalID }) else {
            return
        }
        if let choice = result.choice {
            approvalItems[index].state = .resolved(
                choice: choice,
                status: result.status
            )
        } else {
            approvalItems[index].state = .localFailure(
                "收到缺少决定的审批回执：\(result.status.displayName)"
            )
        }
        if result.status.isApplied {
            let request = approvalItems[index].request
            markPendingTaskHandled(
                request.taskID,
                matchingTurnID: request.turnID
            )
        }
    }

    func withdrawApprovalRequest(approvalID: String, reasonCode: String) {
        guard let index = approvalItems.firstIndex(where: { $0.id == approvalID }),
              !approvalItems[index].isResolved else {
            return
        }
        let reason = reasonCode.isEmpty ? "远端已撤回" : "远端已撤回（\(reasonCode)）"
        approvalItems[index].state = .localFailure(reason)
    }

    func dismissApprovalItem(_ approvalID: String) {
        guard let index = approvalItems.firstIndex(where: { $0.id == approvalID }),
              !approvalItems[index].isPendingConfirmation,
              !approvalItems[index].isSending else {
            return
        }
        approvalItems.remove(at: index)
    }

    private func enrichedApprovalRequest(
        _ request: AgentMonitorApprovalRequest
    ) -> AgentMonitorApprovalRequest {
        var projectLabel = request.projectLabel
        var taskLabel = request.taskLabel
        if projectLabel == nil || taskLabel == nil,
           let matched = matchingTask(for: request) {
            let project = matched.projectLabel
                ?? matched.projectAlias
            let task = matched.taskLabel
                ?? matched.sessionAlias
            if projectLabel == nil,
               case .valid(let label) = AgentMonitorCodexMetadataStore.validateDisplayLabel(project) {
                projectLabel = label
            }
            if taskLabel == nil,
               case .valid(let label) = AgentMonitorCodexMetadataStore.validateDisplayLabel(task) {
                taskLabel = label
            }
        }
        let fallbackHost = request.hostAlias ?? snapshot.authorizations.first { authorization in
            authorization.runtimeRole == .observer
                && authorization.isValid(at: referenceTime)
        }.map { displayHostName(forHostAlias: $0.hostAlias) }
        let hostAlias: String?
        if let fallbackHost,
           case .valid(let label) = AgentMonitorCodexMetadataStore.validateDisplayLabel(fallbackHost) {
            hostAlias = label
        } else {
            hostAlias = nil
        }
        return AgentMonitorApprovalRequest(
            approvalID: request.approvalID,
            taskID: request.taskID,
            turnID: request.turnID,
            itemID: request.itemID,
            kind: request.kind,
            title: request.title,
            detail: request.detail,
            revision: request.revision,
            createdAtMS: request.createdAtMS,
            expiresAtMS: request.expiresAtMS,
            projectLabel: projectLabel,
            taskLabel: taskLabel,
            hostAlias: hostAlias,
            sourceHint: request.sourceHint,
            options: request.options
        )
    }

    private func approvalRequestMatchesTask(
        _ request: AgentMonitorApprovalRequest,
        task: AgentMonitorTask
    ) -> Bool {
        if let hint = request.sourceHint,
           let hintedSource = AgentMonitorSource(rawValue: hint),
           task.source != hintedSource {
            return false
        }
        if task.id == request.taskID {
            return true
        }
        if !request.taskID.isEmpty && !task.id.isEmpty,
           request.taskID.hasPrefix("task:"),
           task.id.hasPrefix("task:"),
           (task.id.hasPrefix(request.taskID) || request.taskID.hasPrefix(task.id)) {
            return true
        }
        if !request.turnID.isEmpty,
           task.turns.contains(where: { $0.id == request.turnID }) {
            return true
        }
        if task.resolution == .active,
           let reqTaskLabel = nonEmptyTrimmed(request.taskLabel) {
            let taskMatches = reqTaskLabel.caseInsensitiveCompare(task.displayTaskName) == .orderedSame
                || reqTaskLabel.caseInsensitiveCompare(task.sessionAlias) == .orderedSame
            if taskMatches {
                if let reqProject = nonEmptyTrimmed(request.projectLabel) {
                    if reqProject.caseInsensitiveCompare(task.displayProjectName) == .orderedSame
                        || reqProject.caseInsensitiveCompare(task.projectAlias) == .orderedSame {
                        return true
                    }
                } else {
                    return true
                }
            }
        }
        return false
    }

    private func matchingTask(
        for request: AgentMonitorApprovalRequest
    ) -> AgentMonitorTask? {
        if let direct = snapshot.tasks.first(where: { $0.id == request.taskID }) {
            return direct
        }
        if !request.taskID.isEmpty,
           request.taskID.hasPrefix("task:"),
           let prefixMatched = snapshot.tasks.first(where: {
               $0.id.hasPrefix(request.taskID) || request.taskID.hasPrefix($0.id)
           }) {
            return prefixMatched
        }
        if let turnMatched = snapshot.tasks.first(where: { task in
            task.turns.contains(where: { $0.id == request.turnID })
        }) {
            return turnMatched
        }
        return snapshot.tasks.first(where: { approvalRequestMatchesTask(request, task: $0) })
    }

    var observerNegotiatedSafeMetadata: Bool {
        guard let status = observerRuntimeObservation?.status else {
            return false
        }
        return AgentMonitorSafeMetadataPolicy.supportsSafeMetadata(status)
    }

    var observerAllowsSafeMetadata: Bool {
        guard let status = observerRuntimeObservation?.status else {
            return false
        }
        return AgentMonitorSafeMetadataPolicy.allowsLabels(
            status: status,
            authorizations: snapshot.authorizations,
            role: .observer,
            now: referenceTime
        )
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
        if let selectedTask, !group.includes(selectedTask.group) {
            selectedTaskID = nil
        }
        if !isTaskHierarchyLeafActive {
            selectFirstAvailableTaskInCurrentGroup(clearUnread: false)
        }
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
        recordTaskViewed(task)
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

    func refreshHookConfigStatuses() {
        var next: [AgentMonitorSource: AgentMonitorHookInstallStatus] = [:]
        for source in AgentMonitorHookConfigInstaller.supportedSources {
            next[source] = hookConfigStatusProvider?(source)
                ?? AgentMonitorHookConfigInstaller.status(for: source)
        }
        hookConfigStatuses = next
    }

    func requestHookConfigChange(
        source: AgentMonitorSource,
        install: Bool
    ) {
        guard !isScreenLocked,
              AgentMonitorHookConfigInstaller.supportedSources.contains(source)
        else {
            return
        }
        pendingConfirmation = install
            ? .installHook(source: source)
            : .uninstallHook(source: source)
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
        case .installHook(let source):
            let result = installHookHandler?(source)
                ?? .failure("Hook 配置操作尚未就绪，未写入任何配置。")
            referenceTime = max(referenceTime, actionTime)
            refreshHookConfigStatuses()
            if result.succeeded {
                setBanner(
                    .info,
                    result.message.isEmpty
                        ? "已写入 \(source.displayName) 只读 Hook 配置。"
                        : result.message
                )
            } else {
                setBanner(.error, result.message)
            }
            return result.succeeded
        case .uninstallHook(let source):
            let result = uninstallHookHandler?(source)
                ?? .failure("Hook 配置操作尚未就绪，未移除任何配置。")
            referenceTime = max(referenceTime, actionTime)
            refreshHookConfigStatuses()
            if result.succeeded {
                setBanner(
                    .info,
                    result.message.isEmpty
                        ? "已移除 \(source.displayName) 只读 Hook 配置。"
                        : result.message
                )
            } else {
                setBanner(.error, result.message)
            }
            return result.succeeded
        case .enableRemoteApproval(let deviceID, let deviceName):
            var updated = remoteApprovalAuthorizedDeviceIDs
            updated.insert(deviceID)
            setRemoteApprovalAuthorizedDeviceIDs(updated, notify: true)
            referenceTime = max(referenceTime, actionTime)
            if let status = observerRuntimeObservation?.status,
               status.connected,
               status.logicalOpen,
               status.authorized,
               (status.peerDeviceID == nil || status.peerDeviceID == deviceID),
               let requestHandler = requestObserverApprovalGrantHandler {
                let result = requestHandler(12 * 3_600_000)
                setBanner(
                    result.succeeded ? .info : .warning,
                    result.succeeded
                        ? "已为“\(deviceName)”开启并持久化远程审批授权，有效期跟随 OpenUU 连接状态。"
                        : result.message
                )
            } else {
                setBanner(
                    .info,
                    "已为“\(deviceName)”持久化开启远程审批授权；OpenUU 连接后自动生效。"
                )
            }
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
            if activeOverlay == .hookConfig {
                activeOverlay = .settings
                return true
            }
            activeOverlay = nil
            return true
        }
        if selectedAgentSource != nil {
            selectedAgentSource = nil
            selectedTaskID = nil
            return true
        }
        if selectedHostKey != nil {
            selectedHostKey = nil
            selectedTaskID = nil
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
        reconcileHierarchyNavigation(tasks: snapshot.tasks)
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

    @discardableResult
    func focusTaskByID(_ taskID: String) -> Bool {
        if let task = snapshot.tasks.first(where: { $0.id == taskID }) {
            focusTask(task)
            return true
        }
        if taskID.hasPrefix("task:"),
           let prefixTask = snapshot.tasks.first(where: {
               $0.id.hasPrefix(taskID) || taskID.hasPrefix($0.id)
           }) {
            focusTask(prefixTask)
            return true
        }
        if let item = approvalItems.first(where: { $0.request.taskID == taskID }),
           let matched = matchingTask(for: item.request) {
            focusTask(matched)
            return true
        }
        selectedSection = .tasks
        return false
    }

    private func focusTask(_ task: AgentMonitorTask) {
        selectedSection = .tasks
        selectedGroup = task.group
        selectedHostKey = task.hostAlias
        selectedAgentSource = task.source
        selectedTaskID = task.id
        searchText = ""
        unreadOnly = false
        sourceFilter = nil
        pendingConfirmation = nil
        activeOverlay = nil
        banner = nil
        unreadTaskIDs.remove(task.id)
        recordTaskViewed(task)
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
        establishedNotificationStreamID = nil
        emittedSystemNotificationKeys.removeAll()
        recentlyNotifiedApprovalTaskIDs.removeAll()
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
                localDeviceID: grantsPayload.localDeviceID ?? status.localDeviceID,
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
                localDeviceID: grantsPayload.localDeviceID ?? status.localDeviceID,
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
        localDeviceID: String? = nil,
        now: Date
    ) {
        let existingByID = Dictionary(
            snapshot.authorizations.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let normalizedLocalID = localDeviceID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let roleFiltered = records.filter { record in
            guard !record.grantID.isEmpty else {
                return false
            }
            guard let local = normalizedLocalID, !local.isEmpty else {
                return true
            }
            switch role {
            case .host:
                return record.issuerDeviceID == local
                    && record.subjectDeviceID != local
            case .observer:
                return record.subjectDeviceID == local
                    && record.issuerDeviceID != local
            }
        }
        let mapped = roleFiltered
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
            runtimeRole: role,
            hostDeviceID: role == .observer ? record.issuerDeviceID : nil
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
        let previousTasksByID = Dictionary(
            uniqueKeysWithValues: snapshot.tasks.map { ($0.id, $0) }
        )
        let previousTaskIDs = Set(snapshot.tasks.map(\.id))
        let previousSelectedGroupHadTasks = snapshot.tasks.contains {
            selectedGroup.includes($0.group)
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
        var previousBySessionKey: [String: AgentMonitorTask] = [:]
        for previous in snapshot.tasks {
            let key = "\(previous.hostAlias)|\(previous.source.rawValue)|\(previous.sessionAlias)"
            if let existing = previousBySessionKey[key], existing.updatedAt >= previous.updatedAt {
                continue
            }
            previousBySessionKey[key] = previous
        }
        for index in mergedTasks.indices {
            let authorization = mergedAuthorizations.first(where: { $0.id == mergedTasks[index].authorizationID })
            let sessionKey = "\(mergedTasks[index].hostAlias)|\(mergedTasks[index].source.rawValue)|\(mergedTasks[index].sessionAlias)"
            let previousExact = snapshot.tasks.first(where: { $0.id == mergedTasks[index].id })
            let previousForTurns = previousExact ?? previousBySessionKey[sessionKey]
            if let previous = previousExact {
                if previous.resolution == .revoked {
                    mergedTasks[index].resolution = .revoked
                    mergedTasks[index].actionable = false
                } else if previous.resolution == .resolved, mergedTasks[index].resolution == .active {
                    mergedTasks[index].resolution = .resolved
                    mergedTasks[index].actionable = false
                }
            }
            if let previousForTurns {
                mergeObservedTurnsAndTimeline(
                    previous: previousForTurns,
                    into: &mergedTasks[index]
                )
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
        reconcileHighlightTracking(tasks: mergedTasks)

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
        reconcileHierarchyNavigation(tasks: mergedTasks)
        autoSelectVisibleGroupIfNeeded(
            tasks: mergedTasks,
            shouldSwitchWhenCurrentGroupEmpty: previousTaskIDs.isEmpty
                || previousStreamID != incoming.streamID
                || previousSelectedGroupHadTasks
        )
        ensureSelectionAvailable(clearUnread: false)
        emitSystemNotificationsForTaskUpdate(
            streamID: incoming.streamID,
            previousTasksByID: previousTasksByID,
            currentTasks: mergedTasks,
            authorizations: mergedAuthorizations,
            now: now
        )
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

        let previousTasksByID = Dictionary(
            uniqueKeysWithValues: snapshot.tasks.map { ($0.id, $0) }
        )
        let previousActionableIDs = Set(
            AgentMonitorActionableBadge.actionableTasks(
                tasks: snapshot.tasks,
                authorizations: snapshot.authorizations,
                at: now
            )
            .map(\.id)
        )
        let previousSelectedGroupHadTasks = snapshot.tasks.contains {
            selectedGroup.includes($0.group)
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
                mergeObservedTurnsAndTimeline(previous: existing, into: &task)
                updated.tasks[existingIndex] = task
            } else {
                if let sessionPeer = updated.tasks.last(where: {
                    $0.hostAlias == task.hostAlias
                        && $0.source == task.source
                        && $0.sessionAlias == task.sessionAlias
                }) {
                    mergeObservedTurnsAndTimeline(previous: sessionPeer, into: &task)
                }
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
        reconcileHighlightTracking(tasks: updated.tasks)
        reconcileConfirmationAndOverlay(now: now)
        reconcileHierarchyNavigation(tasks: updated.tasks)
        autoSelectVisibleGroupIfNeeded(
            tasks: updated.tasks,
            shouldSwitchWhenCurrentGroupEmpty: previousSelectedGroupHadTasks
        )
        ensureSelectionAvailable(clearUnread: false)
        emitSystemNotificationsForTaskUpdate(
            streamID: delta.streamID,
            previousTasksByID: previousTasksByID,
            currentTasks: updated.tasks,
            authorizations: updated.authorizations,
            now: now
        )
        return true
    }

    // MARK: - Native System Notification Detection

    private func emitSystemNotificationsForTaskUpdate(
        streamID: String,
        previousTasksByID: [String: AgentMonitorTask],
        currentTasks: [AgentMonitorTask],
        authorizations: [AgentMonitorAuthorization],
        now: Date
    ) {
        guard streamID != "runtime-waiting" else {
            return
        }
        let isInitialStreamSnapshot = establishedNotificationStreamID != streamID
        establishedNotificationStreamID = streamID

        guard !isAllMuted, !isScreenLocked else {
            return
        }

        let authByID = Dictionary(
            uniqueKeysWithValues: authorizations.map { ($0.id, $0) }
        )
        var events: [AgentMonitorSystemNotificationEvent] = []

        for task in currentTasks {
            guard task.resolution == .active,
                  !mutedTaskIDs.contains(task.id) else {
                continue
            }
            if let auth = authByID[task.authorizationID] {
                guard auth.isValid(at: now), !auth.isMuted else {
                    continue
                }
            }
            let previous = previousTasksByID[task.id]

            switch task.phase {
            case .waitingApproval, .waitingInput:
                let kind: AgentMonitorSystemNotificationKind = task.phase == .waitingApproval
                    ? .waitingApproval
                    : .waitingInput
                let shouldEmit: Bool
                if isInitialStreamSnapshot {
                    let age = now.timeIntervalSince(task.updatedAt)
                    shouldEmit = !task.stale && age >= -60 && age <= 15 * 60
                } else if let previous {
                    shouldEmit = previous.phase != task.phase
                        || waitingNotificationFingerprint(for: task) != waitingNotificationFingerprint(for: previous)
                } else {
                    shouldEmit = !task.stale
                }
                guard shouldEmit else { continue }
                if let lastApprovalNotifiedAt = recentlyNotifiedApprovalTaskIDs[task.id],
                   now.timeIntervalSince(lastApprovalNotifiedAt) <= 30 {
                    continue
                }
                let fingerprint = waitingNotificationFingerprint(for: task)
                let dedupeKey = "task|\(kind.rawValue)|\(task.id)|\(fingerprint)"
                guard recordSystemNotificationDedupeKey(dedupeKey) else {
                    continue
                }
                let activeApprovalContent = approvalItems(for: task)
                    .first(where: { $0.isActionable(at: now) })
                    .flatMap { approvalNotificationSummary(for: $0.request) }
                let detailSummary = activeApprovalContent
                    ?? cleanedWaitingDetailSummary(task.coverage)
                events.append(
                    AgentMonitorSystemNotificationEvent(
                        dedupeKey: dedupeKey,
                        kind: kind,
                        taskID: task.id,
                        hostKey: task.hostAlias,
                        hostDisplayName: displayHostName(forHostAlias: task.hostAlias),
                        source: task.source,
                        projectName: task.displayProjectName,
                        sessionName: task.displayTaskName,
                        detailSummary: detailSummary,
                        observedAt: task.updatedAt
                    )
                )

            case .completed:
                guard !isInitialStreamSnapshot else {
                    continue
                }
                let transitionedFromActive: Bool
                if let previous {
                    transitionedFromActive = previous.phase.isInProgressForCompletionNotification
                } else {
                    let age = now.timeIntervalSince(task.updatedAt)
                    transitionedFromActive = age >= -60 && age <= 120
                }
                guard transitionedFromActive else {
                    continue
                }
                let dedupeKey = "task|completed|\(task.id)|\(Int(task.updatedAt.timeIntervalSince1970))"
                guard recordSystemNotificationDedupeKey(dedupeKey) else {
                    continue
                }
                events.append(
                    AgentMonitorSystemNotificationEvent(
                        dedupeKey: dedupeKey,
                        kind: .completed,
                        taskID: task.id,
                        hostKey: task.hostAlias,
                        hostDisplayName: displayHostName(forHostAlias: task.hostAlias),
                        source: task.source,
                        projectName: task.displayProjectName,
                        sessionName: task.displayTaskName,
                        detailSummary: nil,
                        observedAt: task.updatedAt
                    )
                )

            default:
                continue
            }
        }

        if !events.isEmpty {
            onSystemNotificationEvents?(events)
        }
    }

    private func emitSystemNotificationIfNeeded(
        for request: AgentMonitorApprovalRequest,
        now: Date
    ) {
        guard !isAllMuted, !isScreenLocked else {
            return
        }
        let matchedTask = matchingTask(for: request)
        let targetTaskID = matchedTask?.id ?? request.taskID
        guard !isTaskMuted(targetTaskID), !isTaskMuted(request.taskID) else {
            return
        }
        let dedupeKey = "approval|\(request.approvalID)"
        guard recordSystemNotificationDedupeKey(dedupeKey) else {
            return
        }
        recentlyNotifiedApprovalTaskIDs[request.taskID] = now
        recentlyNotifiedApprovalTaskIDs[targetTaskID] = now

        let inferredSource = request.sourceHint.flatMap(AgentMonitorSource.init(rawValue:))
        let source = matchedTask?.source ?? inferredSource ?? .codex
        let hostKey = matchedTask?.hostAlias ?? request.hostAlias ?? ""
        let hostDisplayName = hostKey.isEmpty ? "" : displayHostName(forHostAlias: hostKey)
        let projectName = matchedTask?.displayProjectName
            ?? nonEmptyTrimmed(request.projectLabel)
            ?? "未命名项目"
        let sessionName = matchedTask?.displayTaskName
            ?? nonEmptyTrimmed(request.taskLabel)
            ?? "当前会话"
        let detail = approvalNotificationSummary(for: request)

        let event = AgentMonitorSystemNotificationEvent(
            dedupeKey: dedupeKey,
            kind: .waitingApproval,
            taskID: targetTaskID,
            hostKey: hostKey,
            hostDisplayName: hostDisplayName,
            source: source,
            projectName: projectName,
            sessionName: sessionName,
            detailSummary: detail,
            observedAt: request.createdAt
        )
        onSystemNotificationEvents?([event])
    }

    private func approvalNotificationSummary(
        for request: AgentMonitorApprovalRequest
    ) -> String? {
        let title = nonEmptyTrimmed(request.title)
        let content = cleanedWaitingDetailSummary(request.displayContent)
        if let title, let content, title != content {
            let combined = "\(title)：\(content)"
            return combined.count > 100 ? String(combined.prefix(99)) + "…" : combined
        }
        return content ?? cleanedWaitingDetailSummary(title)
    }

    private func waitingNotificationFingerprint(for task: AgentMonitorTask) -> String {
        if let lastTurnID = task.turns.last?.id, !lastTurnID.isEmpty {
            return "turn:\(lastTurnID)"
        }
        if let waitEventID = task.timeline.last(where: {
            $0.kind == .waitStarted || $0.phase == .waitingApproval || $0.phase == .waitingInput
        })?.id, !waitEventID.isEmpty {
            return "event:\(waitEventID)"
        }
        if let detail = cleanedWaitingDetailSummary(task.coverage), !detail.isEmpty {
            return "detail:\(detail)"
        }
        return "ts:\(Int(task.updatedAt.timeIntervalSince1970))"
    }

    func cleanedWaitingDetailSummary(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let stripped = AgentMonitorApprovalOptionCodec.parseDetail(raw).content
        var text = stripped
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        for separator in [" · ", " - "] {
            if let range = text.range(of: separator),
               text[..<range.lowerBound].lowercased().contains("read-only")
                || text[..<range.lowerBound].lowercased().contains("sqlite")
                || text[..<range.lowerBound].lowercased().contains("jsonl") {
                let tail = text[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty {
                    text = tail
                }
            }
        }
        let lowered = text.lowercased()
        let genericPlaceholders: Set<String> = [
            "sqlite metadata (read-only)",
            "jsonl metadata (read-only)",
            "json metadata (read-only)",
            "read-only",
            "hook projection",
            "等待审批",
            "等待批准",
            "等待回复",
            "等待审批 · antigravity",
            "等待回复 · antigravity",
            "等待审批 · 操作确认",
            "等待回复 · 等待回复",
            "waiting_approval",
            "waiting_input",
            "操作确认",
            "工具确认",
        ]
        if genericPlaceholders.contains(lowered) {
            return nil
        }
        if text.count > 100 {
            return String(text.prefix(99)) + "…"
        }
        return text
    }

    private func nonEmptyTrimmed(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func recordSystemNotificationDedupeKey(_ key: String) -> Bool {
        if emittedSystemNotificationKeys.count >= 512 {
            emittedSystemNotificationKeys.removeAll(keepingCapacity: true)
        }
        return emittedSystemNotificationKeys.insert(key).inserted
    }

    // MARK: - Turn & Timeline Accumulation

    private static func reconcileSupersededTurns(
        _ turns: [AgentMonitorTurn],
        currentTaskPhase: AgentMonitorPhase,
        currentTaskUpdatedAt: Date
    ) -> [AgentMonitorTurn] {
        var sorted = turns.sorted { lhs, rhs in
            if lhs.number != rhs.number {
                return lhs.number < rhs.number
            }
            if lhs.startedAt != rhs.startedAt {
                return lhs.startedAt < rhs.startedAt
            }
            return lhs.id < rhs.id
        }
        guard !sorted.isEmpty else {
            return sorted
        }
        for idx in sorted.indices {
            let turn = sorted[idx]
            let isSupersededByNextTurn = idx + 1 < sorted.count
            if isSupersededByNextTurn {
                let nextTurn = sorted[idx + 1]
                if turn.phase.isInProgressForCompletionNotification || turn.endedAt == nil {
                    let closedPhase: AgentMonitorPhase = turn.phase.isInProgressForCompletionNotification
                        ? .completed
                        : turn.phase
                    let closedWaitReason: AgentMonitorWaitReason? = closedPhase.isWaitingForAction
                        ? turn.waitReason
                        : nil
                    let closedEndedAt = turn.endedAt ?? max(turn.startedAt, nextTurn.startedAt)
                    sorted[idx] = AgentMonitorTurn(
                        id: turn.id,
                        number: turn.number,
                        phase: closedPhase,
                        waitReason: closedWaitReason,
                        startedAt: turn.startedAt,
                        endedAt: closedEndedAt,
                        confidence: turn.confidence
                    )
                }
            } else {
                let isTaskTerminal = currentTaskPhase == .completed
                    || currentTaskPhase == .failed
                    || currentTaskPhase == .cancelled
                if isTaskTerminal && (turn.phase.isInProgressForCompletionNotification || turn.endedAt == nil) {
                    let closedPhase: AgentMonitorPhase = turn.phase.isInProgressForCompletionNotification
                        ? currentTaskPhase
                        : turn.phase
                    let closedEndedAt = turn.endedAt ?? max(turn.startedAt, currentTaskUpdatedAt)
                    sorted[idx] = AgentMonitorTurn(
                        id: turn.id,
                        number: turn.number,
                        phase: closedPhase,
                        waitReason: nil,
                        startedAt: turn.startedAt,
                        endedAt: closedEndedAt,
                        confidence: turn.confidence
                    )
                } else if !turn.phase.isWaitingForAction && turn.waitReason != nil {
                    sorted[idx] = AgentMonitorTurn(
                        id: turn.id,
                        number: turn.number,
                        phase: turn.phase,
                        waitReason: nil,
                        startedAt: turn.startedAt,
                        endedAt: turn.endedAt,
                        confidence: turn.confidence
                    )
                }
            }
        }
        return sorted
    }

    private func mergeObservedTurnsAndTimeline(
        previous: AgentMonitorTask,
        into current: inout AgentMonitorTask
    ) {
        var mergedTurns = previous.turns
        for incomingTurn in current.turns {
            if let existingIdx = mergedTurns.firstIndex(where: { $0.id == incomingTurn.id }) {
                let existing = mergedTurns[existingIdx]
                mergedTurns[existingIdx] = AgentMonitorTurn(
                    id: incomingTurn.id,
                    number: max(existing.number, incomingTurn.number),
                    phase: incomingTurn.phase,
                    waitReason: incomingTurn.waitReason,
                    startedAt: min(existing.startedAt, incomingTurn.startedAt),
                    endedAt: incomingTurn.endedAt ?? existing.endedAt,
                    confidence: incomingTurn.confidence
                )
            } else {
                let maxExistingNumber = mergedTurns.map(\.number).max() ?? 0
                let nextNumber = max(incomingTurn.number, maxExistingNumber + 1)
                mergedTurns.append(
                    AgentMonitorTurn(
                        id: incomingTurn.id,
                        number: nextNumber,
                        phase: incomingTurn.phase,
                        waitReason: incomingTurn.waitReason,
                        startedAt: incomingTurn.startedAt,
                        endedAt: incomingTurn.endedAt,
                        confidence: incomingTurn.confidence
                    )
                )
            }
        }
        mergedTurns = Self.reconcileSupersededTurns(
            mergedTurns,
            currentTaskPhase: current.phase,
            currentTaskUpdatedAt: current.updatedAt
        )
        if mergedTurns.count > 64 {
            mergedTurns = Array(mergedTurns.suffix(64))
        }
        current.turns = mergedTurns

        var timelineByID: [String: AgentMonitorTimelineEvent] = [:]
        for event in previous.timeline {
            timelineByID[event.id] = event
        }
        for event in current.timeline {
            timelineByID[event.id] = event
        }
        var mergedTimeline = Array(timelineByID.values).sorted { lhs, rhs in
            if lhs.timestamp != rhs.timestamp {
                return lhs.timestamp < rhs.timestamp
            }
            return lhs.id < rhs.id
        }
        if mergedTimeline.count > 32 {
            mergedTimeline = Array(mergedTimeline.suffix(32))
        }
        current.timeline = mergedTimeline
    }

    // MARK: - Notepad (Project & Session Ideas, Synced to Host)

    var activeNoteCount: Int {
        notes.filter { !$0.isCompleted }.count
    }

    var filteredNotes: [AgentMonitorNote] {
        let query = noteSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return notes.filter { note in
            switch noteFilter {
            case .all: break
            case .active:
                guard !note.isCompleted else { return false }
            case .completed:
                guard note.isCompleted else { return false }
            }
            if let scopeFilter = noteScopeFilter, note.scope != scopeFilter {
                return false
            }
            if let sourceFilter = noteSourceFilter, note.source != sourceFilter {
                return false
            }
            guard !query.isEmpty else {
                return true
            }
            let fields = [
                note.title,
                note.content,
                note.projectName,
                note.sessionName ?? "",
                note.hostDisplayName,
                note.source?.displayName ?? "",
            ]
            return fields.contains { $0.lowercased().contains(query) }
        }
        .sorted { lhs, rhs in
            if lhs.isCompleted != rhs.isCompleted {
                return !lhs.isCompleted
            }
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id < rhs.id
        }
    }

    var connectedNoteSyncTargetHosts: [AgentMonitorNoteSyncTargetHost] {
        var result: [AgentMonitorNoteSyncTargetHost] = []
        var seenHostKeys: Set<String> = []
        var seenDeviceIDs: Set<String> = []

        for rawDeviceID in connectedRemoteDeviceIDs {
            let deviceID = rawDeviceID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !deviceID.isEmpty else { continue }
            let hostKey = AgentMonitorRuntimeAlias.host(deviceID)
            let summaryName = controlledHostSummaries.first(where: {
                $0.hostDeviceID == deviceID || $0.hostKey == hostKey
            })?.displayName
            let displayName = hostDisplayAliases[deviceID] ?? summaryName ?? hostKey
            if seenDeviceIDs.insert(deviceID).inserted {
                seenHostKeys.insert(hostKey)
                result.append(
                    AgentMonitorNoteSyncTargetHost(
                        hostKey: hostKey,
                        hostDeviceID: deviceID,
                        displayName: displayName,
                        isConnected: true
                    )
                )
            }
        }

        if let obs = observerRuntimeObservation,
           obs.status.connected,
           let peerID = obs.status.peerDeviceID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !peerID.isEmpty,
           !seenDeviceIDs.contains(peerID) {
            let hostKey = AgentMonitorRuntimeAlias.host(peerID)
            if seenHostKeys.insert(hostKey).inserted {
                seenDeviceIDs.insert(peerID)
                let summaryName = controlledHostSummaries.first(where: {
                    $0.hostDeviceID == peerID || $0.hostKey == hostKey
                })?.displayName
                let displayName = hostDisplayAliases[peerID] ?? summaryName ?? hostKey
                result.append(
                    AgentMonitorNoteSyncTargetHost(
                        hostKey: hostKey,
                        hostDeviceID: peerID,
                        displayName: displayName,
                        isConnected: true
                    )
                )
            }
        }

        return result.sorted { lhs, rhs in
            let order = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
            if order != .orderedSame {
                return order == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    var availableNoteSyncTargetHosts: [AgentMonitorNoteSyncTargetHost] {
        var result = connectedNoteSyncTargetHosts
        var seenHostKeys = Set(result.map(\.hostKey))
        var seenDeviceIDs = Set(result.compactMap(\.hostDeviceID))

        for summary in controlledHostSummaries {
            if let devID = summary.hostDeviceID, !devID.isEmpty, seenDeviceIDs.contains(devID) {
                continue
            }
            if seenHostKeys.contains(summary.hostKey) {
                continue
            }
            seenHostKeys.insert(summary.hostKey)
            if let devID = summary.hostDeviceID, !devID.isEmpty {
                seenDeviceIDs.insert(devID)
            }
            result.append(
                AgentMonitorNoteSyncTargetHost(
                    hostKey: summary.hostKey,
                    hostDeviceID: summary.hostDeviceID,
                    displayName: summary.displayName,
                    isConnected: false
                )
            )
        }
        return result
    }

    func notes(forTask task: AgentMonitorTask) -> [AgentMonitorNote] {
        notes.filter { note in
            if let taskID = note.taskID, taskID == task.id {
                return true
            }
            if let noteSource = note.source, noteSource != task.source {
                return false
            }
            let cleanProject = note.projectName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanProject.isEmpty,
                  cleanProject.caseInsensitiveCompare(task.displayProjectName) == .orderedSame else {
                return false
            }
            if let sessionName = note.sessionName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !sessionName.isEmpty {
                return sessionName.caseInsensitiveCompare(task.displayTaskName) == .orderedSame
            }
            return true
        }
    }

    func notes(forProject projectName: String, hostKey: String) -> [AgentMonitorNote] {
        let cleanTarget = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTarget.isEmpty else {
            return []
        }
        return notes.filter { note in
            let cleanProject = note.projectName.trimmingCharacters(in: .whitespacesAndNewlines)
            return !cleanProject.isEmpty
                && cleanProject.caseInsensitiveCompare(cleanTarget) == .orderedSame
                && (note.hostKey.isEmpty || note.hostKey == hostKey)
        }
    }

    func enableNotePersistence(at url: URL = AgentMonitorNoteStore.defaultFileURL) {
        noteStorageURL = url
        let loaded = AgentMonitorNoteStore.load(from: url)
        if !loaded.isEmpty {
            notes = loaded
        }
    }

    func openNoteComposer(
        scope: AgentMonitorNoteScope = .general,
        hostKey: String? = nil,
        hostDeviceID: String? = nil,
        hostDisplayName: String? = nil,
        source: AgentMonitorSource? = nil,
        projectName: String? = nil,
        sessionName: String? = nil,
        taskID: String? = nil,
        editing note: AgentMonitorNote? = nil
    ) {
        if let note {
            noteDraft = AgentMonitorNoteDraft(
                editingNoteID: note.id,
                scope: note.scope,
                hostKey: note.hostKey,
                hostDeviceID: note.hostDeviceID,
                hostDisplayName: note.hostDisplayName,
                requiresHostSelection: false,
                source: note.source,
                projectName: note.projectName,
                sessionName: note.sessionName ?? "",
                taskID: note.taskID,
                title: note.title,
                content: note.content
            )
        } else {
            let explicitHostKey = nonEmptyTrimmed(hostKey)
            let explicitHostID = nonEmptyTrimmed(hostDeviceID)
            let explicitHostName = nonEmptyTrimmed(hostDisplayName)
            let connectedHosts = connectedNoteSyncTargetHosts

            let resolvedHostKey: String
            let resolvedHostID: String?
            let resolvedHostName: String
            let requiresSelection: Bool

            if explicitHostKey != nil || explicitHostID != nil {
                let matched = availableNoteSyncTargetHosts.first(where: {
                    (explicitHostID != nil && $0.hostDeviceID == explicitHostID)
                        || (explicitHostKey != nil && $0.hostKey == explicitHostKey)
                })
                resolvedHostKey = explicitHostKey ?? matched?.hostKey ?? (explicitHostID.map { AgentMonitorRuntimeAlias.host($0) } ?? "")
                resolvedHostID = explicitHostID ?? matched?.hostDeviceID
                resolvedHostName = explicitHostName
                    ?? matched?.displayName
                    ?? (resolvedHostKey.isEmpty ? "" : displayHostName(forHostAlias: resolvedHostKey))
                requiresSelection = false
            } else if connectedHosts.count == 1, let onlyHost = connectedHosts.first {
                resolvedHostKey = onlyHost.hostKey
                resolvedHostID = onlyHost.hostDeviceID
                resolvedHostName = onlyHost.displayName
                requiresSelection = false
            } else if connectedHosts.count > 1 {
                resolvedHostKey = ""
                resolvedHostID = nil
                resolvedHostName = ""
                requiresSelection = true
            } else {
                resolvedHostKey = ""
                resolvedHostID = nil
                resolvedHostName = ""
                requiresSelection = false
            }

            let resolvedProject = nonEmptyTrimmed(projectName) ?? ""
            let resolvedSession = nonEmptyTrimmed(sessionName) ?? ""
            let resolvedScope: AgentMonitorNoteScope = !resolvedSession.isEmpty
                ? .session
                : (!resolvedProject.isEmpty ? .project : scope)

            noteDraft = AgentMonitorNoteDraft(
                editingNoteID: nil,
                scope: resolvedScope,
                hostKey: resolvedHostKey,
                hostDeviceID: resolvedHostID,
                hostDisplayName: resolvedHostName,
                requiresHostSelection: requiresSelection,
                source: source,
                projectName: resolvedProject,
                sessionName: resolvedSession,
                taskID: resolvedSession.isEmpty ? nil : taskID,
                title: "",
                content: ""
            )
        }
        selectedSection = .notes
    }

    func cancelNoteComposer() {
        noteDraft = nil
    }

    @discardableResult
    func saveNote(
        editingNoteID: String? = nil,
        scope: AgentMonitorNoteScope = .general,
        hostKey: String,
        hostDeviceID: String?,
        hostDisplayName: String,
        source: AgentMonitorSource?,
        projectName: String,
        sessionName: String?,
        taskID: String?,
        title: String,
        content: String,
        now: Date = Date()
    ) -> AgentMonitorNote? {
        let cleanContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanContent.isEmpty || !cleanTitle.isEmpty else {
            setBanner(.warning, "记事本内容不能为空。")
            return nil
        }
        let cleanProject = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSession = nonEmptyTrimmed(sessionName)
        let resolvedScope: AgentMonitorNoteScope = cleanSession != nil
            ? .session
            : (!cleanProject.isEmpty ? .project : .general)
        let cleanHostKey = hostKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanHostDeviceID = nonEmptyTrimmed(hostDeviceID)
        let resolvedHostKey = !cleanHostKey.isEmpty
            ? cleanHostKey
            : (cleanHostDeviceID.map { AgentMonitorRuntimeAlias.host($0) } ?? "")
        let cleanHostDisplayName = hostDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedHostDisplayName: String
        if !resolvedHostKey.isEmpty {
            resolvedHostDisplayName = cleanHostDisplayName.isEmpty
                ? displayHostName(forHostAlias: resolvedHostKey)
                : cleanHostDisplayName
        } else {
            resolvedHostDisplayName = ""
        }
        let fallbackTitleSource = cleanContent.split(whereSeparator: \.isNewline).first.map(String.init)
            ?? (!cleanProject.isEmpty ? cleanProject : nil)
            ?? source?.displayName
            ?? "未命名记事本"
        let finalTitle = cleanTitle.isEmpty
            ? String(fallbackTitleSource.prefix(36))
            : cleanTitle
        let resolvedTaskID = cleanSession != nil ? nonEmptyTrimmed(taskID) : nil

        let savedNote: AgentMonitorNote
        if let editingNoteID,
           let idx = notes.firstIndex(where: { $0.id == editingNoteID }) {
            let existing = notes[idx]
            savedNote = AgentMonitorNote(
                id: existing.id,
                hostKey: resolvedHostKey,
                hostDeviceID: cleanHostDeviceID,
                hostDisplayName: resolvedHostDisplayName,
                scope: resolvedScope,
                source: source,
                projectName: cleanProject,
                sessionName: cleanSession,
                taskID: resolvedTaskID,
                title: finalTitle,
                content: cleanContent,
                isCompleted: existing.isCompleted,
                completedAt: existing.completedAt,
                createdAt: existing.createdAt,
                updatedAt: now,
                syncedToHostAt: nil
            )
            notes[idx] = savedNote
        } else {
            savedNote = AgentMonitorNote(
                hostKey: resolvedHostKey,
                hostDeviceID: cleanHostDeviceID,
                hostDisplayName: resolvedHostDisplayName,
                scope: resolvedScope,
                source: source,
                projectName: cleanProject,
                sessionName: cleanSession,
                taskID: resolvedTaskID,
                title: finalTitle,
                content: cleanContent,
                isCompleted: false,
                completedAt: nil,
                createdAt: now,
                updatedAt: now,
                syncedToHostAt: nil
            )
            notes.insert(savedNote, at: 0)
        }

        persistNotesIfEnabled()
        noteDraft = nil

        if savedNote.hasSyncTargetHost {
            let envelope = AgentMonitorNoteSyncEnvelope(
                action: .upsert,
                note: savedNote,
                noteID: savedNote.id,
                sentAt: now
            )
            let synced = onNoteSyncRequested?(envelope, savedNote.hostKey, savedNote.hostDeviceID) ?? false
            if synced {
                markNoteSyncedToHost(noteID: savedNote.id, at: now)
                setBanner(.info, "已保存记事本并同步至被控端。")
            } else {
                setBanner(.info, "已保存记事本；被控端在线后将自动同步。")
            }
        } else {
            setBanner(.info, "已保存记事本至本机。")
        }
        return notes.first(where: { $0.id == savedNote.id }) ?? savedNote
    }

    @discardableResult
    func toggleNoteCompleted(_ noteID: String, now: Date = Date()) -> Bool {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else {
            return false
        }
        notes[idx].isCompleted.toggle()
        notes[idx].completedAt = notes[idx].isCompleted ? now : nil
        notes[idx].updatedAt = now
        notes[idx].syncedToHostAt = nil
        let updated = notes[idx]
        persistNotesIfEnabled()

        var synced = false
        if updated.hasSyncTargetHost {
            let envelope = AgentMonitorNoteSyncEnvelope(
                action: .upsert,
                note: updated,
                noteID: updated.id,
                sentAt: now
            )
            synced = onNoteSyncRequested?(envelope, updated.hostKey, updated.hostDeviceID) ?? false
            if synced {
                markNoteSyncedToHost(noteID: updated.id, at: now)
            }
        }
        setBanner(
            .info,
            updated.isCompleted
                ? (synced ? "已标记该记事本任务完成并同步至被控端。" : "已标记该记事本任务完成。")
                : "已恢复该记事本任务为进行中。"
        )
        return true
    }

    @discardableResult
    func deleteNote(_ noteID: String, now: Date = Date()) -> Bool {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else {
            return false
        }
        let removed = notes.remove(at: idx)
        persistNotesIfEnabled()
        if removed.hasSyncTargetHost {
            let envelope = AgentMonitorNoteSyncEnvelope(
                action: .delete,
                note: nil,
                noteID: removed.id,
                sentAt: now
            )
            _ = onNoteSyncRequested?(envelope, removed.hostKey, removed.hostDeviceID)
        }
        setBanner(.info, "已删除记事本。")
        return true
    }

    func markNoteSyncedToHost(noteID: String, at date: Date = Date()) {
        guard let idx = notes.firstIndex(where: { $0.id == noteID }) else {
            return
        }
        notes[idx].syncedToHostAt = date
        persistNotesIfEnabled()
    }

    @discardableResult
    func applyIncomingSyncedNote(
        _ envelope: AgentMonitorNoteSyncEnvelope,
        writeHostMirror: Bool = false,
        mirrorDirectory: URL? = nil,
        now: Date = Date()
    ) -> Bool {
        switch envelope.action {
        case .upsert:
            guard var incoming = envelope.note else {
                return false
            }
            incoming.syncedToHostAt = now
            if let idx = notes.firstIndex(where: { $0.id == incoming.id }) {
                if incoming.updatedAt >= notes[idx].updatedAt {
                    notes[idx] = incoming
                }
            } else {
                notes.insert(incoming, at: 0)
            }
            persistNotesIfEnabled()
            if writeHostMirror {
                AgentMonitorNoteStore.writeHostMarkdownMirror(
                    incoming,
                    baseDirectory: mirrorDirectory
                )
            }
            return true
        case .delete:
            if let idx = notes.firstIndex(where: { $0.id == envelope.noteID }) {
                let removed = notes.remove(at: idx)
                persistNotesIfEnabled()
                if writeHostMirror {
                    AgentMonitorNoteStore.removeHostMarkdownMirror(
                        noteID: removed.id,
                        projectName: removed.projectName,
                        baseDirectory: mirrorDirectory
                    )
                }
                return true
            }
            return false
        }
    }

    func syncPendingNotesToHost(hostKey: String, hostDeviceID: String?) {
        let now = Date()
        for note in notes where note.syncedToHostAt == nil && note.hasSyncTargetHost {
            let matchesHost = (!note.hostKey.isEmpty && note.hostKey == hostKey)
                || (hostDeviceID != nil && !hostDeviceID!.isEmpty && note.hostDeviceID == hostDeviceID)
            guard matchesHost else { continue }
            let envelope = AgentMonitorNoteSyncEnvelope(
                action: .upsert,
                note: note,
                noteID: note.id,
                sentAt: now
            )
            if onNoteSyncRequested?(envelope, hostKey, hostDeviceID) == true {
                markNoteSyncedToHost(noteID: note.id, at: now)
            }
        }
    }

    private func persistNotesIfEnabled() {
        guard let url = noteStorageURL else {
            return
        }
        AgentMonitorNoteStore.save(notes, to: url)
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
              !tasks.contains(where: { selectedGroup.includes($0.group) }),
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
            case .installHook, .uninstallHook:
                break
            case .enableRemoteApproval:
                break
            }
        }
    }

    private func selectFirstAvailableTaskInCurrentGroup(clearUnread: Bool) {
        guard selectedTaskID == nil
                || !(selectedTask.map { selectedGroup.includes($0.group) } ?? false) else {
            return
        }
        let first = contextVisibleTasks(for: selectedGroup).first
        selectedTaskID = first?.id
        if clearUnread, let id = selectedTaskID {
            unreadTaskIDs.remove(id)
        }
    }

    private func ensureSelectionAvailable(clearUnread: Bool) {
        if let selectedTask, selectedGroup.includes(selectedTask.group) {
            if let leaf = leafVisibleTasks(for: selectedGroup) {
                if leaf.contains(where: { $0.id == selectedTask.id }) {
                    return
                }
            } else {
                return
            }
        }
        selectedTaskID = nil
        guard !isTaskHierarchyLeafActive else {
            return
        }
        selectFirstAvailableTaskInCurrentGroup(clearUnread: clearUnread)
    }

    private var isTaskHierarchyLeafActive: Bool {
        selectedHostKey != nil && selectedAgentSource != nil
    }

    private func leafVisibleTasks(
        for group: AgentMonitorTaskGroup
    ) -> [AgentMonitorTask]? {
        guard let hostKey = selectedHostKey,
              let source = selectedAgentSource else {
            return nil
        }
        return hierarchyTasks(
            hostKey: hostKey,
            source: source,
            group: group
        )
    }

    private func contextVisibleTasks(
        for group: AgentMonitorTaskGroup
    ) -> [AgentMonitorTask] {
        if let leaf = leafVisibleTasks(for: group), !leaf.isEmpty {
            return leaf
        }
        return visibleTasks(for: group)
    }
}
