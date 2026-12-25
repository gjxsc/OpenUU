import Foundation

/// Shared conventions for the device-list "Coding 模式" one-click flow.
///
/// The subscription id prefix is also enforced by `openuu-core`'s
/// `openuu_agent_approve_coding_grant`: a Host only auto-approves a pending
/// Observer subscription when the authenticated Agent logical session used this
/// prefix and the original remote-control Viewer session on that Host is the
/// same device identity. Every other pending request stays manual.
enum AgentMonitorCodingMode {
    static let subscriptionPrefix = "coding-mode:"
    static let maxSubscriptionIDLength = 64

    static func makeSubscriptionID(uuid: UUID = UUID()) -> String {
        "\(subscriptionPrefix)\(uuid.uuidString.lowercased())"
    }

    static func isCodingSubscriptionID(_ value: String) -> Bool {
        guard value.hasPrefix(subscriptionPrefix) else { return false }
        let suffix = value.dropFirst(subscriptionPrefix.count)
        guard !suffix.isEmpty, value.count <= maxSubscriptionIDLength else { return false }
        let allowed = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.:"
        )
        return suffix.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static func makeRequest(
        deviceID: String,
        target: String,
        port: UInt16,
        pin: String,
        subscriptionID: String = makeSubscriptionID()
    ) -> Result<AgentMonitorObserverConnectionRequest, AgentMonitorCodingModeError> {
        let trimmedDeviceID = deviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDeviceID.isEmpty else {
            return .failure(.missingDeviceIdentity)
        }
        let trimmedTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTarget.isEmpty else {
            return .failure(.missingTarget)
        }
        guard port > 0 else {
            return .failure(.invalidPort)
        }
        let trimmedPIN = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPIN.isEmpty else {
            return .failure(.missingPIN)
        }
        guard isCodingSubscriptionID(subscriptionID) else {
            return .failure(.invalidSubscriptionID)
        }
        return .success(
            AgentMonitorObserverConnectionRequest(
                target: trimmedTarget,
                port: port,
                pin: trimmedPIN,
                subscriptionID: subscriptionID
            )
        )
    }
}

enum AgentMonitorCodingModeError: Error, Equatable, Sendable {
    case missingDeviceIdentity
    case missingTarget
    case invalidPort
    case missingPIN
    case invalidSubscriptionID

    var message: String {
        switch self {
        case .missingDeviceIdentity:
            return "无法确认已连接设备的远端身份，请重新连接后再试 Coding 模式。"
        case .missingTarget:
            return "缺少该设备的连接地址；请先在设备列表中完成远控连接。"
        case .invalidPort:
            return "该设备的端口无效，无法启动 Coding 模式。"
        case .missingPIN:
            return "未找到该设备的访问密码；请用访问密码连接并在连接时保存密码后重试 Coding 模式。"
        case .invalidSubscriptionID:
            return "Coding 订阅标识无效，未发起监控连接。"
        }
    }
}

enum AgentMonitorCodingModePhase: Equatable, Sendable {
    case idle
    case connecting
    case awaitingApproval
    case active
    case failed(String)
    case revoked(String)

    var isBusy: Bool {
        self == .connecting || self == .awaitingApproval
    }

    var isActive: Bool {
        self == .active
    }

    var isFailed: Bool {
        switch self {
        case .failed, .revoked:
            return true
        default:
            return false
        }
    }

    var isRetryable: Bool {
        if case .failed = self {
            return true
        }
        return false
    }

    var failureMessage: String? {
        switch self {
        case .failed(let message), .revoked(let message):
            return message
        default:
            return nil
        }
    }
}

enum AgentMonitorCodingModePolicy {
    static let revocationBlockedMessage =
        "Coding 监控授权已撤销；撤销记录会保留，当前版本不会自动恢复，也不能直接重新发起。原远控不受影响。"

    static func phaseAfterSubscriptionSent() -> AgentMonitorCodingModePhase {
        .awaitingApproval
    }

    static func phaseAfterHostGrant(
        authorized: Bool,
        revoked: Bool = false
    ) -> AgentMonitorCodingModePhase {
        if authorized {
            return .active
        }
        if revoked {
            return phaseAfterAuthorizationRevoked()
        }
        return .failed("Host 未批准 Coding 模式订阅；未写入授权。请确认远端授权状态后再试。")
    }

    static func phaseAfterHostRevoked() -> AgentMonitorCodingModePhase {
        .revoked(
            "Host 已撤销 Coding 监控授权；撤销记录会保留，当前版本不会自动恢复，也不能直接重新发起。原远控不受影响。"
        )
    }

    static func phaseAfterTimeout() -> AgentMonitorCodingModePhase {
        .failed("等待远端 Host 授权超时；请确认对端已更新版本且已启用 Agent 监控。")
    }

    static func phaseAfterRemoteDisconnected() -> AgentMonitorCodingModePhase {
        .idle
    }

    static func phaseAfterAuthorizationRevoked() -> AgentMonitorCodingModePhase {
        .revoked(revocationBlockedMessage)
    }

    static func reconciledPhase(
        current: AgentMonitorCodingModePhase,
        observerStatus: AgentMonitorRuntimeStatus?
    ) -> AgentMonitorCodingModePhase {
        guard current == .active else {
            return current
        }
        guard let status = observerStatus,
              status.connected,
              status.logicalOpen,
              status.authorized,
              status.grantState == "active" else {
            if observerStatus?.grantState == "revoked" {
                return phaseAfterAuthorizationRevoked()
            }
            return .failed(
                "Coding 模式授权或观察端连接已失效；若授权已撤销则不会自动恢复，请重新连接并确认授权状态。"
            )
        }
        return .active
    }
}
