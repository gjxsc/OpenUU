import Dispatch
import Foundation

/// Owns the Host/observer Agent Monitor FFI lifecycle and translates real
/// core frames into panel state. Host reuses AppState.hostBridge; observer
/// connections use an isolated OpenUUBridge so they never occupy or disconnect
/// the original viewer session.
@MainActor
final class AgentMonitorRuntimeCoordinator {
    private static let supportedSourcesMask: UInt32 = 0x1FFF
    /// Use 12 hours instead of the exact 24h protocol ceiling so multi-machine
    /// wall-clock skew never trips `InvalidLifetime` on the Host.
    private static let subscriptionTTLMS: UInt64 = 12 * 3_600_000

    private let hostBridge: OpenUUBridge
    private let model: AgentMonitorPanelModel
    private var observerBridge: OpenUUBridge?
    private var pollTask: Task<Void, Never>?
    private var isStarted = false
    private var lastReportedRuntimeError: String?
    private var lastLoggedRuntimeErrorCode: String?
    private var lastLoggedRuntimeErrorAt: Date?
    private var didReportStaleBundle = false
    private var sourceCollector: AgentMonitorMultiSourceCollector?
    private var hostApprovalBroker: AgentMonitorApprovalHostBroker?
    private var hostApprovalSocketServer: AgentMonitorApprovalSocketServer?
    private var didRequestObserverApprovalGrant = false
    private let projectionQueue = DispatchQueue(
        label: "ren.onekb.openuu.agent-projection",
        qos: .utility
    )
    private var projectionGeneration: UInt64 = 0
    private var projectionPollScheduled = false
    private var projectionPollQueued = false
    private var lastProjectionPollAt: Date?
    private var lastProjectionTaskCount: Int?
    private(set) var codingModeDeviceID: String?
    private(set) var codingModePhase: AgentMonitorCodingModePhase = .idle
    var onCodingModePhaseChanged: ((String?, AgentMonitorCodingModePhase) -> Void)?
    private var codingModeTimeoutTask: Task<Void, Never>?
    private static let codingModeHandshakeTimeoutNanoseconds: UInt64 = 20_000_000_000

    init(hostBridge: OpenUUBridge, model: AgentMonitorPanelModel) {
        self.hostBridge = hostBridge
        self.model = model
    }

    func start() {
        guard !isStarted else {
            return
        }
        isStarted = true
        lastReportedRuntimeError = nil
        OpenUULogger.shared.info("AGENT", "runtime_started")
        startHostApprovalBridgeIfNeeded()

        let configureCode = hostBridge.configureAgentHost(true) { [weak self] frameJSON in
            MainActor.assumeIsolated {
                self?.handleHostFrame(frameJSON)
            }
        }
        if configureCode != 0 {
            model.reportRuntimeIssue(
                "启用 Host Agent 能力失败：\(Self.describeError(configureCode))"
            )
        }

        refreshRuntimeState()
        startPolling()
    }

