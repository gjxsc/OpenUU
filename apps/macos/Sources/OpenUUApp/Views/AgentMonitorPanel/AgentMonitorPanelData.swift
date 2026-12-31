import CoreGraphics
import Foundation

enum AgentMonitorProjectionCopy {
    struct TaskEmptyStateContext: Equatable, Sendable {
        let hasFilters: Bool
        let hasRuntimeObservation: Bool
        let hostReady: Bool
        let observerReady: Bool
        let hasProjectionStream: Bool
        let hasTasks: Bool
    }

    static let capabilitySummary = "当前版本已接入真实握手、订阅审批/拒绝、授权持久化与撤销、观察端连接、状态读取，以及 Codex JSONL 只读采集与 Snapshot/Delta 投影解码；其他来源的生产采集仍待接入，不展示样例或虚构任务。"

    static let projectionWaitingWatermark = "等待首帧真实任务投影"

    static func taskEmptyStateMessage(
        _ context: TaskEmptyStateContext
    ) -> String {
        if context.hasFilters {
            return "调整来源、未读或搜索条件；搜索只匹配脱敏别名与状态。"
        }
        if context.hasProjectionStream {
            if context.hasTasks {
                return "真实任务快照已接入；当前分组暂无可显示任务，可切换分组查看。不会展示样例或虚构任务。"
            }
            return "真实任务投影已接入，当前未发现可显示任务；请确认远端已完全重启并运行支持任务投影的版本，且已开启 Coding 模式。不会展示样例或虚构任务。"
        }
        if context.hasRuntimeObservation {
            if context.observerReady {
                return "本机任务投影解码已就绪，正在等待远端首帧；请确认远端已完全退出并重新打开 OpenUU，且运行 r6 或更新版本。不会展示样例或虚构任务。"
            }
            if context.hostReady {
                return "本机 Codex JSONL 只读采集已就绪，等待真实任务；当前未发现可显示任务。不会展示样例或虚构任务。"
            }
            return "真实握手、授权、Codex JSONL 只读采集与任务投影解码已接入；等待连接、授权或真实任务。不会展示样例或虚构任务。"
        }
        return "新的脱敏投影到达后会出现在这里；不会推测缺失状态或展示样例。"
    }
}

// MARK: - Sources & Health

enum AgentMonitorSource: String, CaseIterable, Codable, Identifiable, Sendable {
    case codex
    case orca
    case claudeCode = "claude"
    case antigravity
    case zcode
    case minimaxCode = "minimax_code"
    case kimiCode = "kimi_code"
    case cursor
    case deepseekHarness = "deepseek_harness"
    case workbuddy
    case codebuddy
    case trae
    case t3Code = "t3_code"
    case gemini

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .codex: return "Codex"
        case .orca: return "Orca"
        case .claudeCode: return "Claude Code"
        case .antigravity: return "Antigravity"
        case .zcode: return "ZCode"
        case .minimaxCode: return "MiniMax Code"
        case .kimiCode: return "Kimi Code"
        case .cursor: return "Cursor"
        case .deepseekHarness: return "DeepSeek Harness"
        case .workbuddy: return "WorkBuddy"
        case .codebuddy: return "CodeBuddy"
        case .trae: return "TRAE"
        case .t3Code: return "T3 Code"
        case .gemini: return "Gemini"
        }
    }

    var symbolName: String {
        switch self {
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .orca: return "sparkles"
        case .claudeCode: return "text.bubble"
        case .antigravity: return "arrow.up.circle"
        case .zcode: return "terminal"
        case .minimaxCode: return "waveform.path.ecg"
        case .kimiCode: return "moon.stars"
        case .cursor: return "cursorarrow.rays"
        case .deepseekHarness: return "brain"
        case .workbuddy: return "person.2"
        case .codebuddy: return "bubble.left.and.bubble.right"
        case .trae: return "paperplane"
        case .t3Code: return "cube"
        case .gemini: return "sparkle"
        }
    }

    /// CLI-only sources may be considered started when they have an active
    /// session in the recent activity window; GUI sources rely on the remote
    /// OpenUU running-app list instead.
    var isCLIOnly: Bool {
        switch self {
        case .kimiCode, .deepseekHarness, .codebuddy, .t3Code:
            return true
        default:
            return false
        }
    }
}

enum AgentMonitorSourceHealthStatus: String, Codable, Sendable {
    case ok
    case degraded
    case offline
    case unsupported
    case unknown

    var displayName: String {
        switch self {
        case .ok: return "正常"
        case .degraded: return "受限"
        case .offline: return "离线"
        case .unsupported: return "不支持"
        case .unknown: return "未知"
        }
    }

    var symbolName: String {
        switch self {
        case .ok: return "checkmark.circle.fill"
        case .degraded: return "exclamationmark.triangle.fill"
        case .offline: return "wifi.slash"
        case .unsupported: return "nosign"
        case .unknown: return "questionmark.circle"
        }
    }

    var isAvailable: Bool {
        self == .ok || self == .degraded
    }
}

enum AgentMonitorConfidence: String, Codable, Sendable {
    case confirmed
    case reported
    case inferred
    case unknown

    var displayName: String {
        switch self {
        case .confirmed: return "已确认"
        case .reported: return "来源报告"
        case .inferred: return "推断"
        case .unknown: return "未知"
        }
    }
}

struct AgentMonitorSourceHealth: Identifiable, Codable, Equatable, Sendable {
    let source: AgentMonitorSource
    let status: AgentMonitorSourceHealthStatus
    let hostVersion: String
    let coverage: String
    let confidence: AgentMonitorConfidence
    let observedAt: Date
    let detail: String

    var id: String { source.rawValue }
}

struct AgentMonitorSourceCoverageSummary: Equatable, Sendable {
    let items: [AgentMonitorSourceHealth]
    let generatedAt: Date

    var availableCount: Int {
        items.filter { $0.status.isAvailable }.count
    }

    var offlineCount: Int {
        items.filter { $0.status == .offline }.count
    }

    var degradedCount: Int {
        items.filter { $0.status == .degraded }.count
    }

    var unsupportedCount: Int {
        items.filter { $0.status == .unsupported }.count
    }

    var unknownCount: Int {
        items.filter { $0.status == .unknown }.count
    }

    var summaryText: String {
        "\(availableCount) / \(items.count) 来源可用"
    }
}

enum AgentMonitorSourceCoverage {
    /// Guarantees that the UI always presents every supported source, marking
    /// missing reports as unknown instead of guessing health or completion.
    static func normalized(
        _ reported: [AgentMonitorSourceHealth],
        generatedAt: Date
    ) -> [AgentMonitorSourceHealth] {
        AgentMonitorSource.allCases.map { source in
            if let existing = reported.first(where: { $0.source == source }) {
                return existing
            }
            return AgentMonitorSourceHealth(
                source: source,
                status: .unknown,
                hostVersion: "—",
                coverage: "尚未收到该来源的任务状态投影",
                confidence: .unknown,
                observedAt: generatedAt,
                detail: "无来源报告；不会推断任务完成或失败"
            )
        }
    }
}

// MARK: - Runtime FFI Payloads

enum AgentMonitorRuntimeRole: String, Codable, Equatable, Sendable {
    case host
    case observer

    var displayName: String {
        switch self {
        case .host: return "本机 Host"
        case .observer: return "观察端"
        }
    }
}

struct AgentMonitorRuntimeStatus: Codable, Equatable, Sendable {
    let connected: Bool
    let localDeviceID: String?
    let peerDeviceID: String?
    let subscriptionID: String
    let logicalOpen: Bool
    let authorized: Bool
    let grantState: String
    let grantID: String?
    let grantRevision: Int?
    let grantExpiresAtMS: Int?
    let grantRevokedAtMS: Int?
    let helloReceived: Bool
    let helloAckAccepted: Bool
    let pendingSubscription: Bool
    let hostGeneration: Int
    let outboxPending: Int
    let negotiatedVersion: Int?
    let negotiatedFeatures: Int?
    let linkMode: String?
    let linkTransport: String?
    let rttMS: Int?
    let physicalLAN: Bool?
    let hostAgentEnabled: Bool

