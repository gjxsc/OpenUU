import Foundation

struct AgentMonitorProjectionSourceHealthPayload: Decodable, Equatable, Sendable {
    let source: String
    let status: String
    let hostVersion: String
    let coverage: String
    let confidence: String
    let observedAtMs: UInt64
}

struct AgentMonitorProjectionTaskPayload: Decodable, Equatable, Sendable {
    let taskId: String
    let canonicalSessionId: String
    let turnId: String
    let source: String
    let hostAlias: String
    let projectAlias: String
    let sessionAlias: String
    let phase: String
    let waitReason: String
    let confidence: String
    let coverage: String
    let observedAtMs: UInt64
    let updatedAtMs: UInt64
    let lastProgressAtMs: UInt64
    let actionable: Bool
    let stale: Bool
    var projectLabel: String? = nil
    var taskLabel: String? = nil
}

struct AgentMonitorProjectionNotificationPayload: Decodable, Equatable, Sendable {
    let dedupeKey: String
    let kind: String
    let taskId: String
    let createdAtMs: UInt64
    let actionable: Bool
}

struct AgentMonitorProjectionSnapshotPayload: Decodable, Equatable, Sendable {
    let streamId: String
    let watermark: UInt64
    let earliestReplayable: UInt64
    let generatedAtMs: UInt64
    let sources: [AgentMonitorProjectionSourceHealthPayload]
    let records: [AgentMonitorProjectionTaskPayload]
}

struct AgentMonitorProjectionDeltaPayload: Decodable, Equatable, Sendable {
    let streamId: String
    let rangeId: UInt64
    let watermark: UInt64
    let observedAtMs: UInt64
    let sources: [AgentMonitorProjectionSourceHealthPayload]
    let upserted: [AgentMonitorProjectionTaskPayload]
    let resolvedTaskIds: [String]
    let notifications: [AgentMonitorProjectionNotificationPayload]
}

enum AgentMonitorProjectionFramePayload: Equatable, Sendable {
    case snapshot(AgentMonitorProjectionSnapshotPayload)
    case delta(AgentMonitorProjectionDeltaPayload)

    var frameTag: UInt32 {
        switch self {
        case .snapshot: return 15
        case .delta: return 16
        }
    }
}

enum AgentMonitorProjectionWireCodec {
    private struct Envelope: Decodable {
        let frameTag: UInt32
        let snapshot: AgentMonitorProjectionSnapshotPayload?
        let delta: AgentMonitorProjectionDeltaPayload?
    }

    static func decode(_ json: String) -> AgentMonitorProjectionFramePayload? {
        guard let data = json.data(using: .utf8),
              !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let envelope = try? decoder.decode(Envelope.self, from: data) else {
            return nil
        }
        switch envelope.frameTag {
        case 15:
            guard let snapshot = envelope.snapshot, envelope.delta == nil else {
                return nil
            }
            return .snapshot(snapshot)
        case 16:
            guard let delta = envelope.delta, envelope.snapshot == nil else {
                return nil
            }
            return .delta(delta)
        default:
            return nil
        }
    }
}

struct AgentMonitorProjectionMappingContext: Equatable, Sendable {
    let preferredAuthorizationID: String?
    let preferredAuthorizationRevision: Int?
    let authorizations: [AgentMonitorAuthorization]
    let connection: AgentMonitorConnectionSummary
    let notifications: [AgentMonitorNotificationReference]
    let now: Date
    let allowsSafeMetadata: Bool

    init(
        preferredAuthorizationID: String? = nil,
        preferredAuthorizationRevision: Int? = nil,
        authorizations: [AgentMonitorAuthorization],
        connection: AgentMonitorConnectionSummary,
        notifications: [AgentMonitorNotificationReference] = [],
        now: Date = Date(),
        allowsSafeMetadata: Bool = false
    ) {
        self.preferredAuthorizationID = preferredAuthorizationID
        self.preferredAuthorizationRevision = preferredAuthorizationRevision
        self.authorizations = authorizations
        self.connection = connection
        self.notifications = notifications
        self.now = now
        self.allowsSafeMetadata = allowsSafeMetadata
    }
}