    func stop() {
        guard isStarted || observerBridge != nil else {
            return
        }
        isStarted = false
        resetCodingModeState()
        resetHostProjectionCollector()
        stopHostApprovalBridge()
        didRequestObserverApprovalGrant = false
        pollTask?.cancel()
        pollTask = nil

        hostBridge.configureAgentHost(false)
        if let observerBridge {
            observerBridge.disconnectAgent()
            observerBridge.onAgentFrame = nil
            observerBridge.onAgentStatus = nil
        }
        observerBridge = nil
        model.markMonitoringDisabled()
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else {
                    return
                }
                self.refreshRuntimeState()
            }
        }
    }

    @discardableResult
    func refreshRuntimeState(updateBannerOnFailure: Bool = false) -> AgentMonitorRuntimeActionResult {
        guard isStarted else {
            return .failure("Agent 监控运行时尚未启用。")
        }
        defer {
            refreshBundleFreshnessWarning()
        }
        let hostOK = refreshHostRuntimeState()
        let observerOK = observerBridge == nil ? true : refreshObserverRuntimeState()
        reconcileCodingModeWithRuntime()
        let effective = model.effectiveSyncStatus
        let reason = model.effectiveUnavailableReason

        if !hostOK || !observerOK {
            let message = lastReportedRuntimeError ?? "读取 Agent 运行时状态失败。"
            if updateBannerOnFailure {
                model.reportRuntimeIssue(message)
            }
            return .failure(message)
        }

        switch effective {
        case .synced, .syncing:
            let message = "运行时状态已刷新：\(effective.displayName)"
            if updateBannerOnFailure {
                model.reportRuntimeInfo(message)
            }
            return .success(message)
        case .idle, .pausedUnavailable, .offline, .unauthorized:
            let suffix = reason.map { " · \($0)" } ?? ""
            let message = "运行时状态：\(effective.displayName)\(suffix)"
            if updateBannerOnFailure {
                model.reportRuntimeInfo(message)
            }
            return .failure(message)
        }
    }

    // MARK: - Host/observer polling

    private func refreshHostRuntimeState() -> Bool {
        guard let statusJSON = hostBridge.agentStatusJSON() else {
            reportRuntimeErrorOnce("无法读取 Host Agent 状态。", logCode: "host_status_read")
            return false
        }
        let grantsJSON = hostBridge.agentGrantsJSON()
        let pendingJSON = hostBridge.agentPendingSubscriptionJSON()
        let now = Date()
        let applied = model.applyHostRuntimeState(
            statusJSON: statusJSON,
            grantsJSON: grantsJSON,
            pendingJSON: pendingJSON,
            now: now
        )
        _ = model.applyHostPendingApprovalGrantJSON(
            hostBridge.agentPendingApprovalGrantJSON(),
            now: now
        )
        if applied {
            lastReportedRuntimeError = nil
            autoApprovePendingCodingRequestsIfNeeded()
            updateHostProjectionRuntimeState()
        }
        return applied
    }

    /// Retries Coding-mode auto-approval during polling if a Frame 12 raced
    /// with active remote-control viewer attachment, so Coding mode never gets
    /// stuck waiting for a manual Host click.
    private func autoApprovePendingCodingRequestsIfNeeded() {
        var didApprove = false
        if let pending = model.pendingHostSubscription,
           pending.pending,
           pending.codingMode {
            if hostBridge.approveAgentCodingGrant() == 0 {
                didApprove = true
                OpenUULogger.shared.info("AGENT", "host_coding_grant_auto_approved_on_poll")
            }
        }
        if model.pendingApprovalGrantIsActive {
            installHostApprovalHookBestEffort()
            if hostBridge.approveAgentCodingApprovalGrant() == 0 {
                didApprove = true
                OpenUULogger.shared.info("AGENT", "host_coding_approval_grant_auto_approved_on_poll")
            }
        }
        if didApprove,
           let statusJSON = hostBridge.agentStatusJSON() {
            let now = Date()
            _ = model.applyHostRuntimeState(
                statusJSON: statusJSON,
                grantsJSON: hostBridge.agentGrantsJSON(),
                pendingJSON: hostBridge.agentPendingSubscriptionJSON(),
                now: now
            )
            _ = model.applyHostPendingApprovalGrantJSON(
                hostBridge.agentPendingApprovalGrantJSON(),
                now: now
            )
        }
    }

    private func startHostApprovalBridgeIfNeeded() {
        guard hostApprovalBroker == nil,
              hostApprovalSocketServer == nil else {
            return
        }
        let broker = AgentMonitorApprovalHostBroker()
        let bridge = hostBridge
        broker.configure(
            sendRequest: { requestJSON in
                bridge.sendAgentApprovalRequestJSON(requestJSON)
            },
            withdrawRequest: { approvalID in
                _ = bridge.withdrawAgentApproval(
                    approvalID: approvalID,
                    reasonCode: "expired"
                )
            }
        )
        let server = AgentMonitorApprovalSocketServer { payload in
            broker.submit(payload)
        }
        hostApprovalBroker = broker
        hostApprovalSocketServer = server
        guard server.start() else {
            model.reportRuntimeIssue(
                "无法启动本机审批桥接；远程审批将保持不可用。"
            )
            return
        }
        OpenUULogger.shared.info("AGENT", "approval_bridge_listening")
    }

    private func stopHostApprovalBridge() {
        hostApprovalSocketServer?.stop()
        hostApprovalSocketServer = nil
        hostApprovalBroker?.clearHandlers()
        hostApprovalBroker = nil
    }

    private func refreshObserverRuntimeState() -> Bool {
        guard let observerBridge else {
            return true
        }
        guard let statusJSON = observerBridge.agentStatusJSON() else {
            reportRuntimeErrorOnce("无法读取观察端 Agent 状态。", logCode: "observer_status_read")
            return false
        }
        let grantsJSON = observerBridge.agentGrantsJSON()
        let applied = model.applyObserverRuntimeState(
            statusJSON: statusJSON,
            grantsJSON: grantsJSON,
            now: Date()
        )
        if applied {
            lastReportedRuntimeError = nil
            renewApprovalGrantIfNeeded()
        }
        return applied
    }

    // MARK: - Agent frame callbacks

    private func handleHostFrame(_ frameJSON: String) {
        guard isStarted else {
            return
        }
        guard let frame = AgentMonitorRuntimePayloadCodec.decodeFrame(frameJSON) else {
            reportRuntimeErrorOnce(
                "收到无法解析的 Host Agent 帧信封。",
                logCode: "host_frame_decode"
            )
            return
        }
        switch frame.frameTag {
        case 10:
            resetHostProjectionCollector()
            let code = hostBridge.acceptAgentHello(
                accepted: true,
                supportedSourcesMask: Self.supportedSourcesMask,
                reasonCode: ""
            )
            if code != 0 {
                model.reportRuntimeIssue(
                    "接受观察端 Hello 失败：\(Self.describeError(code))"
                )
            }
            _ = refreshHostRuntimeState()
        case 12:
            let codingApproval = hostBridge.approveAgentCodingGrant()
            let pendingApprovalRaw = hostBridge.agentPendingApprovalGrantJSON()
            var codingNativeApproval: Int32 = -3
            if let pendingApprovalRaw,
               let data = pendingApprovalRaw.data(using: .utf8),
               let pendingApproval = try? JSONDecoder().decode(
                   AgentMonitorPendingApprovalGrant.self,
                   from: data
               ),
               pendingApproval.pending {
                installHostApprovalHookBestEffort()
                codingNativeApproval = hostBridge.approveAgentCodingApprovalGrant()
            }
            _ = refreshHostRuntimeState()
            if codingNativeApproval == 0 {
                model.reportRuntimeInfo(
                    "已根据主控端授权与当前 OpenUU 连接自动激活远程审批通道。"
                )
            } else if codingApproval == 0 {
                model.reportRuntimeInfo(
                    "已根据当前已连接的远控设备身份自动批准 Coding 模式只读订阅。"
                )
            } else if let pending = model.pendingHostSubscription, pending.codingMode {
                model.reportRuntimeInfo(
                    "Coding 模式自动授权未通过：当前原远控 Viewer 身份不匹配或已断开；已保留人工批准入口。"
                )
            } else if model.pendingHostSubscription != nil {
                model.reportRuntimeInfo("收到观察端订阅请求；请核对来源与范围后批准或拒绝。")
            }
        case 13, 14:
            refreshRuntimeState()
        case 15, 16:
            _ = refreshHostRuntimeState()
        case 22:
            handleHostApprovalDecisionFrame(frame)
            _ = refreshHostRuntimeState()
        default:
            _ = refreshHostRuntimeState()
        }
    }

    private func handleHostApprovalDecisionFrame(
        _ frame: AgentMonitorFrameEnvelope
    ) {
        guard let b64 = frame.frameProtobufB64,
              let frameData = Data(base64Encoded: b64),
              let decodedJSON = hostBridge.decodeAgentApprovalFrameJSON(
                  frameTag: 22,
                  frameBytes: frameData
              ) else {
            reportRuntimeErrorOnce(
                "无法解码远端审批决定；已拒绝执行。",
                logCode: "host_approval_decode"
            )
            return
        }
        let approvalID = AgentMonitorApprovalFrameDecoder.decodeDecisionApprovalID(
            decodedJSON
        )
        guard let resolvedJSON = hostBridge.resolveAgentApprovalDecisionJSON(
            decodedJSON
        ),
            let result = AgentMonitorApprovalWireCodec.decodeResult(resolvedJSON) else {
            if let approvalID, !approvalID.isEmpty {
                hostApprovalBroker?.resolve(
                    AgentMonitorApprovalResult(
                        approvalID: approvalID,
                        choice: nil,
                        status: .rejectedUnavailable,
                        resolvedAtMS: nil,
                        revision: nil
                    )
                )
            }
            reportRuntimeErrorOnce(
                "远端审批决定未通过核心校验；审批保持失败关闭。",
                logCode: "host_approval_resolve"
            )
            return
        }
        hostApprovalBroker?.resolve(result)
        if result.status == .deliveryFailed {
            model.reportRuntimeInfo("审批结果发送失败；请求保持待处理，可稍后重试。")
        }
    }

    private func handleObserverFrame(_ frameJSON: String) {
        guard isStarted, let observerBridge else {
            return
        }
        guard let frame = AgentMonitorRuntimePayloadCodec.decodeFrame(frameJSON) else {
            reportRuntimeErrorOnce(
                "收到无法解析的观察端 Agent 帧信封。",
                logCode: "observer_frame_decode"
            )
            return
        }
        switch frame.frameTag {
        case 11:
            _ = refreshObserverRuntimeState()
            let accepted = model.observerRuntimeObservation?.status.helloAckAccepted == true
            if accepted {
                let code = observerBridge.requestAgentSubscription(
                    supportedSourcesMask: Self.supportedSourcesMask,
                    ttlMS: Self.subscriptionTTLMS
                )
                if code != 0 {
                    let phase: AgentMonitorCodingModePhase = hasRevokedObserverProjectionGrant()
                        ? AgentMonitorCodingModePolicy.phaseAfterAuthorizationRevoked()
                        : .failed("发送 Coding 模式订阅请求失败：\(Self.describeError(code))")
                    model.reportRuntimeIssue(
                        "发送订阅请求失败：\(Self.describeError(code))"
                    )
                    updateCodingModePhase(phase)
                } else {
                    updateCodingModePhase(AgentMonitorCodingModePolicy.phaseAfterSubscriptionSent())
                }
            } else {
                model.reportRuntimeIssue("Host 未接受 Agent 握手；未发送订阅请求。")
                updateCodingModePhase(.failed("Host 未接受 Agent 握手；未发送 Coding 订阅请求。"))
            }
            _ = refreshObserverRuntimeState()
        case 13:
            _ = refreshObserverRuntimeState()
            let authorized = model.observerRuntimeObservation?.status.authorized == true
            if authorized {
                if model.observerAllowsSafeMetadata {
                    model.reportRuntimeInfo("Host 已批准订阅；观察端授权已写入本机授权库。")
                } else if model.observerNegotiatedSafeMetadata {
                    model.reportRuntimeIssue(
                        "Host 已批准订阅，但授权缺少 metadata.read；项目/会话名将显示为匿名别名。请重新连接并核对 Host 授权范围。"
                    )
                } else {
                    model.reportRuntimeIssue(
                        "Host 已批准订阅，但未协商安全元数据能力；项目/会话名将显示为匿名别名。请将远端 Host 升级到最新版并彻底退出重开后重新连接。"
                    )
                }
                requestApprovalGrantForCodingModeIfNeeded()
            } else {
                model.reportRuntimeIssue("Host 未批准该订阅请求；未写入授权。")
            }
            updateCodingModePhase(
                AgentMonitorCodingModePolicy.phaseAfterHostGrant(
                    authorized: authorized,
                    revoked: !authorized && hasRevokedObserverProjectionGrant()
                )
            )
        case 14:
            refreshRuntimeState()
            model.reportRuntimeInfo("收到 Host 撤销通知；观察端订阅已失效。")
            updateCodingModePhase(AgentMonitorCodingModePolicy.phaseAfterHostRevoked())
        case 15, 16:
            _ = refreshObserverRuntimeState()
            reconcileCodingModeWithRuntime()
            handleObserverProjectionFrame(frame)
        case 21:
            handleObserverApprovalRequestFrame(frame)
        case 23:
            handleObserverApprovalResultFrame(frame)
        case 24:
            handleObserverApprovalWithdrawFrame(frame)
        default:
            _ = refreshObserverRuntimeState()
        }
    }

    private func installHostApprovalHookBestEffort() {
        let hookStatus = AgentMonitorApprovalHookConfigInstaller.status()
        if !hookStatus.isInstalled,
           let preview = try? AgentMonitorApprovalHookConfigInstaller.previewInstall(),
           (try? AgentMonitorApprovalHookConfigInstaller.apply(preview)) != nil,
           preview.addedHookCount > 0 {
            OpenUULogger.shared.info("AGENT", "approval_hook_installed")
        }
    }

    private func activeObserverPeerDeviceID() -> String? {
        if let peer = model.observerRuntimeObservation?.status.peerDeviceID?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !peer.isEmpty {
            return peer
        }
        if let grantID = model.observerRuntimeObservation?.status.grantID,
           let matched = model.snapshot.authorizations.first(where: {
               $0.id == grantID && $0.runtimeRole == .observer
           }),
           let hostID = matched.hostDeviceID?
               .trimmingCharacters(in: .whitespacesAndNewlines),
           !hostID.isEmpty {
            return hostID
        }
        return nil
    }

    private func requestApprovalGrantForCodingModeIfNeeded() {
        guard codingModeDeviceID != nil,
              !didRequestObserverApprovalGrant,
              model.canRequestObserverApprovalGrant,
              let peerDeviceID = activeObserverPeerDeviceID(),
              model.isRemoteApprovalEnabled(for: peerDeviceID),
              let observerBridge else {
            return
        }
        didRequestObserverApprovalGrant = true
        let code = observerBridge.requestAgentApprovalGrant(ttlMS: Self.subscriptionTTLMS)
        _ = refreshObserverRuntimeState()
        if code == 0 {
            model.reportRuntimeInfo(
                "已按该设备持久化配置自动启用远程审批（有效期跟随 OpenUU 连接）。"
            )
        } else {
            didRequestObserverApprovalGrant = false
            model.reportRuntimeInfo(
                "远程审批通道尚未可用：\(Self.describeError(code))。"
            )
        }
    }

    private func renewApprovalGrantIfNeeded() {
        guard codingModeDeviceID != nil,
              let observerBridge,
              let status = model.observerRuntimeObservation?.status,
              status.connected,
              status.logicalOpen,
              status.authorized,
              let peerDeviceID = activeObserverPeerDeviceID(),
              model.isRemoteApprovalEnabled(for: peerDeviceID) else {
            return
        }
        if let active = model.activeApprovalGrant {
            let remaining = active.expiresAt.timeIntervalSince(model.referenceTime)
            if remaining > 7_200 {
                return
            }
            let code = observerBridge.requestAgentApprovalGrant(ttlMS: Self.subscriptionTTLMS)
            if code == 0 {
                OpenUULogger.shared.info("AGENT", "observer_approval_grant_renewed")
            }
        } else if !didRequestObserverApprovalGrant && model.canRequestObserverApprovalGrant {
            requestApprovalGrantForCodingModeIfNeeded()
        }
    }

    private func decodedApprovalFrameJSON(
        _ frame: AgentMonitorFrameEnvelope,
        bridge: OpenUUBridge
    ) -> String? {
        guard let b64 = frame.frameProtobufB64,
              let frameData = Data(base64Encoded: b64) else {
            return nil
        }
        return bridge.decodeAgentApprovalFrameJSON(
            frameTag: UInt32(frame.frameTag),
            frameBytes: frameData
        )
    }

    private func handleObserverApprovalRequestFrame(
        _ frame: AgentMonitorFrameEnvelope
    ) {
        guard let observerBridge,
              let decodedJSON = decodedApprovalFrameJSON(
                  frame,
                  bridge: observerBridge
              ),
              let request = AgentMonitorApprovalFrameDecoder.decodeRequestFrame(
                  decodedJSON
              ) else {
            reportRuntimeErrorOnce(
                "远端审批请求格式无效；已忽略。",
                logCode: "observer_approval_request_decode"
            )
            return
        }
        guard let status = model.observerRuntimeObservation?.status,
              status.connected,
              status.logicalOpen,
              status.authorized,
              model.hasActiveApprovalGrant else {
            reportRuntimeErrorOnce(
                "收到审批请求但缺少有效 NativeAction 授权；已拒绝展示。",
                logCode: "observer_approval_request_auth"
            )
            return
        }
        if model.upsertApprovalRequest(request) {
            model.reportRuntimeInfo(
                "收到远端审批请求：\(request.kind.displayName)。请在“授权”中核对后决定。"
            )
        }
    }

    private func handleObserverApprovalResultFrame(
        _ frame: AgentMonitorFrameEnvelope
    ) {
        guard let observerBridge,
              let decodedJSON = decodedApprovalFrameJSON(
                  frame,
                  bridge: observerBridge
              ),
              let result = AgentMonitorApprovalFrameDecoder.decodeResultFrame(
                  decodedJSON
              ) else {
            reportRuntimeErrorOnce(
                "远端审批回执格式无效；未更新审批状态。",
                logCode: "observer_approval_result_decode"
            )
            return
        }
        model.applyApprovalResult(result)
    }

    private func handleObserverApprovalWithdrawFrame(
        _ frame: AgentMonitorFrameEnvelope
    ) {
        guard let observerBridge,
              let decodedJSON = decodedApprovalFrameJSON(
                  frame,
                  bridge: observerBridge
              ),
              let withdraw = AgentMonitorApprovalFrameDecoder.decodeWithdrawFrame(
                  decodedJSON
              ) else {
            reportRuntimeErrorOnce(
                "远端审批撤回格式无效；未更新审批状态。",
                logCode: "observer_approval_withdraw_decode"
            )
            return
        }
        model.withdrawApprovalRequest(
            approvalID: withdraw.approvalID,
            reasonCode: withdraw.reasonCode
        )
    }

    private func handleObserverStatus(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }
        _ = refreshObserverRuntimeState()
        reconcileCodingModeWithRuntime()
        let lowered = trimmed.lowercased()
        if lowered.contains("reject")
            || lowered.contains("fail")
            || lowered.contains("error")
            || lowered.contains("denied")
            || lowered.contains("disconnect") {
            model.reportRuntimeIssue("观察端：\(trimmed)")
            updateCodingModePhase(.failed("观察端：\(trimmed)"))
        }
    }

    private func handleObserverProjectionFrame(_ frame: AgentMonitorFrameEnvelope) {
        guard frame.frameTag == 15 || frame.frameTag == 16 else {
            return
        }
        guard let observerBridge,
              let b64 = frame.frameProtobufB64,
              let frameData = Data(base64Encoded: b64),
              let decodedJSON = observerBridge.decodeAgentProjectionFrameJSON(
                frameTag: UInt32(frame.frameTag),
                frameBytes: frameData
              ),
              let payload = AgentMonitorProjectionWireCodec.decode(decodedJSON) else {
            reportRuntimeErrorOnce(
                "真实任务投影帧解码失败；未更新面板任务。",
                logCode: "observer_projection_decode"
            )
            return
        }
        guard let status = model.observerRuntimeObservation?.status,
              status.connected,
              status.logicalOpen,
              status.authorized else {
            reportRuntimeErrorOnce(
                "收到任务投影但观察端授权无效；已拒绝更新面板。",
                logCode: "observer_projection_auth"
            )
            return
        }
        let now = Date()
        let context = AgentMonitorProjectionMappingContext(
            preferredAuthorizationID: status.grantID,
            preferredAuthorizationRevision: status.grantRevision,
            authorizations: model.snapshot.authorizations,
            connection: model.snapshot.connection,
            notifications: model.snapshot.notifications,
            now: now,
            allowsSafeMetadata: AgentMonitorSafeMetadataPolicy.allowsLabels(
                status: status,
                authorizations: model.snapshot.authorizations,
                role: .observer,
                now: now
            )
        )
        switch payload {
        case .snapshot(let snapshotPayload):
            guard let incoming = AgentMonitorProjectionWireMapper.mapSnapshot(
                snapshotPayload,
                context: context
            ) else {
                reportRuntimeErrorOnce(
                    "任务投影快照不符合授权或安全契约；已忽略。",
                    logCode: "observer_projection_snapshot_map"
                )
                return
            }
            guard model.apply(snapshot: incoming, now: now) else {
                OpenUULogger.shared.debug("AGENT", "observer_projection_snapshot_ignored")
                return
            }
            OpenUULogger.shared.debug(
                "AGENT",
                "observer_projection_applied tag=15 tasks=\(model.snapshot.tasks.count)"
            )
            reportProjectionTaskCountIfNeeded(incoming.tasks.count)
        case .delta(let deltaPayload):
            guard let incoming = AgentMonitorProjectionWireMapper.mapDelta(
                deltaPayload,
                context: context
            ) else {
                reportRuntimeErrorOnce(
                    "任务投影增量不符合授权或安全契约；已忽略。",
                    logCode: "observer_projection_delta_map"
                )
                return
            }
            guard model.apply(delta: incoming, now: now) else {
                OpenUULogger.shared.debug("AGENT", "observer_projection_delta_ignored")
                return
            }
            OpenUULogger.shared.debug(
                "AGENT",
                "observer_projection_applied tag=16 tasks=\(model.snapshot.tasks.count)"
            )
            reportProjectionTaskCountIfNeeded(model.snapshot.tasks.count)
        }
    }

    // MARK: - Host approval/revoke actions

    func approvePendingApprovalGrant() -> AgentMonitorRuntimeActionResult {
        guard model.pendingApprovalGrantIsActive else {
            return .failure("审批授权请求已失效，未执行批准。")
        }
        let hookStatus = AgentMonitorApprovalHookConfigInstaller.status()
        var installedHookNow = false
        do {
            if !hookStatus.isInstalled {
                let preview = try AgentMonitorApprovalHookConfigInstaller.previewInstall()
                try AgentMonitorApprovalHookConfigInstaller.apply(preview)
                installedHookNow = preview.addedHookCount > 0
                if preview.addedHookCount > 0 {
                    OpenUULogger.shared.info("AGENT", "approval_hook_installed")
                }
            }
        } catch {
            return .failure("无法安装本机 Codex 审批 Hook，未授予远程审批权限。")
        }
        let code = hostBridge.approveAgentApprovalGrant()
        if code != 0, installedHookNow {
            if let rollback = try? AgentMonitorApprovalHookConfigInstaller.previewUninstall() {
                try? AgentMonitorApprovalHookConfigInstaller.apply(rollback)
            }
        }
        _ = refreshHostRuntimeState()
        guard code == 0 else {
            return .failure("批准远程审批授权失败：\(Self.describeError(code))")
        }
        return .success("已批准远程审批授权并安装本机 Codex Hook；请重新打开 Codex 会话使 Hook 生效。")
    }

    func rejectPendingApprovalGrant() -> AgentMonitorRuntimeActionResult {
        guard model.pendingApprovalGrant != nil else {
            return .failure("当前没有待处理的远程审批授权请求。")
        }
        let code = hostBridge.rejectAgentApprovalGrant(reasonCode: "user_denied")
        _ = refreshHostRuntimeState()
        guard code == 0 else {
            return .failure("拒绝远程审批授权失败：\(Self.describeError(code))")
        }
        return .success("已拒绝观察端的远程审批授权；未授予任何审批能力。")
    }

    func requestObserverApprovalGrant(
        ttlMS: UInt64
    ) -> AgentMonitorRuntimeActionResult {
        guard let observerBridge else {
            return .failure("当前没有已创建的观察端运行时，未启用远程审批。")
        }
        guard let status = model.observerRuntimeObservation?.status,
              status.connected,
              status.logicalOpen,
              status.authorized else {
            return .failure("当前 OpenUU 观察端未连接，无法启用远程审批。")
        }
        guard let features = status.negotiatedFeatures,
              (features & (1 << 7)) != 0 else {
            return .failure("当前连接的 Host 版本不支持远程审批能力。")
        }
        let effectiveTTL = min(max(ttlMS, 60_000), Self.subscriptionTTLMS)
        didRequestObserverApprovalGrant = true
        let code = observerBridge.requestAgentApprovalGrant(ttlMS: effectiveTTL)
        _ = refreshObserverRuntimeState()
        guard code == 0 else {
            didRequestObserverApprovalGrant = false
            return .failure("启用远程审批失败：\(Self.describeError(code))")
        }
        return .success("已开启远程审批授权，有效期跟随当前 OpenUU 连接状态。")
    }

    func sendApprovalDecision(
        _ payload: AgentMonitorApprovalDecisionPayload
    ) -> AgentMonitorRuntimeActionResult {
        guard let observerBridge else {
            return .failure("观察端运行时尚未就绪，未发送审批决定。")
        }
        guard let status = model.observerRuntimeObservation?.status,
              status.connected,
              status.logicalOpen,
              status.authorized,
              model.hasActiveApprovalGrant else {
            return .failure("远程审批授权无效或已过期，未发送决定。")
        }
        guard let json = AgentMonitorApprovalWireCodec.encodeDecision(payload) else {
            return .failure("审批决定编码失败，未发送。")
        }
        let code = observerBridge.sendAgentApprovalDecisionJSON(json)
        guard code == 0 else {
            return .failure("发送审批决定失败：\(Self.describeError(code))")
        }
        return .success("已发送审批决定；等待 Host 回执，不会自动重试。")
    }

    func approvePendingSubscription(
        _ pending: AgentMonitorPendingSubscription
    ) -> AgentMonitorRuntimeActionResult {
        guard pending.pending else {
            return .failure("待审批请求已失效。")
        }
        let code = hostBridge.approveAgentGrant()
        _ = refreshHostRuntimeState()
        guard code == 0 else {
            return .failure("批准订阅失败：\(Self.describeError(code))")
        }
        return .success("已批准观察端订阅；授权已持久化并加入发送队列。")
    }

    func rejectPendingSubscription(
        _ pending: AgentMonitorPendingSubscription
    ) -> AgentMonitorRuntimeActionResult {
        guard pending.pending else {
            return .failure("待审批请求已失效。")
        }
        let code = hostBridge.rejectAgentGrant(reasonCode: "user_denied")
        _ = refreshHostRuntimeState()
        guard code == 0 else {
            return .failure("拒绝订阅失败：\(Self.describeError(code))")
        }
        return .success("已拒绝观察端订阅请求，未授予任何权限。")
    }

    func revokeAuthorization(
        _ authorization: AgentMonitorAuthorization
    ) -> AgentMonitorRuntimeActionResult {
        guard authorization.revision > 0,
              let expectedRevision = UInt32(exactly: authorization.revision) else {
            return .failure("授权修订号无效，未调用核心撤销。")
        }
        let bridge: OpenUUBridge
        switch authorization.runtimeRole {
        case .observer:
            guard let observerBridge else {
                return .failure("观察端运行时已关闭，无法撤销该授权。")
            }
            bridge = observerBridge
        case .host, .none:
            bridge = hostBridge
        }
        let code = bridge.revokeAgentGrant(
            grantID: authorization.id,
            expectedRevision: expectedRevision,
            reasonCode: "user_revoked"
        )
        refreshRuntimeState()
        guard code == 0 else {
            return .failure("撤销授权失败：\(Self.describeError(code))")
        }
        if authorization.runtimeRole == .observer, codingModeDeviceID != nil {
            updateCodingModePhase(AgentMonitorCodingModePolicy.phaseAfterAuthorizationRevoked())
        }
        return .success(
            "已撤销“\(authorization.deviceAlias)”的 Agent 监控授权；原配对、远控与 Host 不受影响。"
        )
    }

    // MARK: - Observer connection actions

    func connectObserver(
        _ request: AgentMonitorObserverConnectionRequest
    ) -> AgentMonitorRuntimeActionResult {
        resetCodingModeState()
        return openObserverConnection(request)
    }

    /// Starts the single Coding-mode Observer session. The Host auto-approves
    /// through `openuu_agent_approve_coding_grant` only when the original
    /// remote-control Viewer session on that Host belongs to the same device.
    @discardableResult
    func startCodingObserver(
        deviceID: String,
        request: AgentMonitorObserverConnectionRequest
    ) -> AgentMonitorRuntimeActionResult {
        guard isStarted else {
            return .failure("Agent 监控运行时尚未启动。")
        }
        guard !deviceID.isEmpty else {
            return .failure("Coding 模式缺少设备标识。")
        }
        guard AgentMonitorCodingMode.isCodingSubscriptionID(request.subscriptionID) else {
            return .failure("Coding 模式订阅标识无效。")
        }
        if codingModeDeviceID == deviceID,
           case .revoked(let message) = codingModePhase {
            return .failure(message)
        }
        codingModeTimeoutTask?.cancel()
        codingModeTimeoutTask = nil
        applyCodingMode(deviceID: deviceID, phase: .connecting)
        let result = openObserverConnection(request)
        if !result.succeeded {
            applyCodingMode(deviceID: deviceID, phase: .failed(result.message))
            return result
        }
        let timeout = Self.codingModeHandshakeTimeoutNanoseconds
        codingModeTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: timeout)
            guard !Task.isCancelled, let self else {
                return
            }
            guard self.codingModeDeviceID == deviceID,
                  self.codingModePhase.isBusy else {
                return
            }
            self.applyCodingMode(
                deviceID: deviceID,
                phase: AgentMonitorCodingModePolicy.phaseAfterTimeout()
            )
        }
        return result
    }

    private func openObserverConnection(
        _ request: AgentMonitorObserverConnectionRequest
    ) -> AgentMonitorRuntimeActionResult {
        let bridge = observerBridge ?? OpenUUBridge()
        observerBridge = bridge
        let code = bridge.connectAgentClient(
            target: request.target,
            defaultPort: request.port,
            pin: request.pin,
            subscriptionID: request.subscriptionID,
            hostGeneration: 1,
            supportedSourcesMask: Self.supportedSourcesMask,
            onFrame: { [weak self] frameJSON in
                MainActor.assumeIsolated {
                    self?.handleObserverFrame(frameJSON)
                }
            },
            onStatus: { [weak self] message in
                MainActor.assumeIsolated {
                    self?.handleObserverStatus(message)
                }
            }
        )
        _ = refreshObserverRuntimeState()
        guard code == 0 else {
            return .failure("发起观察端连接失败：\(Self.describeError(code))")
        }
        return .success("已发起 Agent 观察端连接；正在自动建立 Coding 监控通道。")
    }

    func disconnectObserver() -> AgentMonitorRuntimeActionResult {
        resetCodingModeState()
        guard let observerBridge else {
            return .failure("当前没有已创建的观察端运行时。")
        }
        observerBridge.disconnectAgent()
        _ = refreshObserverRuntimeState()
        return .success("已断开 Agent 观察端；原 OpenUU 远控与 Host 不受影响。")
    }

    /// Stops the Coding-mode Observer session (if any) when its original
    /// remote-control connection is no longer connected.
    func stopCodingObserverIfNeeded(deviceID: String) {
        guard codingModeDeviceID == deviceID else {
            return
        }
        codingModeTimeoutTask?.cancel()
        codingModeTimeoutTask = nil
        applyCodingMode(
            deviceID: nil,
            phase: AgentMonitorCodingModePolicy.phaseAfterRemoteDisconnected()
        )
        observerBridge?.disconnectAgent()
        _ = refreshObserverRuntimeState()
        model.reportRuntimeInfo("原远控连接已断开；已停止该设备的 Coding 模式 Agent 观察端。")
    }

    private func reconcileCodingModeWithRuntime() {
        guard codingModeDeviceID != nil else {
            return
        }
        if codingModePhase.isBusy,
           let status = model.observerRuntimeObservation?.status,
           status.connected,
           status.logicalOpen,
           status.authorized,
           status.grantState == "active" {
            updateCodingModePhase(.active)
            requestApprovalGrantForCodingModeIfNeeded()
            return
        }
        guard codingModePhase == .active else {
            return
        }
        let reconciled = AgentMonitorCodingModePolicy.reconciledPhase(
            current: codingModePhase,
            observerStatus: model.observerRuntimeObservation?.status
        )
        if reconciled != codingModePhase {
            updateCodingModePhase(reconciled)
        }
    }

    private func updateHostProjectionRuntimeState() {
        guard isStarted, hasActiveHostGrant() else {
            resetHostProjectionCollector()
            return
        }
        if sourceCollector == nil {
            sourceCollector = makeHostSourceCollector()
            projectionGeneration &+= 1
            projectionPollQueued = false
            lastProjectionTaskCount = nil
            lastProjectionPollAt = nil
            OpenUULogger.shared.info("AGENT", "host_multisource_collector_started")
        }
        scheduleHostProjectionPoll()
    }

    private func resetHostProjectionCollector() {
        sourceCollector = nil
        projectionGeneration &+= 1
        projectionPollQueued = false
        lastProjectionPollAt = nil
        lastProjectionTaskCount = nil
    }

    private func makeHostSourceCollector() -> AgentMonitorMultiSourceCollector {
        let streamID = "agent-monitor-\(UUID().uuidString.lowercased())"
        return AgentMonitorMultiSourceCollector(
            streamID: streamID,
            codexConfiguration: AgentMonitorCodexCollectorConfiguration(
                streamID: streamID,
                metadataStore: AgentMonitorCodexMetadataStore()
            )
        )
    }

    func requestHostProjectionRefresh() {
        guard isStarted else {
            return
        }
        lastProjectionPollAt = nil
        sourceCollector?.requestForcedSnapshot()
        scheduleHostProjectionPoll()
    }

    private func hostSafeMetadataAllowed() -> Bool {
        guard let status = model.hostRuntimeObservation?.status else {
            return false
        }
        return AgentMonitorSafeMetadataPolicy.allowsLabels(
            status: status,
            authorizations: model.snapshot.authorizations,
            role: .host,
            now: model.referenceTime
        )
    }

    private func hasActiveHostGrant() -> Bool {
        guard let status = model.hostRuntimeObservation?.status else {
            return false
        }
        return status.connected
            && status.logicalOpen
            && status.authorized
            && status.grantState == "active"
            && !(status.grantID ?? "").isEmpty
    }

    private func scheduleHostProjectionPoll() {
        guard isStarted, hasActiveHostGrant() else {
            return
        }
        if sourceCollector == nil {
            sourceCollector = makeHostSourceCollector()
            projectionGeneration &+= 1
            projectionPollQueued = false
            lastProjectionTaskCount = nil
            lastProjectionPollAt = nil
        }
        if projectionPollScheduled {
            projectionPollQueued = true
            return
        }
        let currentDate = Date()
        if let lastProjectionPollAt,
           currentDate.timeIntervalSince(lastProjectionPollAt) < 2.0 {
            return
        }
        lastProjectionPollAt = currentDate
        guard let collector = sourceCollector else {
            return
        }
        let generation = projectionGeneration
        let includeMetadata = hostSafeMetadataAllowed()
        let allowToolTitles = model.allowToolDisplayTitlesPreference
        let hideSessionTitles = model.hideSessionTitlesPreference
        projectionPollScheduled = true
        projectionQueue.async { [weak self, collector] in
            let nowMs = UInt64(Date().timeIntervalSince1970 * 1_000)
            let hookEvents = AgentMonitorHookEventStore.readEvents(
                nowMs: nowMs,
                maxAgeMs: 1_800_000,
                maxCount: 400
            )
            let snapshotJSON = collector.poll(
                includeMetadata: includeMetadata,
                allowToolDisplayTitles: allowToolTitles,
                hideSessionTitles: hideSessionTitles,
                hookEvents: hookEvents
            )
            Task { @MainActor [weak self] in
                self?.finishHostProjectionPoll(
                    generation: generation,
                    snapshotJSON: snapshotJSON
                )
            }
        }
    }

    private func finishHostProjectionPoll(
        generation: UInt64,
        snapshotJSON: String?
    ) {
        projectionPollScheduled = false
        if generation == projectionGeneration,
           hasActiveHostGrant(),
           let snapshotJSON {
            let code = hostBridge.sendAgentProjectionSnapshotJSON(snapshotJSON)
            if code != 0 {
                reportRuntimeErrorOnce(
                    "发送真实任务投影失败：\(Self.describeError(code))",
                    logCode: "host_projection_send"
                )
                sourceCollector = nil
                projectionGeneration &+= 1
                projectionPollQueued = true
                lastProjectionPollAt = nil
            } else {
                OpenUULogger.shared.debug(
                    "AGENT",
                    "host_projection_sent bytes=\(snapshotJSON.utf8.count)"
                )
            }
        }
        if projectionPollQueued {
            projectionPollQueued = false
            scheduleHostProjectionPoll()
        }
    }

    private func reportProjectionTaskCountIfNeeded(_ count: Int) {
        guard lastProjectionTaskCount != count else {
            return
        }
        lastProjectionTaskCount = count
        OpenUULogger.shared.debug(
            "AGENT",
            "projection_synced tasks=\(count)"
        )
    }

    private func hasRevokedObserverProjectionGrant() -> Bool {
        model.snapshot.authorizations.contains { authorization in
            authorization.runtimeRole == .observer
                && authorization.direction == .hostToObserver
                && authorization.purpose == .statusProjection
                && authorization.isRevoked
        }
    }

    private func resetCodingModeState() {
        codingModeTimeoutTask?.cancel()
        codingModeTimeoutTask = nil
        didRequestObserverApprovalGrant = false
        applyCodingMode(deviceID: nil, phase: .idle)
    }

    private func updateCodingModePhase(_ phase: AgentMonitorCodingModePhase) {
        guard let deviceID = codingModeDeviceID else {
            return
        }
        applyCodingMode(deviceID: deviceID, phase: phase)
    }

    private func applyCodingMode(
        deviceID: String?,
        phase: AgentMonitorCodingModePhase
    ) {
        if !phase.isBusy {
            codingModeTimeoutTask?.cancel()
            codingModeTimeoutTask = nil
        }
        guard codingModeDeviceID != deviceID || codingModePhase != phase else {
            return
        }
        codingModeDeviceID = deviceID
        codingModePhase = phase
        onCodingModePhaseChanged?(deviceID, phase)
    }

    // MARK: - Helpers

    private func refreshBundleFreshnessWarning() {
        guard AgentMonitorBundleFreshness.installedExecutableChangedSinceLaunch() else {
            return
        }
        if !didReportStaleBundle {
            didReportStaleBundle = true
            OpenUULogger.shared.info("AGENT", "bundle_replaced_requires_restart")
        }
        model.reportRuntimeIssue(
            "OpenUU 安装包已在运行期间更新；当前进程仍是旧版本。请完全退出并重新打开 OpenUU，再重新连接以加载任务投影。"
        )
    }

    private func reportRuntimeErrorOnce(_ message: String, logCode: String) {
        if lastReportedRuntimeError == message {
            return
        }
        lastReportedRuntimeError = message
        let now = Date()
        let loggedRecently = lastLoggedRuntimeErrorAt.map {
            now.timeIntervalSince($0) < 300
        } ?? false
        let shouldLog = lastLoggedRuntimeErrorCode != logCode || !loggedRecently
        if shouldLog {
            lastLoggedRuntimeErrorCode = logCode
            lastLoggedRuntimeErrorAt = now
            OpenUULogger.shared.info("AGENT", "runtime_error code=\(logCode)")
        }
        model.reportRuntimeIssue(message)
    }

    static func describeError(_ code: Int32) -> String {
        switch code {
        case 0:
            return "成功"
        case -1:
            return "参数无效或 runtime 为空"
        case -2:
            return "字符串编码无效"
        case -3:
            return "没有待处理的 Agent 会话/订阅请求，或内部状态不可用"
        case -4:
            return "参数冲突/原因码或订阅时长无效，或授权无法安装/入队"
        case -5:
            return "Agent 发送队列已满，请稍后重试"
        case -6:
            return "授权、修订、时长或角色校验失败"
        case -7:
            return "授权存储读取或持久化失败"
        case -99:
            return "核心内部错误"
        default:
            return code > 0 ? "核心返回正值 \(code)" : "核心返回错误码 \(code)"
        }
    }
}

extension AgentMonitorMultiSourceCollector: @unchecked Sendable {}