    private enum CodingKeys: String, CodingKey {
        case connected
        case localDeviceID = "local_device_id"
        case peerDeviceID = "peer_device_id"
        case subscriptionID = "subscription_id"
        case logicalOpen = "logical_open"
        case authorized
        case grantState = "grant_state"
        case grantID = "grant_id"
        case grantRevision = "grant_revision"
        case grantExpiresAtMS = "grant_expires_at_ms"
        case grantRevokedAtMS = "grant_revoked_at_ms"
        case helloReceived = "hello_received"
        case helloAckAccepted = "hello_ack_accepted"
        case pendingSubscription = "pending_subscription"
        case hostGeneration = "host_generation"
        case outboxPending = "outbox_pending"
        case negotiatedVersion = "negotiated_version"
        case negotiatedFeatures = "negotiated_features"
        case linkMode = "link_mode"
        case linkTransport = "link_transport"
        case rttMS = "rtt_ms"
        case physicalLAN = "physical_lan"
        case hostAgentEnabled = "host_agent_enabled"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        connected = try container.decodeIfPresent(Bool.self, forKey: .connected) ?? false
        localDeviceID = try container.decodeIfPresent(String.self, forKey: .localDeviceID)
        peerDeviceID = try container.decodeIfPresent(String.self, forKey: .peerDeviceID)
        subscriptionID = try container.decodeIfPresent(String.self, forKey: .subscriptionID) ?? ""
        logicalOpen = try container.decodeIfPresent(Bool.self, forKey: .logicalOpen) ?? false
        authorized = try container.decodeIfPresent(Bool.self, forKey: .authorized) ?? false
        grantState = try container.decodeIfPresent(String.self, forKey: .grantState) ?? "none"
        grantID = try container.decodeIfPresent(String.self, forKey: .grantID)
        grantRevision = try container.decodeIfPresent(Int.self, forKey: .grantRevision)
        grantExpiresAtMS = try container.decodeIfPresent(Int.self, forKey: .grantExpiresAtMS)
        grantRevokedAtMS = try container.decodeIfPresent(Int.self, forKey: .grantRevokedAtMS)
        helloReceived = try container.decodeIfPresent(Bool.self, forKey: .helloReceived) ?? false
        helloAckAccepted = try container.decodeIfPresent(Bool.self, forKey: .helloAckAccepted) ?? false
        pendingSubscription = try container.decodeIfPresent(Bool.self, forKey: .pendingSubscription) ?? false
        hostGeneration = try container.decodeIfPresent(Int.self, forKey: .hostGeneration) ?? 0
        outboxPending = try container.decodeIfPresent(Int.self, forKey: .outboxPending) ?? 0
        negotiatedVersion = try container.decodeIfPresent(Int.self, forKey: .negotiatedVersion)
        negotiatedFeatures = try container.decodeIfPresent(Int.self, forKey: .negotiatedFeatures)
        linkMode = try container.decodeIfPresent(String.self, forKey: .linkMode)
        linkTransport = try container.decodeIfPresent(String.self, forKey: .linkTransport)
        rttMS = try container.decodeIfPresent(Int.self, forKey: .rttMS)
        physicalLAN = try container.decodeIfPresent(Bool.self, forKey: .physicalLAN)
        hostAgentEnabled = try container.decodeIfPresent(Bool.self, forKey: .hostAgentEnabled) ?? false
    }
}

struct AgentMonitorGrantRecordPayload: Codable, Equatable, Sendable {
    let grantID: String
    let subjectDeviceID: String
    let issuerDeviceID: String
    let direction: String
    let purpose: String
    let revision: Int
    let issuedAtMS: Int
    let expiresAtMS: Int
    let scopes: [String]
    let status: String
    let revokedAtMS: Int?
    let revokeReason: String?
    let hostGeneration: Int

    private enum CodingKeys: String, CodingKey {
        case grantID = "grant_id"
        case subjectDeviceID = "subject_device_id"
        case issuerDeviceID = "issuer_device_id"
        case direction
        case purpose
        case revision
        case issuedAtMS = "issued_at_ms"
        case expiresAtMS = "expires_at_ms"
        case scopes
        case status
        case revokedAtMS = "revoked_at_ms"
        case revokeReason = "revoke_reason"
        case hostGeneration = "host_generation"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        grantID = try container.decodeIfPresent(String.self, forKey: .grantID) ?? ""
        subjectDeviceID = try container.decodeIfPresent(String.self, forKey: .subjectDeviceID) ?? ""
        issuerDeviceID = try container.decodeIfPresent(String.self, forKey: .issuerDeviceID) ?? ""
        direction = try container.decodeIfPresent(String.self, forKey: .direction) ?? ""
        purpose = try container.decodeIfPresent(String.self, forKey: .purpose) ?? ""
        revision = try container.decodeIfPresent(Int.self, forKey: .revision) ?? 0
        issuedAtMS = try container.decodeIfPresent(Int.self, forKey: .issuedAtMS) ?? 0
        expiresAtMS = try container.decodeIfPresent(Int.self, forKey: .expiresAtMS) ?? 0
        scopes = try container.decodeIfPresent([String].self, forKey: .scopes) ?? []
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "revoked"
        revokedAtMS = try container.decodeIfPresent(Int.self, forKey: .revokedAtMS)
        revokeReason = try container.decodeIfPresent(String.self, forKey: .revokeReason)
        hostGeneration = try container.decodeIfPresent(Int.self, forKey: .hostGeneration) ?? 0
    }
}

struct AgentMonitorGrantsPayload: Codable, Equatable, Sendable {
    let hostGeneration: Int
    let localDeviceID: String?
    let grants: [AgentMonitorGrantRecordPayload]

    private enum CodingKeys: String, CodingKey {
        case hostGeneration = "host_generation"
        case localDeviceID = "local_device_id"
        case grants
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hostGeneration = try container.decodeIfPresent(Int.self, forKey: .hostGeneration) ?? 0
        localDeviceID = try container.decodeIfPresent(String.self, forKey: .localDeviceID)
        grants = try container.decodeIfPresent([AgentMonitorGrantRecordPayload].self, forKey: .grants) ?? []
    }
}

struct AgentMonitorPendingSubscription: Codable, Equatable, Sendable {
    let pending: Bool
    let subjectDeviceID: String
    let supportedSourcesMask: Int
    let scopes: [String]
    let expectedRevision: Int
    let expiresAtMS: Int?
    let direction: String
    let purpose: String
    let codingMode: Bool

    private enum CodingKeys: String, CodingKey {
        case pending
        case subjectDeviceID = "subject_device_id"
        case supportedSourcesMask = "supported_sources_mask"
        case scopes
        case expectedRevision = "expected_revision"
        case expiresAtMS = "expires_at_ms"
        case direction
        case purpose
        case codingMode = "coding_mode"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pending = try container.decodeIfPresent(Bool.self, forKey: .pending) ?? true
        subjectDeviceID = try container.decodeIfPresent(String.self, forKey: .subjectDeviceID) ?? ""
        supportedSourcesMask = try container.decodeIfPresent(Int.self, forKey: .supportedSourcesMask) ?? 0
        scopes = try container.decodeIfPresent([String].self, forKey: .scopes) ?? []
        expectedRevision = try container.decodeIfPresent(Int.self, forKey: .expectedRevision) ?? 0
        expiresAtMS = try container.decodeIfPresent(Int.self, forKey: .expiresAtMS)
        direction = try container.decodeIfPresent(String.self, forKey: .direction) ?? ""
        purpose = try container.decodeIfPresent(String.self, forKey: .purpose) ?? ""
        codingMode = try container.decodeIfPresent(Bool.self, forKey: .codingMode) ?? false
    }

    var subjectAlias: String {
        AgentMonitorRuntimeAlias.device(subjectDeviceID)
    }

    var scopeSummary: String {
        scopes.isEmpty ? "未声明范围" : scopes.joined(separator: "、")
    }

    var sourceSummary: String {
        let names = AgentMonitorSource.allCases.enumerated().compactMap { index, source in
            (supportedSourcesMask & (1 << index)) != 0 ? source.displayName : nil
        }
        return names.isEmpty ? "来源掩码未声明" : names.joined(separator: "、")
    }

    var expiresAt: Date? {
        expiresAtMS.map { Date(timeIntervalSince1970: TimeInterval($0) / 1_000) }
    }

    func isExpired(at now: Date) -> Bool {
        guard let expiresAt else {
            return false
        }
        return now >= expiresAt
    }
}

struct AgentMonitorRuntimeObservation: Codable, Equatable, Sendable {
    let role: AgentMonitorRuntimeRole
    let status: AgentMonitorRuntimeStatus
    let observedAt: Date
}

struct AgentMonitorObserverConnectionRequest: Equatable, Sendable {
    let target: String
    let port: UInt16
    let pin: String
    let subscriptionID: String
}

struct AgentMonitorRuntimeActionResult: Equatable, Sendable {
    let succeeded: Bool
    let message: String

    static func success(_ message: String) -> AgentMonitorRuntimeActionResult {
        AgentMonitorRuntimeActionResult(succeeded: true, message: message)
    }

    static func failure(_ message: String) -> AgentMonitorRuntimeActionResult {
        AgentMonitorRuntimeActionResult(succeeded: false, message: message)
    }
}

struct AgentMonitorFrameEnvelope: Codable, Equatable, Sendable {
    let protocolVersion: Int?
    let frameID: String?
    let sequence: UInt64?
    let subscriptionID: String?
    let frameTag: Int
    let frameProtobufB64: String?

    private enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case frameID = "frame_id"
        case sequence
        case subscriptionID = "subscription_id"
        case frameTag = "frame_tag"
        case frameProtobufB64 = "frame_protobuf_b64"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = try container.decodeIfPresent(Int.self, forKey: .protocolVersion)
        frameID = try container.decodeIfPresent(String.self, forKey: .frameID)
        sequence = try container.decodeIfPresent(UInt64.self, forKey: .sequence)
        subscriptionID = try container.decodeIfPresent(String.self, forKey: .subscriptionID)
        frameTag = try container.decode(Int.self, forKey: .frameTag)
        frameProtobufB64 = try container.decodeIfPresent(String.self, forKey: .frameProtobufB64)
    }
}

enum AgentMonitorRuntimePayloadCodec {
    static func decodeStatus(_ json: String?) -> AgentMonitorRuntimeStatus? {
        decode(AgentMonitorRuntimeStatus.self, from: json)
    }

    static func decodeGrants(_ json: String?) -> AgentMonitorGrantsPayload? {
        decode(AgentMonitorGrantsPayload.self, from: json)
    }

    static func decodePending(_ json: String?) -> AgentMonitorPendingSubscription? {
        decode(AgentMonitorPendingSubscription.self, from: json)
    }

    static func decodeFrame(_ json: String) -> AgentMonitorFrameEnvelope? {
        decode(AgentMonitorFrameEnvelope.self, from: json)
    }

    private static func decode<T: Decodable>(_ type: T.Type, from json: String?) -> T? {
        guard let json,
              let data = json.data(using: .utf8),
              !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return try? JSONDecoder().decode(type, from: data)
    }
}