enum AgentMonitorProjectionWireMapper {
    private struct AuthorizationIdentity {
        let id: String
        let revision: Int
        let hasMetadataScope: Bool
        let hostAlias: String

        func isValid(in authorizations: [AgentMonitorAuthorization], at now: Date) -> Bool {
            authorizations.contains {
                $0.id == id
                    && $0.revision == revision
                    && AgentMonitorProjectionWireMapper.isEligibleObserverAuthorization(
                        $0,
                        at: now
                    )
            }
        }
    }

    static func mapSnapshot(
        _ payload: AgentMonitorProjectionSnapshotPayload,
        context: AgentMonitorProjectionMappingContext
    ) -> AgentMonitorSnapshot? {
        guard let identity = resolveAuthorization(context: context),
              let sources = mapSources(payload.sources),
              let tasks = mapTasks(payload.records, identity: identity, context: context) else {
            return nil
        }
        return AgentMonitorSnapshot(
            streamID: payload.streamId,
            watermark: payload.watermark,
            earliestReplayable: payload.earliestReplayable,
            generatedAt: date(milliseconds: payload.generatedAtMs),
            sources: sources,
            tasks: tasks,
            authorizations: context.authorizations,
            connection: context.connection,
            notifications: context.notifications
        )
    }

    static func mapDelta(
        _ payload: AgentMonitorProjectionDeltaPayload,
        context: AgentMonitorProjectionMappingContext
    ) -> AgentMonitorDelta? {
        guard let identity = resolveAuthorization(context: context),
              let sources = mapSources(payload.sources),
              let tasks = mapTasks(payload.upserted, identity: identity, context: context),
              let notifications = mapNotifications(
                  payload.notifications,
                  identity: identity
              ) else {
            return nil
        }
        return AgentMonitorDelta(
            streamID: payload.streamId,
            rangeID: payload.rangeId,
            watermark: payload.watermark,
            observedAt: date(milliseconds: payload.observedAtMs),
            sources: sources,
            upsertedTasks: tasks,
            resolvedTaskIDs: payload.resolvedTaskIds,
            revokedAuthorizationIDs: [],
            connection: nil,
            notifications: notifications
        )
    }

    private static func resolveAuthorization(
        context: AgentMonitorProjectionMappingContext
    ) -> AuthorizationIdentity? {
        if context.preferredAuthorizationID != nil
            || context.preferredAuthorizationRevision != nil {
            guard let id = context.preferredAuthorizationID,
                  !id.isEmpty,
                  let revision = context.preferredAuthorizationRevision,
                  revision > 0,
                  let authorization = context.authorizations.first(where: {
                      $0.id == id && $0.revision == revision
                  }),
                  isEligibleObserverAuthorization(authorization, at: context.now) else {
                return nil
            }
            return AuthorizationIdentity(
                id: id,
                revision: revision,
                hasMetadataScope: authorization.scopes.contains(
                    AgentMonitorSafeMetadataPolicy.metadataReadScope
                ),
                hostAlias: authorization.hostAlias
            )
        }
        guard let authorization = context.authorizations.first(where: {
            isEligibleObserverAuthorization($0, at: context.now)
        }) else {
            return nil
        }
        return AuthorizationIdentity(
            id: authorization.id,
            revision: authorization.revision,
            hasMetadataScope: authorization.scopes.contains(
                AgentMonitorSafeMetadataPolicy.metadataReadScope
            ),
            hostAlias: authorization.hostAlias
        )
    }

    private static func isEligibleObserverAuthorization(
        _ authorization: AgentMonitorAuthorization,
        at now: Date
    ) -> Bool {
        !authorization.id.isEmpty
            && authorization.revision > 0
            && authorization.runtimeRole == .observer
            && authorization.direction == .hostToObserver
            && authorization.purpose == .statusProjection
            && !authorization.isRevoked
            && authorization.isValid(at: now)
    }