enum AgentMonitorRuntimeAlias {
    static func device(_ deviceID: String) -> String {
        let trimmed = deviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "设备（ID 未报告）"
        }
        return "设备 \(trimmed.prefix(8))"
    }

    static func host(_ deviceID: String) -> String {
        let trimmed = deviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "主机（ID 未报告）"
        }
        return "主机 \(trimmed.prefix(8))"
    }
}

// MARK: - Tasks, Phases & Timeline

enum AgentMonitorWaitReason: String, Codable, Sendable {
    case approval
    case userInput
    case network
    case hostLimitation
    case unknown

    var displayName: String {
        switch self {
        case .approval: return "等待批准"
        case .userInput: return "等待回复"
        case .network: return "等待网络"
        case .hostLimitation: return "宿主受限"
        case .unknown: return "等待原因未知"
        }
    }
}

enum AgentMonitorTaskGroup: String, CaseIterable, Codable, Identifiable, Sendable {
    case all
    case pending
    case abnormal
    case running
    case ended

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .all: return "全部"
        case .pending: return "待处理"
        case .abnormal: return "异常"
        case .running: return "运行中"
        case .ended: return "已结束"
        }
    }

    var symbolName: String {
        switch self {
        case .all: return "list.bullet"
        case .pending: return "bell.badge"
        case .abnormal: return "exclamationmark.triangle"
        case .running: return "play.circle"
        case .ended: return "checkmark.circle"
        }
    }

    func includes(_ taskGroup: AgentMonitorTaskGroup) -> Bool {
        self == .all || self == taskGroup
    }
}

enum AgentMonitorPhase: String, Codable, Sendable {
    case loaded
    case running
    case waitingApproval
    case waitingInput
    case background
    case completed
    case failed
    case cancelled
    case limited
    case stoppedUnconfirmed
    case unknown

    var displayName: String {
        switch self {
        case .loaded: return "已载入"
        case .running: return "运行中"
        case .waitingApproval: return "等待批准"
        case .waitingInput: return "等待回复"
        case .background: return "后台任务"
        case .completed: return "已完成"
        case .failed: return "失败"
        case .cancelled: return "已取消"
        case .limited: return "受限"
        case .stoppedUnconfirmed: return "停止未确认"
        case .unknown: return "状态未知"
        }
    }

    var symbolName: String {
        switch self {
        case .loaded: return "tray.and.arrow.down"
        case .running: return "play.circle.fill"
        case .waitingApproval, .waitingInput: return "hand.raised.circle.fill"
        case .background: return "clock.arrow.circlepath"
        case .completed: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon.fill"
        case .cancelled: return "minus.circle.fill"
        case .limited: return "gauge.with.dots.needle.33percent"
        case .stoppedUnconfirmed: return "questionmark.circle.fill"
        case .unknown: return "questionmark.circle"
        }
    }

    var isWaitingForAction: Bool {
        self == .waitingApproval || self == .waitingInput
    }

    var isInProgressForCompletionNotification: Bool {
        switch self {
        case .loaded, .running, .waitingApproval, .waitingInput, .background:
            return true
        case .completed, .failed, .cancelled, .limited, .stoppedUnconfirmed, .unknown:
            return false
        }
    }

    var group: AgentMonitorTaskGroup {
        switch self {
        case .waitingApproval, .waitingInput:
            return .pending
        case .failed, .cancelled, .limited, .stoppedUnconfirmed, .unknown:
            return .abnormal
        case .loaded, .running, .background:
            return .running
        case .completed:
            return .ended
        }
    }
}

enum AgentMonitorTaskResolution: String, Codable, Sendable {
    case active
    case resolved
    case revoked

    var displayName: String {
        switch self {
        case .active: return "有效"
        case .resolved: return "已解决"
        case .revoked: return "已撤销"
        }
    }
}

enum AgentMonitorTaskLocalAction: String, CaseIterable, Sendable {
    case muteTask
    case markRead

    var displayName: String {
        switch self {
        case .muteTask: return "静音此任务"
        case .markRead: return "标为已读"
        }
    }
}

struct AgentMonitorTurn: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let number: Int
    let phase: AgentMonitorPhase
    let waitReason: AgentMonitorWaitReason?
    let startedAt: Date
    let endedAt: Date?
    let confidence: AgentMonitorConfidence

    func duration(at now: Date) -> TimeInterval {
        max(0, (endedAt ?? now).timeIntervalSince(startedAt))
    }
}

struct AgentMonitorTimelineEvent: Identifiable, Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case phaseChanged
        case waitStarted
        case progress
        case sourceReported
        case needsReview
    }

    let id: String
    let timestamp: Date
    let kind: Kind
    let phase: AgentMonitorPhase?
    let waitReason: AgentMonitorWaitReason?
    let confidence: AgentMonitorConfidence

    var title: String {
        switch kind {
        case .phaseChanged:
            if let phase {
                return "阶段更新为“\(phase.displayName)”"
            }
            return "阶段更新"
        case .waitStarted:
            return waitReason?.displayName ?? "进入等待状态"
        case .progress:
            return "检测到进展类别更新"
        case .sourceReported:
            return "来源报告状态变化"
        case .needsReview:
            return "20 分钟无明确进展，需要复查"
        }
    }
}

struct AgentMonitorTask: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let source: AgentMonitorSource
    let hostAlias: String
    let projectAlias: String
    let sessionAlias: String
    let phase: AgentMonitorPhase
    let waitReason: AgentMonitorWaitReason?
    let confidence: AgentMonitorConfidence
    let coverage: String
    let observedAt: Date
    let updatedAt: Date
    let lastProgressAt: Date
    var actionable: Bool
    let stale: Bool
    var resolution: AgentMonitorTaskResolution
    let authorizationID: String
    let authorizationRevision: Int
    var turns: [AgentMonitorTurn]
    var timeline: [AgentMonitorTimelineEvent]
    var projectLabel: String? = nil
    var taskLabel: String? = nil

    var group: AgentMonitorTaskGroup {
        switch resolution {
        case .resolved, .revoked:
            return .ended
        case .active:
            return phase.group
        }
    }

    var displayProjectName: String {
        if case .valid(let label) = AgentMonitorCodexMetadataStore.validateDisplayLabel(
            projectLabel
        ) {
            return label
        }
        return projectAlias
    }

    var displayTaskName: String {
        if case .valid(let label) = AgentMonitorCodexMetadataStore.validateDisplayLabel(
            taskLabel
        ) {
            return label
        }
        return sessionAlias
    }

    var title: String {
        "\(displayProjectName) · \(displayTaskName)"
    }

    var isActionableCandidate: Bool {
        resolution == .active && actionable && phase.isWaitingForAction
    }

    func needsReview(at now: Date) -> Bool {
        if stale {
            return true
        }
        guard resolution == .active else {
            return false
        }
        switch phase {
        case .completed, .failed, .cancelled:
            return false
        default:
            return now.timeIntervalSince(lastProgressAt) >= 20 * 60
        }
    }

    func supportedLocalActions(isUnread: Bool) -> [AgentMonitorTaskLocalAction] {
        guard resolution == .active else {
            return []
        }
        var actions: [AgentMonitorTaskLocalAction] = [.muteTask]
        if isUnread {
            actions.append(.markRead)
        }
        return actions
    }
}

// MARK: - Native System Notification Events

enum AgentMonitorSystemNotificationKind: String, Equatable, Sendable {
    case waitingApproval
    case waitingInput
    case completed

    var stateLabel: String {
        switch self {
        case .waitingApproval:
            return "待审核"
        case .waitingInput:
            return "等待回复"
        case .completed:
            return "已完成"
        }
    }
}

struct AgentMonitorSystemNotificationEvent: Equatable, Sendable {
    let dedupeKey: String
    let kind: AgentMonitorSystemNotificationKind
    let taskID: String
    let hostKey: String
    let hostDisplayName: String
    let source: AgentMonitorSource
    let projectName: String
    let sessionName: String
    let detailSummary: String?
    let observedAt: Date

    var notificationTitle: String {
        "\(source.displayName) · \(kind.stateLabel)"
    }

    var notificationSubtitle: String {
        let trimmedHost = hostDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedHost.isEmpty {
            return "项目：\(projectName) · \(trimmedHost)"
        }
        return "项目：\(projectName)"
    }

    var notificationBody: String {
        let base = "\(source.displayName)｜项目「\(projectName)」｜会话「\(sessionName)」\(kind.stateLabel)"
        if kind == .completed {
            return base
        }
        if let detail = detailSummary?.trimmingCharacters(in: .whitespacesAndNewlines),
           !detail.isEmpty {
            return "\(base)｜内容：\(detail)"
        }
        return "\(base)｜请前往查看"
    }
}

// MARK: - Turn Number Wire Codec

enum AgentMonitorTurnNumberCodec {
    static func encode(turnNumber: Int, digest: String) -> String {
        guard turnNumber > 0 else {
            return "turn:\(digest)"
        }
        return "turn:n\(turnNumber):\(digest)"
    }

    static func decodeTurnNumber(from turnID: String) -> Int? {
        let trimmed = turnID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        if trimmed.hasPrefix("turn:n") {
            let rest = trimmed.dropFirst("turn:n".count)
            if let colon = rest.firstIndex(of: ":") {
                let digits = rest[..<colon]
                if let value = Int(digits), value > 0, value <= 10_000 {
                    return value
                }
            }
        }
        if trimmed.hasPrefix("turn-") {
            let tail = trimmed.dropFirst("turn-".count)
            if let value = Int(tail), value > 0, value <= 10_000 {
                return value
            }
        }
        return nil
    }
}

// MARK: - Agent Monitor Notepad (Project & Session Scoped, Host-Synced)