    private static func mapNotifications(
        _ payloads: [AgentMonitorProjectionNotificationPayload],
        identity: AuthorizationIdentity
    ) -> [AgentMonitorNotificationReference]? {
        var result: [AgentMonitorNotificationReference] = []
        result.reserveCapacity(payloads.count)
        for payload in payloads {
            guard !payload.dedupeKey.isEmpty,
                  !payload.taskId.isEmpty,
                  payload.createdAtMs > 0,
                  let kind = mapNotificationKind(payload.kind) else {
                return nil
            }
            result.append(
                AgentMonitorNotificationReference(
                    dedupeKey: payload.dedupeKey,
                    taskID: payload.taskId,
                    kind: kind,
                    createdAt: date(milliseconds: payload.createdAtMs),
                    actionable: payload.actionable,
                    authorizationID: identity.id,
                    authorizationRevision: identity.revision
                )
            )
        }
        return result
    }

    private static func mapSources(
        _ payloads: [AgentMonitorProjectionSourceHealthPayload]
    ) -> [AgentMonitorSourceHealth]? {
        var result: [AgentMonitorSourceHealth] = []
        for payload in payloads {
            guard let source = mapSource(payload.source),
                  let status = AgentMonitorSourceHealthStatus(rawValue: payload.status),
                  let confidence = mapConfidence(payload.confidence),
                  payload.observedAtMs > 0 else {
                return nil
            }
            result.append(
                AgentMonitorSourceHealth(
                    source: source,
                    status: status,
                    hostVersion: payload.hostVersion,
                    coverage: payload.coverage,
                    confidence: confidence,
                    observedAt: date(milliseconds: payload.observedAtMs),
                    detail: sourceDetail(status: status, coverage: payload.coverage)
                )
            )
        }
        return result
    }

    private static func mapTasks(
        _ payloads: [AgentMonitorProjectionTaskPayload],
        identity: AuthorizationIdentity,
        context: AgentMonitorProjectionMappingContext
    ) -> [AgentMonitorTask]? {
        struct PreparedPayload {
            let payload: AgentMonitorProjectionTaskPayload
            let source: AgentMonitorSource
            let phase: AgentMonitorPhase
            let waitReason: AgentMonitorWaitReason?
            let confidence: AgentMonitorConfidence
            let observedAt: Date
            let updatedAt: Date
            let lastProgressAt: Date
            let actionable: Bool
            let endedAt: Date?
            let projectLabel: String?
            let taskLabel: String?
            let resolvedHostAlias: String
            let sessionKey: String
        }

        let authorizationIsValid = identity.isValid(in: context.authorizations, at: context.now)
        let authorizationHostAlias = identity.hostAlias
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var prepared: [PreparedPayload] = []
        prepared.reserveCapacity(payloads.count)

        for payload in payloads {
            guard let source = mapSource(payload.source),
                  let phase = mapPhase(payload.phase),
                  case .valid(let waitReason) = mapWaitReason(payload.waitReason),
                  let confidence = mapConfidence(payload.confidence),
                  payload.observedAtMs > 0,
                  payload.updatedAtMs > 0,
                  payload.observedAtMs <= payload.updatedAtMs,
                  payload.lastProgressAtMs <= payload.updatedAtMs else {
                return nil
            }
            let observedAt = date(milliseconds: payload.observedAtMs)
            let updatedAt = date(milliseconds: payload.updatedAtMs)
            let lastProgressAt = date(milliseconds: payload.lastProgressAtMs)
            let actionable = payload.actionable
                && phase.isWaitingForAction
                && authorizationIsValid
            let endedAt: Date? = switch phase {
            case .completed, .failed, .cancelled, .limited:
                updatedAt
            default:
                nil
            }
            guard case .valid(let projectLabel, let taskLabel) = mapTaskLabels(
                payload,
                identity: identity,
                context: context
            ) else {
                return nil
            }
            let resolvedHostAlias = authorizationHostAlias.isEmpty
                ? payload.hostAlias
                : authorizationHostAlias
            let sessionKey = "\(resolvedHostAlias)|\(source.rawValue)|\(payload.sessionAlias)"
            prepared.append(
                PreparedPayload(
                    payload: payload,
                    source: source,
                    phase: phase,
                    waitReason: waitReason,
                    confidence: confidence,
                    observedAt: observedAt,
                    updatedAt: updatedAt,
                    lastProgressAt: lastProgressAt,
                    actionable: actionable,
                    endedAt: endedAt,
                    projectLabel: projectLabel,
                    taskLabel: taskLabel,
                    resolvedHostAlias: resolvedHostAlias,
                    sessionKey: sessionKey
                )
            )
        }

        // Assign real sequential turn numbers per session (honoring explicit encoded turn numbers
        // from adapters and chronological order when a session has multiple turns in the same snapshot).
        var groupedIndices: [String: [Int]] = [:]
        for index in prepared.indices {
            groupedIndices[prepared[index].sessionKey, default: []].append(index)
        }
        var turnByPayloadIndex: [Int: AgentMonitorTurn] = [:]
        var sessionTurnsByKey: [String: [AgentMonitorTurn]] = [:]

        for (sessionKey, indices) in groupedIndices {
            let chronological = indices.sorted { lhs, rhs in
                let a = prepared[lhs]
                let b = prepared[rhs]
                if a.observedAt != b.observedAt {
                    return a.observedAt < b.observedAt
                }
                if a.updatedAt != b.updatedAt {
                    return a.updatedAt < b.updatedAt
                }
                return a.payload.taskId < b.payload.taskId
            }
            var sessionTurns: [AgentMonitorTurn] = []
            var nextNumber = 1
            for idx in chronological {
                let item = prepared[idx]
                let explicit = AgentMonitorTurnNumberCodec.decodeTurnNumber(from: item.payload.turnId)
                let number = max(explicit ?? nextNumber, nextNumber)
                nextNumber = number + 1
                let turn = AgentMonitorTurn(
                    id: item.payload.turnId,
                    number: number,
                    phase: item.phase,
                    waitReason: item.waitReason,
                    startedAt: item.observedAt,
                    endedAt: item.endedAt,
                    confidence: item.confidence
                )
                turnByPayloadIndex[idx] = turn
                if let existingIdx = sessionTurns.firstIndex(where: { $0.id == turn.id }) {
                    sessionTurns[existingIdx] = turn
                } else {
                    sessionTurns.append(turn)
                }
            }
            sessionTurnsByKey[sessionKey] = sessionTurns
        }

        var result: [AgentMonitorTask] = []
        result.reserveCapacity(prepared.count)
        for (index, item) in prepared.enumerated() {
            let ownTurn = turnByPayloadIndex[index]!
            let sessionTurns = sessionTurnsByKey[item.sessionKey] ?? [ownTurn]
            let timeline = AgentMonitorTimelineEvent(
                id: "\(item.payload.taskId):\(item.payload.updatedAtMs):phase",
                timestamp: item.updatedAt,
                kind: .phaseChanged,
                phase: item.phase,
                waitReason: item.waitReason,
                confidence: item.confidence
            )
            result.append(
                AgentMonitorTask(
                    id: item.payload.taskId,
                    source: item.source,
                    hostAlias: item.resolvedHostAlias,
                    projectAlias: item.payload.projectAlias,
                    sessionAlias: item.payload.sessionAlias,
                    phase: item.phase,
                    waitReason: item.waitReason,
                    confidence: item.confidence,
                    coverage: item.payload.coverage,
                    observedAt: item.observedAt,
                    updatedAt: item.updatedAt,
                    lastProgressAt: item.lastProgressAt,
                    actionable: item.actionable,
                    stale: item.payload.stale,
                    resolution: .active,
                    authorizationID: identity.id,
                    authorizationRevision: identity.revision,
                    turns: sessionTurns.isEmpty ? [ownTurn] : sessionTurns,
                    timeline: [timeline],
                    projectLabel: item.projectLabel,
                    taskLabel: item.taskLabel
                )
            )
        }
        return result
    }