enum AgentMonitorNoteScope: String, Codable, Equatable, Sendable, CaseIterable, Identifiable {
    case general
    case project
    case session

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .general: return "未关联"
        case .project: return "项目"
        case .session: return "会话"
        }
    }

    var symbolName: String {
        switch self {
        case .general: return "note.text"
        case .project: return "folder"
        case .session: return "bubble.left.and.text.bubble.right"
        }
    }
}

enum AgentMonitorNoteFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case active
    case completed

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .all: return "全部"
        case .active: return "进行中"
        case .completed: return "已完成"
        }
    }
}

struct AgentMonitorNote: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let hostKey: String
    let hostDeviceID: String?
    let hostDisplayName: String
    let scope: AgentMonitorNoteScope
    let source: AgentMonitorSource?
    let projectName: String
    let sessionName: String?
    let taskID: String?
    var title: String
    var content: String
    var isCompleted: Bool
    var completedAt: Date?
    let createdAt: Date
    var updatedAt: Date
    var syncedToHostAt: Date?

    init(
        id: String = "note-\(UUID().uuidString.lowercased())",
        hostKey: String,
        hostDeviceID: String? = nil,
        hostDisplayName: String,
        scope: AgentMonitorNoteScope,
        source: AgentMonitorSource? = nil,
        projectName: String,
        sessionName: String? = nil,
        taskID: String? = nil,
        title: String,
        content: String,
        isCompleted: Bool = false,
        completedAt: Date? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        syncedToHostAt: Date? = nil
    ) {
        self.id = id
        self.hostKey = hostKey
        self.hostDeviceID = hostDeviceID
        self.hostDisplayName = hostDisplayName
        self.scope = scope
        self.source = source
        self.projectName = projectName
        self.sessionName = sessionName
        self.taskID = taskID
        self.title = title
        self.content = content
        self.isCompleted = isCompleted
        self.completedAt = completedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.syncedToHostAt = syncedToHostAt
    }

    var hasSyncTargetHost: Bool {
        !hostKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !(hostDeviceID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    var associationSummaryParts: [String] {
        var parts: [String] = []
        if let source {
            parts.append(source.displayName)
        }
        let cleanProject = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanProject.isEmpty {
            parts.append(cleanProject)
        }
        if let cleanSession = sessionName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !cleanSession.isEmpty {
            parts.append(cleanSession)
        }
        return parts
    }

    var targetDisplayLabel: String {
        let parts = associationSummaryParts
        return parts.isEmpty ? "未关联" : parts.joined(separator: " · ")
    }

    var copyableText: String {
        content.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct AgentMonitorNoteSyncEnvelope: Codable, Equatable, Sendable {
    enum Action: String, Codable, Equatable, Sendable {
        case upsert
        case delete
    }

    static let hashPrefix = "openuu-agent-note-v1:"
    static let ackHashPrefix = "openuu-agent-note-ack-v1:"

    let version: Int
    let action: Action
    let note: AgentMonitorNote?
    let noteID: String
    let sentAtMS: UInt64

    init(
        action: Action,
        note: AgentMonitorNote? = nil,
        noteID: String,
        sentAt: Date = Date()
    ) {
        self.version = 1
        self.action = action
        self.note = note
        self.noteID = noteID
        self.sentAtMS = UInt64(max(1, sentAt.timeIntervalSince1970 * 1_000))
    }

    var encodedJSON: String? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        guard let data = try? encoder.encode(self) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func decode(from json: String) -> AgentMonitorNoteSyncEnvelope? {
        guard let data = json.data(using: .utf8),
              data.count <= 256 * 1024 else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try? decoder.decode(AgentMonitorNoteSyncEnvelope.self, from: data)
    }
}

struct AgentMonitorNoteSyncAck: Codable, Equatable, Sendable {
    let noteID: String
    let receivedAtMS: UInt64

    var encodedJSON: String? {
        guard let data = try? JSONEncoder().encode(self) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func decode(from json: String) -> AgentMonitorNoteSyncAck? {
        guard let data = json.data(using: .utf8),
              data.count <= 4 * 1024 else {
            return nil
        }
        return try? JSONDecoder().decode(AgentMonitorNoteSyncAck.self, from: data)
    }
}

enum AgentMonitorNoteStore {
    static var defaultFileURL: URL {
        let base: URL
        if let custom = ProcessInfo.processInfo.environment["OPENUU_CONFIG_DIR"],
           !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            base = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support", isDirectory: true)
            base = appSupport.appendingPathComponent("openuu", isDirectory: true)
        }
        return base
            .appendingPathComponent("agent-monitor", isDirectory: true)
            .appendingPathComponent("notes.json")
    }

    static func load(from url: URL = defaultFileURL) -> [AgentMonitorNote] {
        guard let data = try? Data(contentsOf: url),
              data.count <= 4 * 1024 * 1024 else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return (try? decoder.decode([AgentMonitorNote].self, from: data)) ?? []
    }

    static func save(_ notes: [AgentMonitorNote], to url: URL = defaultFileURL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        guard let data = try? encoder.encode(notes) else {
            return
        }
        try? data.write(to: url, options: [.atomic])
    }

    /// Writes a human-readable Markdown mirror on the controlled host so synced notes
    /// are also directly accessible on disk.
    static func writeHostMarkdownMirror(
        _ note: AgentMonitorNote,
        baseDirectory: URL? = nil
    ) {
        let root = baseDirectory ?? defaultFileURL
            .deletingLastPathComponent()
            .appendingPathComponent("notes-synced", isDirectory: true)
        let safeProject = sanitizeFilenameComponent(note.projectName, fallback: "general")
        let safeID = sanitizeFilenameComponent(note.id, fallback: "note")
        let projectDir = root.appendingPathComponent(safeProject, isDirectory: true)
        try? FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        let fileURL = projectDir.appendingPathComponent("\(safeID).md")
        let statusText = note.isCompleted ? "已完成" : "进行中"
        var lines: [String] = [
            "# \(note.title.isEmpty ? note.targetDisplayLabel : note.title)",
            "",
        ]
        if let source = note.source {
            lines.append("- Coding Agent：\(source.displayName)")
        }
        let cleanProject = note.projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanProject.isEmpty {
            lines.append("- 项目：\(cleanProject)")
        }
        if let sessionName = note.sessionName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sessionName.isEmpty {
            lines.append("- 会话：\(sessionName)")
        }
        if note.associationSummaryParts.isEmpty {
            lines.append("- 关联：未关联")
        }
        lines.append("- 状态：\(statusText)")
        lines.append("")
        lines.append(note.content)
        lines.append("")
        if let data = lines.joined(separator: "\n").data(using: .utf8) {
            try? data.write(to: fileURL, options: [.atomic])
        }
    }

    static func removeHostMarkdownMirror(
        noteID: String,
        projectName: String?,
        baseDirectory: URL? = nil
    ) {
        let root = baseDirectory ?? defaultFileURL
            .deletingLastPathComponent()
            .appendingPathComponent("notes-synced", isDirectory: true)
        let safeID = sanitizeFilenameComponent(noteID, fallback: "note")
        if let projectName {
            let safeProject = sanitizeFilenameComponent(projectName, fallback: "project")
            let url = root
                .appendingPathComponent(safeProject, isDirectory: true)
                .appendingPathComponent("\(safeID).md")
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static func sanitizeFilenameComponent(_ raw: String, fallback: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ ."))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let str = String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines)
        return str.isEmpty ? fallback : String(str.prefix(64))
    }
}

// MARK: - Authorization

enum AgentMonitorDirection: String, Codable, Sendable {
    case hostToObserver
    case observerToHost

    var displayName: String {
        switch self {
        case .hostToObserver: return "主机 → 观察端"
        case .observerToHost: return "观察端 → 主机"
        }
    }
}

enum AgentMonitorPurpose: String, Codable, Sendable {
    case statusProjection
    case nativeAction

    var displayName: String {
        switch self {
        case .statusProjection: return "任务状态投影（只读）"
        case .nativeAction: return "原生写操作"
        }
    }
}

enum AgentMonitorAuthorizationState: String, Sendable {
    case active
    case muted
    case expired
    case revoked

    var displayName: String {
        switch self {
        case .active: return "有效"
        case .muted: return "已静音"
        case .expired: return "已过期"
        case .revoked: return "已撤销"
        }
    }

    var symbolName: String {
        switch self {
        case .active: return "checkmark.shield.fill"
        case .muted: return "speaker.slash.fill"
        case .expired: return "clock.badge.exclamationmark"
        case .revoked: return "xmark.shield.fill"
        }
    }
}

struct AgentMonitorAuthorization: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let deviceAlias: String
    let hostAlias: String
    let direction: AgentMonitorDirection
    let purpose: AgentMonitorPurpose
    var revision: Int
    let issuedAt: Date
    var expiresAt: Date
    let scopes: [String]
    var isMuted: Bool
    var revokedAt: Date?
    var revokedReason: String?
    var runtimeRole: AgentMonitorRuntimeRole? = nil
    var hostDeviceID: String? = nil

    var isRevoked: Bool {
        revokedAt != nil
    }

    var scopeSummary: String {
        scopes.isEmpty ? "未声明范围" : scopes.joined(separator: "、")
    }

    func includes(scope: String) -> Bool {
        scopes.contains(scope)
    }

    func isValid(at now: Date) -> Bool {
        revokedAt == nil
            && now < expiresAt
            && direction == .hostToObserver
            && purpose == .statusProjection
    }

    func state(at now: Date) -> AgentMonitorAuthorizationState {
        if revokedAt != nil {
            return .revoked
        }
        if now >= expiresAt {
            return .expired
        }
        if isMuted {
            return .muted
        }
        return .active
    }
}

enum AgentMonitorSafeMetadataPolicy {
    static let safeMetadataFeatureBit = 1 << 6
    static let metadataReadScope = "metadata.read"

    static func supportsSafeMetadata(_ status: AgentMonitorRuntimeStatus) -> Bool {
        guard let features = status.negotiatedFeatures else {
            return false
        }
        return (features & safeMetadataFeatureBit) != 0
    }

    static func allowsLabels(
        status: AgentMonitorRuntimeStatus,
        authorizations: [AgentMonitorAuthorization],
        role: AgentMonitorRuntimeRole,
        now: Date
    ) -> Bool {
        guard status.connected,
              status.logicalOpen,
              status.authorized,
              supportsSafeMetadata(status),
              let grantID = status.grantID,
              !grantID.isEmpty,
              let revision = status.grantRevision else {
            return false
        }
        guard let authorization = authorizations.first(where: {
            $0.id == grantID
                && $0.revision == revision
                && $0.runtimeRole == role
                && $0.isValid(at: now)
        }) else {
            return false
        }
        return authorization.includes(scope: metadataReadScope)
    }
}

// MARK: - Connection & Cost Policy

enum AgentMonitorConnectionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case followOpenUU = "follow_openuu"
    case directOnly = "direct_only"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .followOpenUU: return "跟随 OpenUU"
        case .directOnly: return "仅确认直连"
        }
    }

    var detail: String {
        switch self {
        case .followOpenUU:
            return "复用 OpenUU 现有连接与路径选择，允许由上游中继承载 Agent 投影。"
        case .directOnly:
            return "仅在发送时确认是局域网或点对点直连才发送 Agent 帧；当前上游共用控制流无法原子确认并隔离真实直连路径，暂未开放。"
        }
    }
}

/// Product-level gate for optional DIRECTONLY sending.
///
/// The shared upstream control stream cannot atomically confirm and isolate
/// the real direct send path at send time. Until transport-level isolation is
/// verified end to end, the panel must not expose a switch that pretends to
/// activate strict direct mode. `follow_openuu` remains the only selectable
/// mode and the default.
enum AgentMonitorDirectOnlyCapability {
    static let isAvailable = false

    static let unavailableSummary = "严格直连暂未开放：上游共用控制流无法在发送时原子确认并隔离真实直连路径"
}

enum AgentMonitorVerifiedPath: String, Codable, Sendable {
    case lanDirect
    case directPeerToPeer
    case relay
    case unknown

    var displayName: String {
        switch self {
        case .lanDirect: return "局域网直连"
        case .directPeerToPeer: return "已确认点对点直连"
        case .relay: return "上游中继"
        case .unknown: return "路径未知（按不可直连处理）"
        }
    }

    var isConfirmedDirect: Bool {
        self == .lanDirect || self == .directPeerToPeer
    }

    var symbolName: String {
        switch self {
        case .lanDirect, .directPeerToPeer: return "bolt.horizontal.circle.fill"
        case .relay: return "arrow.triangle.branch"
        case .unknown: return "questionmark.circle"
        }
    }
}

enum AgentMonitorSyncStatus: String, Codable, Sendable {
    case synced
    case syncing
    case idle
    case pausedUnavailable
    case offline
    case unauthorized

    var displayName: String {
        switch self {
        case .synced: return "已同步"
        case .syncing: return "正在同步"
        case .idle: return "空闲"
        case .pausedUnavailable: return "已暂停：当前不可直连"
        case .offline: return "离线"
        case .unauthorized: return "未授权"
        }
    }
}

struct AgentMonitorConnectionSummary: Codable, Equatable, Sendable {
    var mode: AgentMonitorConnectionMode
    var verifiedPath: AgentMonitorVerifiedPath
    var lastVerifiedAt: Date?
    var directOnlySendConfirmed: Bool
    var heartbeatAckAt: Date?
    var syncStatus: AgentMonitorSyncStatus
    var unavailableReason: String?
    var lastRetryAt: Date?
    var queuedProjectionCount: Int
    var agentRelayBytes: UInt64
    var upstreamPathSummary: String
    var runtimeObservation: AgentMonitorRuntimeObservation? = nil
    var isAgentRelayByteCountMeasured: Bool = true

    func runtimeObservationTimedOut(at now: Date, timeout: TimeInterval = 10) -> Bool {
        guard let runtimeObservation else {
            return false
        }
        return now.timeIntervalSince(runtimeObservation.observedAt) > timeout
    }

    func heartbeatTimedOut(at now: Date) -> Bool {
        if runtimeObservation != nil {
            return runtimeObservationTimedOut(at: now)
        }
        guard let heartbeatAckAt else {
            return true
        }
        return now.timeIntervalSince(heartbeatAckAt) > 45
    }

    func effectiveSyncStatus(at now: Date) -> AgentMonitorSyncStatus {
        if syncStatus == .unauthorized {
            return .unauthorized
        }
        if heartbeatTimedOut(at: now) {
            return .offline
        }
        if mode == .directOnly && !AgentMonitorDirectOnlyCapability.isAvailable {
            return .pausedUnavailable
        }
        if mode == .directOnly && !(directOnlySendConfirmed && verifiedPath.isConfirmedDirect) {
            return .pausedUnavailable
        }
        return syncStatus
    }

    func effectiveUnavailableReason(at now: Date) -> String? {
        switch effectiveSyncStatus(at: now) {
        case .offline:
            if runtimeObservationTimedOut(at: now) {
                return "运行时状态超过 10 秒未刷新"
            }
            return unavailableReason ?? "45 秒内未收到有效心跳响应"
        case .pausedUnavailable:
            if mode == .directOnly && !AgentMonitorDirectOnlyCapability.isAvailable {
                return unavailableReason ?? "\(AgentMonitorDirectOnlyCapability.unavailableSummary)；当前不可直连，监控未同步"
            }
            return unavailableReason ?? "当前路径不是已确认直连，监控未同步"
        case .unauthorized:
            return unavailableReason ?? "监控授权已过期或已撤销"
        default:
            return nil
        }
    }
}

// MARK: - Notification References

enum AgentMonitorNotificationKind: String, Codable, Sendable {
    case waiting
    case completed
    case failed
    case limited
    case needsReview
}

struct AgentMonitorNotificationReference: Codable, Equatable, Sendable {
    let dedupeKey: String
    let taskID: String
    let kind: AgentMonitorNotificationKind
    let createdAt: Date
    let actionable: Bool
    let authorizationID: String
    let authorizationRevision: Int
}

enum AgentMonitorNotificationInvalidationReason: String, Equatable, Sendable {
    case missingTask
    case resolved
    case revoked
    case authorizationExpired
    case authorizationChanged
    case notActionable
    case monitoringDisabled

    var displayName: String {
        switch self {
        case .missingTask: return "任务已不存在"
        case .resolved: return "待办已解决"
        case .revoked: return "授权或待办已撤销"
        case .authorizationExpired: return "授权已过期"
        case .authorizationChanged: return "授权修订已变化"
        case .notActionable: return "事项已不再需要行动"
        case .monitoringDisabled: return "Agent 监控已关闭"
        }
    }
}

enum AgentMonitorNotificationOpenOutcome: Equatable, Sendable {
    case opened(taskID: String)
    case invalidated(reason: AgentMonitorNotificationInvalidationReason)
}

enum AgentMonitorNotificationValidation: Equatable, Sendable {
    case valid(AgentMonitorTask)
    case invalid(AgentMonitorNotificationInvalidationReason)
}

extension AgentMonitorNotificationReference {
    func validate(
        tasks: [AgentMonitorTask],
        authorizations: [AgentMonitorAuthorization],
        now: Date
    ) -> AgentMonitorNotificationValidation {
        guard let task = tasks.first(where: { $0.id == taskID }) else {
            return .invalid(.missingTask)
        }
        switch task.resolution {
        case .resolved:
            return .invalid(.resolved)
        case .revoked:
            return .invalid(.revoked)
        case .active:
            break
        }
        guard let authorization = authorizations.first(where: { $0.id == authorizationID }) else {
            return .invalid(.authorizationChanged)
        }
        if authorization.isRevoked || task.resolution == .revoked {
            return .invalid(.revoked)
        }
        guard authorization.isValid(at: now) else {
            return .invalid(.authorizationExpired)
        }
        guard authorization.revision == authorizationRevision,
              task.authorizationRevision == authorizationRevision,
              task.authorizationID == authorizationID else {
            return .invalid(.authorizationChanged)
        }
        guard actionable, task.actionable, task.isActionableCandidate else {
            return .invalid(.notActionable)
        }
        return .valid(task)
    }
}

// MARK: - Projection Snapshot & Delta

struct AgentMonitorSnapshot: Codable, Equatable, Sendable {
    var streamID: String
    var watermark: UInt64
    var earliestReplayable: UInt64
    var generatedAt: Date
    var sources: [AgentMonitorSourceHealth]
    var tasks: [AgentMonitorTask]
    var authorizations: [AgentMonitorAuthorization]
    var connection: AgentMonitorConnectionSummary
    var notifications: [AgentMonitorNotificationReference]
}

struct AgentMonitorDelta: Codable, Equatable, Sendable {
    let streamID: String
    let rangeID: UInt64
    let watermark: UInt64
    let observedAt: Date
    let sources: [AgentMonitorSourceHealth]
    let upsertedTasks: [AgentMonitorTask]
    let resolvedTaskIDs: [String]
    let revokedAuthorizationIDs: [String]
    let connection: AgentMonitorConnectionSummary?
    var notifications: [AgentMonitorNotificationReference] = []
}

extension AgentMonitorSnapshot {
    static func waitingForRuntime(now: Date = Date()) -> AgentMonitorSnapshot {
        AgentMonitorSnapshot(
            streamID: "",
            watermark: 0,
            earliestReplayable: 0,
            generatedAt: now,
            sources: AgentMonitorSourceCoverage.normalized([], generatedAt: now),
            tasks: [],
            authorizations: [],
            connection: AgentMonitorConnectionSummary(
                mode: .followOpenUU,
                verifiedPath: .unknown,
                lastVerifiedAt: nil,
                directOnlySendConfirmed: false,
                heartbeatAckAt: nil,
                syncStatus: .offline,
                unavailableReason: "尚未连接 Agent 监控",
                lastRetryAt: nil,
                queuedProjectionCount: 0,
                agentRelayBytes: 0,
                upstreamPathSummary: "等待真实运行时状态；当前不显示样例或虚构任务。",
                runtimeObservation: nil,
                isAgentRelayByteCountMeasured: false
            ),
            notifications: []
        )
    }
}

// MARK: - Badge Policy

enum AgentMonitorActionableBadge {
    static func actionableTasks(
        tasks: [AgentMonitorTask],
        authorizations: [AgentMonitorAuthorization],
        at now: Date
    ) -> [AgentMonitorTask] {
        let validAuthorizationIDs = Set(
            authorizations
                .filter { $0.isValid(at: now) }
                .map(\.id)
        )
        return tasks.filter { task in
            task.isActionableCandidate
                && validAuthorizationIDs.contains(task.authorizationID)
        }
    }

    static func count(
        tasks: [AgentMonitorTask],
        authorizations: [AgentMonitorAuthorization],
        at now: Date
    ) -> Int {
        actionableTasks(tasks: tasks, authorizations: authorizations, at: now).count
    }

    static func badgeText(for count: Int) -> String? {
        guard count > 0 else {
            return nil
        }
        return count > 99 ? "99+" : "\(count)"
    }
}

// MARK: - Relative Time & Formatting

enum AgentMonitorRelativeTime {
    static func string(from date: Date, to now: Date) -> String {
        let interval = max(0, now.timeIntervalSince(date))
        if interval < 5 {
            return "刚刚"
        }
        if interval < 60 {
            return "\(Int(interval)) 秒前"
        }
        if interval < 3_600 {
            return "\(Int(interval / 60)) 分钟前"
        }
        if interval < 86_400 {
            return "\(Int(interval / 3_600)) 小时前"
        }
        return "\(Int(interval / 86_400)) 天前"
    }

    static func durationString(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        if total < 60 {
            return "\(total) 秒"
        }
        if total < 3_600 {
            return "\(total / 60) 分 \(total % 60) 秒"
        }
        return "\(total / 3_600) 小时 \((total % 3_600) / 60) 分"
    }
}

// MARK: - Entry Preferences

/// Lifecycle decisions for the floating Agent Monitor panel.
///
/// The panel belongs to the OpenUU application family: both the main OpenUU
/// process and the separate `OpenUUProxy` remote-window helpers are part of
/// this product. Activating those windows must not dismiss the monitoring
/// panel; activating an unrelated application still follows the popover
/// outside-application dismissal rule.
enum AgentMonitorPanelLifecyclePolicy {
    static let dockProxyBundlePrefix = "ren.onekb.openuu.dockproxy."
    static let statusButtonHitPadding: CGFloat = 6

    static func shouldDismissForApplicationActivation(
        activatedPID: Int32?,
        currentPID: Int32,
        activatedBundleIdentifier: String?,
        currentBundleIdentifier: String?
    ) -> Bool {
        if let activatedPID, activatedPID == currentPID {
            return false
        }
        let normalized = activatedBundleIdentifier?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let normalized, !normalized.isEmpty {
            if let currentBundleIdentifier,
               !currentBundleIdentifier.isEmpty,
               normalized == currentBundleIdentifier {
                return false
            }
            if normalized.hasPrefix(dockProxyBundlePrefix) {
                return false
            }
        }
        return true
    }

    /// Returns true when a mouse-down observed outside the app should dismiss
    /// the floating panel. Clicks inside the panel and on the unique status
    /// item are left to their own handlers so the status item can toggle the
    /// panel without dismissing and immediately reopening it.
    static func shouldDismissForGlobalOutsideClick(
        clickLocation: CGPoint,
        panelFrame: CGRect,
        statusButtonRect: CGRect?
    ) -> Bool {
        if panelFrame.contains(clickLocation) {
            return false
        }
        if let statusButtonRect {
            let hitRect = statusButtonRect.insetBy(
                dx: -statusButtonHitPadding,
                dy: -statusButtonHitPadding
            )
            if hitRect.contains(clickLocation) {
                return false
            }
        }
        return true
    }
}

struct AgentMonitorEntryPreferences: Equatable, Sendable {
    static let monitoringEnabledKey = "openuu.agentMonitor.enabled"
    static let leftClickOpensMenuKey = "openuu.agentMonitor.leftClickOpensMenu"
    static let allowToolDisplayTitlesKey = "openuu.agentMonitor.allowToolDisplayTitles"
    static let hideSessionTitlesKey = "openuu.agentMonitor.hideSessionTitles"
    static let remoteApprovalAuthorizedDeviceIDsKey = "openuu.agentMonitor.remoteApprovalAuthorizedDeviceIDs"
    static let launchEnableArgument = "--enable-agent-monitor"
    static let launchEnableEnvironmentKey = "OPENUU_AGENT_MONITOR"
    static let launchOpenPanelArgument = "--open-agent-monitor-panel"
    static let launchOpenPanelEnvironmentKey = "OPENUU_AGENT_MONITOR_OPEN_PANEL"
    /// Fresh installs of this incremental build open the Agent Monitor panel
    /// from the status item by default. An explicit stored `false` still
    /// restores the upstream status menu and click behavior.
    static let defaultMonitoringEnabled = true
    static let defaultAllowToolDisplayTitles = true

    var monitoringEnabled: Bool
    var leftClickOpensMenu: Bool
    var allowToolDisplayTitles: Bool
    var hideSessionTitles: Bool
    var remoteApprovalAuthorizedDeviceIDs: Set<String>

    init(
        monitoringEnabled: Bool = true,
        leftClickOpensMenu: Bool = false,
        allowToolDisplayTitles: Bool = AgentMonitorEntryPreferences.defaultAllowToolDisplayTitles,
        hideSessionTitles: Bool = false,
        remoteApprovalAuthorizedDeviceIDs: Set<String> = []
    ) {
        self.monitoringEnabled = monitoringEnabled
        self.leftClickOpensMenu = leftClickOpensMenu
        self.allowToolDisplayTitles = allowToolDisplayTitles
        self.hideSessionTitles = hideSessionTitles
        self.remoteApprovalAuthorizedDeviceIDs = Set(
            remoteApprovalAuthorizedDeviceIDs
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
    }

    func settingMonitoringEnabled(_ enabled: Bool) -> AgentMonitorEntryPreferences {
        AgentMonitorEntryPreferences(
            monitoringEnabled: enabled,
            leftClickOpensMenu: leftClickOpensMenu,
            allowToolDisplayTitles: allowToolDisplayTitles,
            hideSessionTitles: hideSessionTitles,
            remoteApprovalAuthorizedDeviceIDs: remoteApprovalAuthorizedDeviceIDs
        )
    }

    func settingLeftClickOpensMenu(_ enabled: Bool) -> AgentMonitorEntryPreferences {
        AgentMonitorEntryPreferences(
            monitoringEnabled: monitoringEnabled,
            leftClickOpensMenu: enabled,
            allowToolDisplayTitles: allowToolDisplayTitles,
            hideSessionTitles: hideSessionTitles,
            remoteApprovalAuthorizedDeviceIDs: remoteApprovalAuthorizedDeviceIDs
        )
    }

    func settingAllowToolDisplayTitles(_ enabled: Bool) -> AgentMonitorEntryPreferences {
        AgentMonitorEntryPreferences(
            monitoringEnabled: monitoringEnabled,
            leftClickOpensMenu: leftClickOpensMenu,
            allowToolDisplayTitles: enabled,
            hideSessionTitles: hideSessionTitles,
            remoteApprovalAuthorizedDeviceIDs: remoteApprovalAuthorizedDeviceIDs
        )
    }

    func settingHideSessionTitles(_ enabled: Bool) -> AgentMonitorEntryPreferences {
        AgentMonitorEntryPreferences(
            monitoringEnabled: monitoringEnabled,
            leftClickOpensMenu: leftClickOpensMenu,
            allowToolDisplayTitles: allowToolDisplayTitles,
            hideSessionTitles: enabled,
            remoteApprovalAuthorizedDeviceIDs: remoteApprovalAuthorizedDeviceIDs
        )
    }

    func settingRemoteApprovalAuthorizedDeviceIDs(
        _ deviceIDs: Set<String>
    ) -> AgentMonitorEntryPreferences {
        AgentMonitorEntryPreferences(
            monitoringEnabled: monitoringEnabled,
            leftClickOpensMenu: leftClickOpensMenu,
            allowToolDisplayTitles: allowToolDisplayTitles,
            hideSessionTitles: hideSessionTitles,
            remoteApprovalAuthorizedDeviceIDs: deviceIDs
        )
    }

    static func load(from defaults: UserDefaults = .standard) -> AgentMonitorEntryPreferences {
        let storedMonitoring = defaults.object(forKey: monitoringEnabledKey) as? Bool
        let storedAllowTitles = defaults.object(forKey: allowToolDisplayTitlesKey) as? Bool
        let storedApprovalDevices = defaults.stringArray(
            forKey: remoteApprovalAuthorizedDeviceIDsKey
        ) ?? []
        return AgentMonitorEntryPreferences(
            monitoringEnabled: storedMonitoring ?? Self.defaultMonitoringEnabled,
            leftClickOpensMenu: defaults.bool(forKey: leftClickOpensMenuKey),
            allowToolDisplayTitles: storedAllowTitles ?? Self.defaultAllowToolDisplayTitles,
            hideSessionTitles: defaults.bool(forKey: hideSessionTitlesKey),
            remoteApprovalAuthorizedDeviceIDs: Set(storedApprovalDevices)
        )
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(monitoringEnabled, forKey: Self.monitoringEnabledKey)
        defaults.set(leftClickOpensMenu, forKey: Self.leftClickOpensMenuKey)
        defaults.set(allowToolDisplayTitles, forKey: Self.allowToolDisplayTitlesKey)
        defaults.set(hideSessionTitles, forKey: Self.hideSessionTitlesKey)
        defaults.set(
            remoteApprovalAuthorizedDeviceIDs.sorted(),
            forKey: Self.remoteApprovalAuthorizedDeviceIDsKey
        )
    }

    static func launchRequestsEnable(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if arguments.contains(launchEnableArgument) {
            return true
        }
        let value = environment[launchEnableEnvironmentKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return value == "1" || value == "true" || value == "yes" || value == "on"
    }

    /// Launch-only QA entry point: opens the same anchored panel that the
    /// status item opens, without synthesizing menu-bar clicks. It never
    /// enables monitoring by itself.
    static func launchRequestsOpenPanel(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if arguments.contains(launchOpenPanelArgument) {
            return true
        }
        let value = environment[launchOpenPanelEnvironmentKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return value == "1" || value == "true" || value == "yes" || value == "on"
    }
}

// MARK: - Panel Layout Math

struct AgentMonitorScreenGeometry: Equatable, Sendable {
    let frame: CGRect
    let visibleFrame: CGRect
}

enum AgentMonitorPanelLayout {
    static let preferredSize = CGSize(width: 620, height: 680)
    static let cornerRadius: CGFloat = 26
    static let edgeMargin: CGFloat = 8
    static let anchorGap: CGFloat = 6

    static func screenGeometry(
        for anchorRect: CGRect,
        screens: [AgentMonitorScreenGeometry]
    ) -> AgentMonitorScreenGeometry? {
        guard !screens.isEmpty else {
            return nil
        }
        let anchorCenter = CGPoint(x: anchorRect.midX, y: anchorRect.midY)
        if let containing = screens.first(where: { $0.frame.contains(anchorCenter) }) {
            return containing
        }
        if let intersecting = screens.first(where: {
            $0.frame.intersects(anchorRect) || $0.visibleFrame.intersects(anchorRect)
        }) {
            return intersecting
        }
        return screens.min { lhs, rhs in
            squaredDistance(from: anchorCenter, to: lhs.frame)
                < squaredDistance(from: anchorCenter, to: rhs.frame)
        }
    }

    static func targetFrame(
        anchorRect: CGRect,
        visibleFrame: CGRect,
        preferredSize: CGSize = preferredSize,
        margin: CGFloat = edgeMargin,
        gap: CGFloat = anchorGap
    ) -> CGRect {
        let availableWidth = max(0, visibleFrame.width - margin * 2)
        let availableHeight = max(0, visibleFrame.height - margin * 2)
        let width = min(preferredSize.width, availableWidth)
        let height = min(preferredSize.height, availableHeight)

        let lowestTop = visibleFrame.minY + margin + height
        let highestTop = visibleFrame.maxY - margin
        let preferredTop = anchorRect.minY - gap
        let top = min(max(preferredTop, lowestTop), max(lowestTop, highestTop))
        let y = top - height

        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - margin - width)
        let preferredX = anchorRect.midX - width / 2
        let x = min(max(preferredX, minX), maxX)

        return CGRect(
            x: x.rounded(.toNearestOrAwayFromZero),
            y: y.rounded(.toNearestOrAwayFromZero),
            width: width.rounded(.toNearestOrAwayFromZero),
            height: height.rounded(.toNearestOrAwayFromZero)
        )
    }

    private static func squaredDistance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx: CGFloat
        if point.x < rect.minX {
            dx = rect.minX - point.x
        } else if point.x > rect.maxX {
            dx = point.x - rect.maxX
        } else {
            dx = 0
        }
        let dy: CGFloat
        if point.y < rect.minY {
            dy = rect.minY - point.y
        } else if point.y > rect.maxY {
            dy = point.y - rect.maxY
        } else {
            dy = 0
        }
        return dx * dx + dy * dy
    }
}

// MARK: - Sanitized Sample Projection

enum AgentMonitorSampleData {
    /// Deterministic, fictional replay data. It deliberately contains only safe
    /// aliases, phases, timestamps and coverage labels: no prompts, replies,
    /// code, commands, terminal output, paths, clipboard or credentials.
    static func snapshot(at now: Date = Date()) -> AgentMonitorSnapshot {
        let approvalTask = AgentMonitorTask(
            id: "task-sample-approval",
            source: .codex,
            hostAlias: "示例主机 · 书房 Mac",
            projectAlias: "示例项目 A",
            sessionAlias: "会话 01",
            phase: .waitingApproval,
            waitReason: .approval,
            confidence: .confirmed,
            coverage: "阶段、等待分类与轮次",
            observedAt: now.addingTimeInterval(-8),
            updatedAt: now.addingTimeInterval(-40),
            lastProgressAt: now.addingTimeInterval(-120),
            actionable: true,
            stale: false,
            resolution: .active,
            authorizationID: "grant-sample-study",
            authorizationRevision: 3,
            turns: [
                AgentMonitorTurn(
                    id: "turn-sample-01-1",
                    number: 1,
                    phase: .completed,
                    waitReason: nil,
                    startedAt: now.addingTimeInterval(-420),
                    endedAt: now.addingTimeInterval(-150),
                    confidence: .confirmed
                ),
                AgentMonitorTurn(
                    id: "turn-sample-01-2",
                    number: 2,
                    phase: .waitingApproval,
                    waitReason: .approval,
                    startedAt: now.addingTimeInterval(-140),
                    endedAt: nil,
                    confidence: .confirmed
                ),
            ],
            timeline: [
                AgentMonitorTimelineEvent(
                    id: "evt-sample-01-1",
                    timestamp: now.addingTimeInterval(-420),
                    kind: .phaseChanged,
                    phase: .loaded,
                    waitReason: nil,
                    confidence: .confirmed
                ),
                AgentMonitorTimelineEvent(
                    id: "evt-sample-01-2",
                    timestamp: now.addingTimeInterval(-140),
                    kind: .waitStarted,
                    phase: .waitingApproval,
                    waitReason: .approval,
                    confidence: .confirmed
                ),
                AgentMonitorTimelineEvent(
                    id: "evt-sample-01-3",
                    timestamp: now.addingTimeInterval(-40),
                    kind: .sourceReported,
                    phase: .waitingApproval,
                    waitReason: .approval,
                    confidence: .confirmed
                ),
            ]
        )

        let inputTask = AgentMonitorTask(
            id: "task-sample-input",
            source: .claudeCode,
            hostAlias: "示例主机 · 书房 Mac",
            projectAlias: "示例项目 B",
            sessionAlias: "会话 02",
            phase: .waitingInput,
            waitReason: .userInput,
            confidence: .reported,
            coverage: "阶段与等待分类",
            observedAt: now.addingTimeInterval(-20),
            updatedAt: now.addingTimeInterval(-95),
            lastProgressAt: now.addingTimeInterval(-200),
            actionable: true,
            stale: false,
            resolution: .active,
            authorizationID: "grant-sample-study",
            authorizationRevision: 3,
            turns: [
                AgentMonitorTurn(
                    id: "turn-sample-02-1",
                    number: 1,
                    phase: .waitingInput,
                    waitReason: .userInput,
                    startedAt: now.addingTimeInterval(-210),
                    endedAt: nil,
                    confidence: .reported
                ),
            ],
            timeline: [
                AgentMonitorTimelineEvent(
                    id: "evt-sample-02-1",
                    timestamp: now.addingTimeInterval(-210),
                    kind: .phaseChanged,
                    phase: .running,
                    waitReason: nil,
                    confidence: .reported
                ),
                AgentMonitorTimelineEvent(
                    id: "evt-sample-02-2",
                    timestamp: now.addingTimeInterval(-95),
                    kind: .waitStarted,
                    phase: .waitingInput,
                    waitReason: .userInput,
                    confidence: .reported
                ),
            ]
        )

        let runningTask = AgentMonitorTask(
            id: "task-sample-running",
            source: .orca,
            hostAlias: "示例主机 · 客厅 Mac",
            projectAlias: "示例项目 C",
            sessionAlias: "会话 03",
            phase: .running,
            waitReason: nil,
            confidence: .reported,
            coverage: "阶段与最后活动时间",
            observedAt: now.addingTimeInterval(-15),
            updatedAt: now.addingTimeInterval(-25),
            lastProgressAt: now.addingTimeInterval(-30),
            actionable: false,
            stale: false,
            resolution: .active,
            authorizationID: "grant-sample-living",
            authorizationRevision: 1,
            turns: [
                AgentMonitorTurn(
                    id: "turn-sample-03-1",
                    number: 1,
                    phase: .running,
                    waitReason: nil,
                    startedAt: now.addingTimeInterval(-300),
                    endedAt: nil,
                    confidence: .reported
                ),
            ],
            timeline: [
                AgentMonitorTimelineEvent(
                    id: "evt-sample-03-1",
                    timestamp: now.addingTimeInterval(-300),
                    kind: .progress,
                    phase: .running,
                    waitReason: nil,
                    confidence: .reported
                ),
            ]
        )

        let reviewTask = AgentMonitorTask(
            id: "task-sample-review",
            source: .codex,
            hostAlias: "示例主机 · 书房 Mac",
            projectAlias: "示例项目 A",
            sessionAlias: "会话 04",
            phase: .background,
            waitReason: nil,
            confidence: .inferred,
            coverage: "仅阶段投影",
            observedAt: now.addingTimeInterval(-55),
            updatedAt: now.addingTimeInterval(-1_500),
            lastProgressAt: now.addingTimeInterval(-1_500),
            actionable: false,
            stale: true,
            resolution: .active,
            authorizationID: "grant-sample-study",
            authorizationRevision: 3,
            turns: [
                AgentMonitorTurn(
                    id: "turn-sample-04-1",
                    number: 1,
                    phase: .background,
                    waitReason: nil,
                    startedAt: now.addingTimeInterval(-1_700),
                    endedAt: nil,
                    confidence: .inferred
                ),
            ],
            timeline: [
                AgentMonitorTimelineEvent(
                    id: "evt-sample-04-1",
                    timestamp: now.addingTimeInterval(-1_500),
                    kind: .needsReview,
                    phase: .background,
                    waitReason: nil,
                    confidence: .inferred
                ),
            ]
        )

        let failedTask = AgentMonitorTask(
            id: "task-sample-failed",
            source: .claudeCode,
            hostAlias: "示例主机 · 客厅 Mac",
            projectAlias: "示例项目 D",
            sessionAlias: "会话 05",
            phase: .failed,
            waitReason: nil,
            confidence: .confirmed,
            coverage: "阶段与轮次结果分类",
            observedAt: now.addingTimeInterval(-120),
            updatedAt: now.addingTimeInterval(-600),
            lastProgressAt: now.addingTimeInterval(-610),
            actionable: false,
            stale: false,
            resolution: .active,
            authorizationID: "grant-sample-living",
            authorizationRevision: 1,
            turns: [
                AgentMonitorTurn(
                    id: "turn-sample-05-1",
                    number: 1,
                    phase: .failed,
                    waitReason: nil,
                    startedAt: now.addingTimeInterval(-900),
                    endedAt: now.addingTimeInterval(-610),
                    confidence: .confirmed
                ),
            ],
            timeline: [
                AgentMonitorTimelineEvent(
                    id: "evt-sample-05-1",
                    timestamp: now.addingTimeInterval(-610),
                    kind: .phaseChanged,
                    phase: .failed,
                    waitReason: nil,
                    confidence: .confirmed
                ),
            ]
        )

        let limitedTask = AgentMonitorTask(
            id: "task-sample-limited",
            source: .antigravity,
            hostAlias: "示例主机 · 客厅 Mac",
            projectAlias: "示例项目 E",
            sessionAlias: "会话 06",
            phase: .limited,
            waitReason: .hostLimitation,
            confidence: .unknown,
            coverage: "离线前保留的通用状态",
            observedAt: now.addingTimeInterval(-240),
            updatedAt: now.addingTimeInterval(-7_200),
            lastProgressAt: now.addingTimeInterval(-7_200),
            actionable: false,
            stale: true,
            resolution: .active,
            authorizationID: "grant-sample-living",
            authorizationRevision: 1,
            turns: [
                AgentMonitorTurn(
                    id: "turn-sample-06-1",
                    number: 1,
                    phase: .limited,
                    waitReason: .hostLimitation,
                    startedAt: now.addingTimeInterval(-7_500),
                    endedAt: nil,
                    confidence: .unknown
                ),
            ],
            timeline: [
                AgentMonitorTimelineEvent(
                    id: "evt-sample-06-1",
                    timestamp: now.addingTimeInterval(-7_200),
                    kind: .phaseChanged,
                    phase: .limited,
                    waitReason: .hostLimitation,
                    confidence: .unknown
                ),
            ]
        )

        let completedTask = AgentMonitorTask(
            id: "task-sample-completed",
            source: .orca,
            hostAlias: "示例主机 · 书房 Mac",
            projectAlias: "示例项目 F",
            sessionAlias: "会话 07",
            phase: .completed,
            waitReason: nil,
            confidence: .confirmed,
            coverage: "阶段、轮次与完成时间",
            observedAt: now.addingTimeInterval(-300),
            updatedAt: now.addingTimeInterval(-1_800),
            lastProgressAt: now.addingTimeInterval(-1_800),
            actionable: false,
            stale: false,
            resolution: .active,
            authorizationID: "grant-sample-study",
            authorizationRevision: 3,
            turns: [
                AgentMonitorTurn(
                    id: "turn-sample-07-1",
                    number: 1,
                    phase: .completed,
                    waitReason: nil,
                    startedAt: now.addingTimeInterval(-2_100),
                    endedAt: now.addingTimeInterval(-1_800),
                    confidence: .confirmed
                ),
            ],
            timeline: [
                AgentMonitorTimelineEvent(
                    id: "evt-sample-07-1",
                    timestamp: now.addingTimeInterval(-1_800),
                    kind: .phaseChanged,
                    phase: .completed,
                    waitReason: nil,
                    confidence: .confirmed
                ),
            ]
        )

        let connection = AgentMonitorConnectionSummary(
            mode: .followOpenUU,
            verifiedPath: .relay,
            lastVerifiedAt: now.addingTimeInterval(-5),
            directOnlySendConfirmed: false,
            heartbeatAckAt: now.addingTimeInterval(-2),
            syncStatus: .synced,
            unavailableReason: nil,
            lastRetryAt: nil,
            queuedProjectionCount: 0,
            agentRelayBytes: 18_432,
            upstreamPathSummary: "原远控继续按上游规则直连升级与中继回退；Agent 默认复用上游路径并允许中继。"
        )

        return AgentMonitorSnapshot(
            streamID: "replay-demo-stream",
            watermark: 100,
            earliestReplayable: 1,
            generatedAt: now,
            sources: [
                AgentMonitorSourceHealth(
                    source: .codex,
                    status: .ok,
                    hostVersion: "adapter 0.1.0",
                    coverage: "阶段、等待分类、轮次",
                    confidence: .confirmed,
                    observedAt: now.addingTimeInterval(-6),
                    detail: "状态投影正常上报"
                ),
                AgentMonitorSourceHealth(
                    source: .orca,
                    status: .ok,
                    hostVersion: "adapter 0.1.0",
                    coverage: "阶段、最后活动时间",
                    confidence: .reported,
                    observedAt: now.addingTimeInterval(-12),
                    detail: "状态投影正常上报"
                ),
                AgentMonitorSourceHealth(
                    source: .claudeCode,
                    status: .degraded,
                    hostVersion: "adapter 0.1.0",
                    coverage: "仅阶段与等待分类",
                    confidence: .reported,
                    observedAt: now.addingTimeInterval(-30),
                    detail: "来源报告缺少轮次细节；其余字段按已报告展示"
                ),
                AgentMonitorSourceHealth(
                    source: .antigravity,
                    status: .offline,
                    hostVersion: "未知",
                    coverage: "保留最近一次通用状态",
                    confidence: .unknown,
                    observedAt: now.addingTimeInterval(-240),
                    detail: "45 秒内未收到来源响应；不推断任务成功或失败"
                ),
            ],
            tasks: [
                approvalTask,
                inputTask,
                runningTask,
                reviewTask,
                failedTask,
                limitedTask,
                completedTask,
            ],
            authorizations: [
                AgentMonitorAuthorization(
                    id: "grant-sample-study",
                    deviceAlias: "示例观察端 · 书房 Mac",
                    hostAlias: "示例主机 · 书房 Mac",
                    direction: .hostToObserver,
                    purpose: .statusProjection,
                    revision: 3,
                    issuedAt: now.addingTimeInterval(-86_400),
                    expiresAt: now.addingTimeInterval(86_400),
                    scopes: ["任务状态投影", "来源健康（只读）"],
                    isMuted: false,
                    revokedAt: nil,
                    revokedReason: nil
                ),
                AgentMonitorAuthorization(
                    id: "grant-sample-living",
                    deviceAlias: "示例观察端 · 客厅 Mac",
                    hostAlias: "示例主机 · 客厅 Mac",
                    direction: .hostToObserver,
                    purpose: .statusProjection,
                    revision: 1,
                    issuedAt: now.addingTimeInterval(-43_200),
                    expiresAt: now.addingTimeInterval(43_200),
                    scopes: ["任务状态投影"],
                    isMuted: false,
                    revokedAt: nil,
                    revokedReason: nil
                ),
                AgentMonitorAuthorization(
                    id: "grant-sample-expired",
                    deviceAlias: "示例旧设备 · 离线",
                    hostAlias: "示例主机 · 旧记录",
                    direction: .hostToObserver,
                    purpose: .statusProjection,
                    revision: 2,
                    issuedAt: now.addingTimeInterval(-172_800),
                    expiresAt: now.addingTimeInterval(-3_600),
                    scopes: ["任务状态投影"],
                    isMuted: false,
                    revokedAt: nil,
                    revokedReason: nil
                ),
            ],
            connection: connection,
            notifications: [
                AgentMonitorNotificationReference(
                    dedupeKey: "sample-notify-approval",
                    taskID: approvalTask.id,
                    kind: .waiting,
                    createdAt: now.addingTimeInterval(-40),
                    actionable: true,
                    authorizationID: "grant-sample-study",
                    authorizationRevision: 3
                ),
                AgentMonitorNotificationReference(
                    dedupeKey: "sample-notify-input",
                    taskID: inputTask.id,
                    kind: .waiting,
                    createdAt: now.addingTimeInterval(-95),
                    actionable: true,
                    authorizationID: "grant-sample-study",
                    authorizationRevision: 3
                ),
            ]
        )
    }
}