    private enum TaskLabelMapping {
        case valid(projectLabel: String?, taskLabel: String?)
        case invalid
    }

    private static func mapTaskLabels(
        _ payload: AgentMonitorProjectionTaskPayload,
        identity: AuthorizationIdentity,
        context: AgentMonitorProjectionMappingContext
    ) -> TaskLabelMapping {
        let projectResult = AgentMonitorCodexMetadataStore.validateDisplayLabel(
            payload.projectLabel
        )
        let taskResult = AgentMonitorCodexMetadataStore.validateDisplayLabel(
            payload.taskLabel
        )

        let projectLabel: String?
        switch projectResult {
        case .absent:
            projectLabel = nil
        case .valid(let value):
            projectLabel = value
        case .invalid:
            return .invalid
        }

        let taskLabel: String?
        switch taskResult {
        case .absent:
            taskLabel = nil
        case .valid(let value):
            taskLabel = value
        case .invalid:
            return .invalid
        }

        if projectLabel != nil || taskLabel != nil {
            guard context.allowsSafeMetadata, identity.hasMetadataScope else {
                return .invalid
            }
        }
        return .valid(projectLabel: projectLabel, taskLabel: taskLabel)
    }

    private static func mapSource(_ value: String) -> AgentMonitorSource? {
        switch value {
        case "codex": return .codex
        case "orca": return .orca
        case "claude": return .claudeCode
        case "antigravity": return .antigravity
        case "zcode": return .zcode
        case "minimax_code": return .minimaxCode
        case "kimi_code": return .kimiCode
        case "cursor": return .cursor
        case "deepseek_harness": return .deepseekHarness
        case "workbuddy": return .workbuddy
        case "codebuddy": return .codebuddy
        case "trae": return .trae
        case "t3_code": return .t3Code
        case "gemini": return .gemini
        default: return nil
        }
    }

    private static func mapConfidence(_ value: String) -> AgentMonitorConfidence? {
        switch value {
        case "confirmed": return .confirmed
        case "reported": return .reported
        case "inferred": return .inferred
        case "unknown": return .unknown
        default: return nil
        }
    }

    private static func mapNotificationKind(
        _ value: String
    ) -> AgentMonitorNotificationKind? {
        switch value {
        case "waiting": return .waiting
        case "completed": return .completed
        case "failed": return .failed
        case "limited": return .limited
        case "needs_review": return .needsReview
        default: return nil
        }
    }

    private static func mapPhase(_ value: String) -> AgentMonitorPhase? {
        switch value {
        case "loaded": return .loaded
        case "running": return .running
        case "waiting_approval": return .waitingApproval
        case "waiting_input": return .waitingInput
        case "background": return .background
        case "completed": return .completed
        case "failed": return .failed
        case "cancelled": return .cancelled
        case "limited": return .limited
        case "stopped_unconfirmed": return .stoppedUnconfirmed
        case "unknown": return .unknown
        default: return nil
        }
    }

    private enum WaitReasonParse {
        case valid(AgentMonitorWaitReason?)
        case invalid
    }

    private static func mapWaitReason(_ value: String) -> WaitReasonParse {
        switch value {
        case "unspecified": return .valid(nil)
        case "approval": return .valid(.approval)
        case "user_input": return .valid(.userInput)
        case "network": return .valid(.network)
        case "host_limitation": return .valid(.hostLimitation)
        case "unknown": return .valid(.unknown)
        default: return .invalid
        }
    }

    private static func sourceDetail(
        status: AgentMonitorSourceHealthStatus,
        coverage: String
    ) -> String {
        switch status {
        case .ok:
            return "只读状态来源可用：\(coverage)"
        case .degraded:
            return "来源受限，未推断缺失状态：\(coverage)"
        case .offline:
            return "来源离线，保留最近已知状态：\(coverage)"
        case .unsupported:
            return "来源当前不支持：\(coverage)"
        case .unknown:
            return "来源状态未知：\(coverage)"
        }
    }

    private static func date(milliseconds: UInt64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1_000)
    }
}
