import Darwin
import Foundation

private func require(
    _ condition: @autoclosure () -> Bool,
    _ message: String,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    if !condition() {
        fputs("FAIL \(file):\(line): \(message)\n", stderr)
        fatalError(message)
    }
}

private func milliseconds(_ date: Date) -> UInt64 {
    UInt64(max(0, date.timeIntervalSince1970 * 1_000).rounded())
}

private final class LockedValue<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withValue<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

private func makeHookPayload(
    now: Date = Date(),
    approvalID: String = "apr_test_7f3c1a2b",
    metadataStore: AgentMonitorCodexMetadataStore = makeIsolatedMetadataStore()
) -> AgentMonitorApprovalHookPayload {
    let nowMS = milliseconds(now)
    return AgentMonitorApprovalHookPayload(
        approvalID: approvalID,
        taskID: "task:test-001",
        turnID: "turn:test-001",
        itemID: "item:test-001",
        kind: .command,
        title: "运行命令",
        detail: "printf hello",
        projectLabel: "OpenUU",
        taskLabel: "审批验收",
        createdAtMS: nowMS,
        expiresAtMS: nowMS + 240_000
    )
}

private func makeIsolatedMetadataStore() -> AgentMonitorCodexMetadataStore {
    let url = URL(
        fileURLWithPath: NSTemporaryDirectory(),
        isDirectory: true
    ).appendingPathComponent("openuu-approval-tests-missing-\(UUID().uuidString).sqlite")
    return AgentMonitorCodexMetadataStore(
        databaseURL: url,
        busyTimeoutMilliseconds: 0
    )
}

private func makeSocketClient(
    path: String,
    request: String
) -> AgentMonitorApprovalHookWireResponse? {
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    defer { Darwin.close(fd) }

    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    let maxLength = MemoryLayout.size(ofValue: address.sun_path) - 1
    guard !bytes.isEmpty, bytes.count <= maxLength else { return nil }
    withUnsafeMutablePointer(to: &address.sun_path) { pointer in
        let raw = UnsafeMutableRawPointer(pointer).assumingMemoryBound(to: UInt8.self)
        for (index, byte) in bytes.enumerated() {
            raw[index] = byte
        }
        raw[bytes.count] = 0
    }
    let connected = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
            Darwin.connect(
                fd,
                sockaddrPointer,
                socklen_t(MemoryLayout<sockaddr_un>.size)
            )
        }
    }
    guard connected == 0 else { return nil }

    let outbound = Data((request + "\n").utf8)
    let wrote = outbound.withUnsafeBytes { rawBuffer -> Bool in
        guard let base = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
            return false
        }
        var offset = 0
        while offset < outbound.count {
            let result = Darwin.write(fd, base.advanced(by: offset), outbound.count - offset)
            if result <= 0 { return false }
            offset += result
        }
        return true
    }
    guard wrote else { return nil }

    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    _ = setsockopt(
        fd,
        SOL_SOCKET,
        SO_RCVTIMEO,
        &timeout,
        socklen_t(MemoryLayout<timeval>.size)
    )
    var response = Data()
    var buffer = [UInt8](repeating: 0, count: 1_024)
    while response.count < 16_384 {
        let count = Darwin.read(fd, &buffer, buffer.count)
        if count <= 0 { break }
        response.append(contentsOf: buffer.prefix(count))
        if let newline = response.firstIndex(of: 0x0A) {
            response = response.prefix(upTo: newline)
            break
        }
    }
    guard !response.isEmpty else { return nil }
    return try? JSONDecoder().decode(
        AgentMonitorApprovalHookWireResponse.self,
        from: response
    )
}

@main
@MainActor
struct AgentMonitorApprovalTests {
    static let now = Date(timeIntervalSinceReferenceDate: 810_000_000)

    static func main() {
        run("hook sanitizer drops command text, secrets and private fields", testSanitizer)
        run("labels, tokens and approval frames validate strictly", testWireValidation)
        run("pending approval grant lifecycle fails closed", testPendingGrant)
        run("approval model requires explicit confirmation and applied result", testApprovalModel)
        run("host broker resolves only an applied decision", testHostBroker)
        run("approval socket server rejects invalid input and returns decision", testSocketServer)
        run("hook config install/uninstall preserves third-party hooks", testHookConfig)
        print("AgentMonitorApprovalTests: all assertions passed!")
    }

    static func run(_ name: String, _ body: () throws -> Void) {
        do {
            try body()
            print("  ok  \(name)")
        } catch {
            fputs("FAIL: \(name): \(error)\n", stderr)
            fatalError("\(name): \(error)")
        }
    }

    static func testSanitizer() throws {
        let input: [String: Any] = [
            "hook_event_name": "PermissionRequest",
            "session_id": "session-fixture-001",
            "turn_id": "turn-fixture-001",
            "tool_name": "Bash",
            "tool_input": [
                "command": "curl -H 'Authorization: Bearer abcdefghijklmnop' --token supersecretvalue --output /Users/fixture/private-project/report.txt https://example.test/private",
            ],
            "cwd": "/Users/fixture/private-project",
            "transcript_path": "/Users/fixture/.codex/sessions/secret.jsonl",
            "prompt": "do not transmit this prompt",
        ]
        let raw = try JSONSerialization.data(withJSONObject: input)
        let metadataStore = makeIsolatedMetadataStore()
        let payload = AgentMonitorApprovalSanitizer.makeHookPayload(
            from: raw,
            metadataStore: metadataStore,
            now: now
        )
        require(payload != nil, "valid hook input must produce a payload")
        let unwrapped = payload!
        require(unwrapped.kind == .command, "Bash must map to command approval")
        require(!unwrapped.detail.contains("curl"), "command text must not be transmitted")
        require(!unwrapped.detail.contains("abcdefghijklmnop"), "Bearer token must not be transmitted")
        require(!unwrapped.detail.contains("supersecretvalue"), "sensitive flag must not be transmitted")
        require(!unwrapped.detail.contains("report.txt"), "file paths must not be transmitted")
        require(!unwrapped.detail.contains("example.test"), "URL hosts must not be transmitted")
        require(
            unwrapped.detail.contains("命令文本、参数、路径与输出未传输"),
            "command approval must use a fixed privacy-safe summary"
        )
        let serialized = unwrapped.requestJSON ?? ""
        require(!serialized.contains("transcript"), "transcript path must never be serialized")
        require(
            !serialized.contains("/Users/fixture/private-project"),
            "full cwd path must never be serialized"
        )
        require(!serialized.contains("do not transmit"), "prompt must never be serialized")
        require(unwrapped.turnID.hasPrefix("turn:"), "turn ID must be pseudonymous")
        require(unwrapped.taskID.hasPrefix("task:"), "task ID must be pseudonymous")

        let ffiJSON = unwrapped.ffiRequestJSON ?? ""
        require(ffiJSON.contains("\"approval_id\""), "FFI request must carry approval ID")
        require(!ffiJSON.contains("transcript_path"), "FFI request must use a field allowlist")
        require(!ffiJSON.contains("cwd"), "FFI request must not carry cwd")

        for command in [
            #"curl -H 'Authorization: Basic dXNlcjpwYXNz' -d '{"password":"foo"}' postgres://u:secret@h/db"#,
            "cat credentials.txt",
            "psql postgres://user:p@ssword@db.internal/private_schema",
        ] {
            let variant: [String: Any] = [
                "hook_event_name": "PermissionRequest",
                "session_id": "session-fixture-002",
                "turn_id": "turn-fixture-002",
                "tool_name": "Bash",
                "tool_input": ["command": command],
                "cwd": "/Users/fixture/private-project",
            ]
            let variantData = try JSONSerialization.data(withJSONObject: variant)
            let variantPayload = AgentMonitorApprovalSanitizer.makeHookPayload(
                from: variantData,
                metadataStore: metadataStore,
                now: now
            )
            require(variantPayload != nil, "valid command approval must still be generated")
            let variantJSON = variantPayload?.ffiRequestJSON ?? ""
            require(!variantJSON.contains("dXNlcjpwYXNz"), "Basic credential must never serialize")
            require(!variantJSON.contains("credentials.txt"), "relative filename must never serialize")
            require(!variantJSON.contains("postgres://"), "non-HTTP URLs must never serialize")
            require(!variantJSON.contains("p@ssword"), "URL password must never serialize")
            require(!variantJSON.contains("private_schema"), "URL path must never serialize")
        }

        var invalid = input
        invalid["hook_event_name"] = "Stop"
        let invalidData = try JSONSerialization.data(withJSONObject: invalid)
        require(
            AgentMonitorApprovalSanitizer.makeHookPayload(from: invalidData, now: now) == nil,
            "non-PermissionRequest hook events must be ignored"
        )
        var missing = input
        missing.removeValue(forKey: "turn_id")
        let missingData = try JSONSerialization.data(withJSONObject: missing)
        require(
            AgentMonitorApprovalSanitizer.makeHookPayload(from: missingData, now: now) == nil,
            "missing turn ID must fail closed"
        )
        let oversized = Data(repeating: 0x20, count: 65_537)
        require(
            AgentMonitorApprovalSanitizer.makeHookPayload(
                from: oversized,
                metadataStore: metadataStore,
                now: now
            ) == nil,
            "oversized hook input must be rejected"
        )

        let fileInput: [String: Any] = [
            "hook_event_name": "PermissionRequest",
            "session_id": "session-fixture-002",
            "turn_id": "turn-fixture-002",
            "tool_name": "apply_patch",
            "tool_input": """
            *** Begin Patch
            *** Update File: /Users/fixture/private-project/Secret.swift
            *** Add File: private/credentials.txt
            *** End Patch
            """,
        ]
        let filePayload = AgentMonitorApprovalSanitizer.makeHookPayload(
            from: try JSONSerialization.data(withJSONObject: fileInput),
            metadataStore: metadataStore,
            now: now
        )
        require(filePayload?.kind == .fileChange, "patch requests must map to file-change approval")
        require(filePayload?.detail.contains("2 个目标") == true, "file-change summary must include target count")
        require(filePayload?.detail.contains("Secret") == false, "file names must not be transmitted")
        require(filePayload?.detail.contains("credentials") == false, "relative paths must not be transmitted")
    }

    static func testWireValidation() throws {
        require(
            !AgentMonitorApprovalWireCodec.isValidLabel("/Users/fixture/file", maxBytes: 120),
            "absolute paths must be rejected as labels"
        )
        require(
            !AgentMonitorApprovalWireCodec.isValidLabel("line\nbreak", maxBytes: 120),
            "control characters must be rejected as labels"
        )
        require(
            !AgentMonitorApprovalWireCodec.isValidLabel("a\u{202E}b", maxBytes: 120),
            "bidi overrides must be rejected as labels"
        )
        require(
            AgentMonitorApprovalWireCodec.isValidLabel("OpenUU 验收 👩‍💻", maxBytes: 120),
            "safe labels including Emoji ZWJ must be accepted"
        )
        require(
            !AgentMonitorApprovalWireCodec.isToken("not a token", maxLength: 128),
            "whitespace must be rejected in tokens"
        )
        require(
            !AgentMonitorApprovalWireCodec.isValidApprovalText("x\ny", maxBytes: 80, allowEmpty: false),
            "titles must remain single-line"
        )

        let payload = makeHookPayload(now: now)
        let requestWrapper = """
        {"frame_tag":21,"approval_request":{"approval_id":"\(payload.approvalID)","task_id":"\(payload.taskID)","turn_id":"\(payload.turnID)","item_id":"\(payload.itemID)","kind":"command","title":"运行命令","detail":"printf hello","revision":1,"created_at_ms":\(payload.createdAtMS),"expires_at_ms":\(payload.expiresAtMS)}}
        """
        let decodedRequest = AgentMonitorApprovalFrameDecoder.decodeRequestFrame(requestWrapper)
        require(decodedRequest?.approvalID == payload.approvalID, "request frame must decode")
        let badWrapper = requestWrapper.replacingOccurrences(
            of: "\"detail\":\"printf hello\"",
            with: "\"detail\":\"line\\nbreak\""
        )
        require(
            AgentMonitorApprovalFrameDecoder.decodeRequestFrame(badWrapper) == nil,
            "newline in approval detail must be rejected"
        )

        let decision = AgentMonitorApprovalDecisionPayload(
            approvalID: payload.approvalID,
            expectedRevision: 1,
            choice: .deny,
            idempotencyKey: "apr-decision-1234567890"
        )
        let decisionJSON = AgentMonitorApprovalWireCodec.encodeDecision(decision) ?? ""
        require(
            AgentMonitorApprovalWireCodec.decodeDecision(decisionJSON) == decision,
            "decision JSON must round-trip"
        )

        let resultWrapper = """
        {"frame_tag":23,"approval_result":{"approval_id":"\(payload.approvalID)","revision":1,"choice":"approve","status":"applied","resolved_at_ms":\(milliseconds(now))}}
        """
        let result = AgentMonitorApprovalFrameDecoder.decodeResultFrame(resultWrapper)
        require(result?.status == .applied && result?.choice == .approve, "result frame must decode")

        let withdrawWrapper = """
        {"frame_tag":24,"approval_withdraw":{"approval_id":"\(payload.approvalID)","revision":1,"reason_code":"expired"}}
        """
        let withdraw = AgentMonitorApprovalFrameDecoder.decodeWithdrawFrame(withdrawWrapper)
        require(withdraw?.approvalID == payload.approvalID, "withdraw frame must decode")

        let decisionWrapper = """
        {"frame_tag":22,"approval_decision":{"approval_id":"\(payload.approvalID)","expected_revision":1,"choice":"deny","idempotency_key":"apr-decision-1234567890","decided_at_ms":\(milliseconds(now))}}
        """
        require(
            AgentMonitorApprovalFrameDecoder.decodeDecisionApprovalID(decisionWrapper)
                == payload.approvalID,
            "decision wrapper must expose approval ID"
        )
    }

    static func testPendingGrant() throws {
        let nowMS = milliseconds(now)
        let active = AgentMonitorPendingApprovalGrant(
            pending: true,
            subjectDeviceID: "subject-device-12345678",
            scopes: ["approval.read", "approval.decide"],
            expectedRevision: 1,
            expiresAtMS: nowMS + 240_000,
            direction: "observer_to_host",
            purpose: "native_action",
            hostGeneration: 1
        )
        require(active.isActive(at: now), "valid native-action grant must be active")
        require(active.isActive(at: now.addingTimeInterval(239.9)), "grant must remain active before TTL")
        require(!active.isActive(at: now.addingTimeInterval(241)), "grant must expire after TTL")

        let wrongDirection = AgentMonitorPendingApprovalGrant(
            pending: true,
            subjectDeviceID: "subject-device-12345678",
            scopes: ["approval.read", "approval.decide"],
            expectedRevision: 1,
            expiresAtMS: nowMS + 240_000,
            direction: "host_to_observer",
            purpose: "native_action",
            hostGeneration: 1
        )
        require(!wrongDirection.isActive(at: now), "wrong direction must fail closed")

        let missingScope = AgentMonitorPendingApprovalGrant(
            pending: true,
            subjectDeviceID: "subject-device-12345678",
            scopes: ["approval.read"],
            expectedRevision: 1,
            expiresAtMS: nowMS + 240_000,
            direction: "observer_to_host",
            purpose: "native_action",
            hostGeneration: 1
        )
        require(!missingScope.isActive(at: now), "missing approval.decide scope must fail closed")

        let wrongPurpose = AgentMonitorPendingApprovalGrant(
            pending: true,
            subjectDeviceID: "subject-device-12345678",
            scopes: ["approval.read", "approval.decide"],
            expectedRevision: 1,
            expiresAtMS: nowMS + 240_000,
            direction: "observer_to_host",
            purpose: "status_projection",
            hostGeneration: 1
        )
        require(!wrongPurpose.isActive(at: now), "status projection purpose must not authorize approvals")

        let model = AgentMonitorPanelModel(
            snapshot: AgentMonitorSampleData.snapshot(at: now),
            now: now
        )
        let grantJSON = String(
            data: try JSONEncoder().encode(active),
            encoding: .utf8
        ) ?? ""
        require(
            model.applyHostPendingApprovalGrantJSON(grantJSON, now: now),
            "pending grant JSON must update the model"
        )
        require(model.pendingApprovalGrantIsActive, "pending grant must be active in model")

        var approved = false
        model.approveApprovalGrantHandler = {
            approved = true
            return .success("approved")
        }
        require(model.approvePendingApprovalGrant(), "approval handler success must clear pending grant")
        require(approved && model.pendingApprovalGrant == nil, "approved grant must not remain pending")

        require(
            model.applyHostPendingApprovalGrantJSON(grantJSON, now: now.addingTimeInterval(1)),
            "a later pending request must refresh the model"
        )
        var rejected = false
        model.rejectApprovalGrantHandler = {
            rejected = true
            return .success("rejected")
        }
        require(model.rejectPendingApprovalGrant(), "reject handler must clear pending grant")
        require(rejected && model.pendingApprovalGrant == nil, "rejected grant must not remain pending")
    }

    static func testApprovalModel() throws {
        var snapshot = AgentMonitorSampleData.snapshot(at: now)
        snapshot.authorizations.append(
            AgentMonitorAuthorization(
                id: "grant-native-action",
                deviceAlias: "本机观察端",
                hostAlias: "主机 test",
                direction: .observerToHost,
                purpose: .nativeAction,
                revision: 1,
                issuedAt: now,
                expiresAt: now.addingTimeInterval(240),
                scopes: ["approval.read", "approval.decide"],
                isMuted: false,
                revokedAt: nil,
                revokedReason: nil,
                runtimeRole: .observer,
                hostDeviceID: "host-test"
            )
        )
        let model = AgentMonitorPanelModel(snapshot: snapshot, now: now)
        require(model.hasActiveApprovalGrant, "native-action grant must enable approval decisions")

        let nowMS = milliseconds(now)
        let request = AgentMonitorApprovalRequest(
            approvalID: "apr_model_test_001",
            taskID: "task:mismatched-session-hash",
            turnID: "turn-sample-01-2",
            itemID: "item:model-test",
            kind: .command,
            title: "运行命令",
            detail: "printf hello",
            revision: 1,
            createdAtMS: nowMS,
            expiresAtMS: nowMS + 240_000,
            projectLabel: nil,
            taskLabel: nil,
            hostAlias: nil
        )
        require(model.upsertApprovalRequest(request), "approval request must be stored")
        let stored = model.approvalItems.first
        require(
            stored?.request.projectLabel == "示例项目 A",
            "turn ID must enrich project metadata when session task IDs differ"
        )
        require(
            model.beginApprovalDecision(request.approvalID, choice: .approve),
            "first click must enter confirmation"
        )
        let confirming = model.approvalItems.first {
            $0.id == request.approvalID
        }
        require(
            confirming?.isPendingConfirmation == true && confirming?.isSending == false,
            "first click must only enter confirmation without sending"
        )
        let pendingTask = model.snapshot.tasks.first {
            $0.id == "task-sample-approval"
        }!
        require(model.hasPendingHighlight(pendingTask), "pending task starts highlighted")

        var sent: AgentMonitorApprovalDecisionPayload?
        model.sendApprovalDecisionHandler = { payload in
            sent = payload
            return .success("sent")
        }
        require(
            model.confirmApprovalDecision(request.approvalID).succeeded,
            "confirmed decision must be sent"
        )
        require(sent?.approvalID == request.approvalID, "decision payload must bind approval ID")
        model.applyApprovalResult(
            AgentMonitorApprovalResult(
                approvalID: request.approvalID,
                choice: .approve,
                status: .rejectedExpired,
                resolvedAtMS: nowMS,
                revision: 1
            )
        )
        require(model.hasPendingHighlight(pendingTask), "non-applied result must keep yellow highlight")

        let failedRequest = AgentMonitorApprovalRequest(
            approvalID: "apr_model_test_002",
            taskID: "task-sample-approval",
            turnID: "turn-sample-01-2",
            itemID: "item:model-test-2",
            kind: .permissions,
            title: "请求权限",
            detail: "现场确认",
            revision: 1,
            createdAtMS: nowMS,
            expiresAtMS: nowMS + 240_000,
            projectLabel: nil,
            taskLabel: nil,
            hostAlias: nil
        )
        require(model.upsertApprovalRequest(failedRequest), "second approval request must be stored")
        require(
            model.beginApprovalDecision(failedRequest.approvalID, choice: .deny),
            "second approval must enter confirmation"
        )
        require(
            model.confirmApprovalDecision(failedRequest.approvalID).succeeded,
            "confirmed deny must be sent"
        )
        model.applyApprovalResult(
            AgentMonitorApprovalResult(
                approvalID: failedRequest.approvalID,
                choice: .deny,
                status: .applied,
                resolvedAtMS: nowMS,
                revision: 1
            )
        )
        require(
            !model.hasPendingHighlight(pendingTask),
            "applied decision must clear the matching pending task even when task IDs differ"
        )

        // Without a native-action grant, confirmation must not send a payload.
        let noGrantModel = AgentMonitorPanelModel(
            snapshot: AgentMonitorSampleData.snapshot(at: now),
            now: now
        )
        require(noGrantModel.upsertApprovalRequest(request), "request can be displayed without grant")
        require(
            noGrantModel.beginApprovalDecision(request.approvalID, choice: .approve),
            "request without grant may still enter confirmation"
        )
        var leakedSend = false
        noGrantModel.sendApprovalDecisionHandler = { _ in
            leakedSend = true
            return .success("unexpected")
        }
        require(
            !noGrantModel.confirmApprovalDecision(request.approvalID).succeeded,
            "confirmation without grant must fail closed"
        )
        require(!leakedSend, "unavailable grant must not invoke transport")
    }

    static func testHostBroker() throws {
        let broker = AgentMonitorApprovalHostBroker()
        let sent = DispatchSemaphore(value: 0)
        broker.configure(
            sendRequest: { _ in
                sent.signal()
                return 0
            },
            withdrawRequest: { _ in }
        )
        let payload = makeHookPayload(now: Date())
        let resultBox = LockedValue<AgentMonitorApprovalHookDecision?>(nil)
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            let decision = broker.submit(payload, now: Date())
            resultBox.withValue { $0 = decision }
            finished.signal()
        }
        require(sent.wait(timeout: .now() + 2) == .success, "broker must queue request")
        let id = payload.approvalID
        let resolvedAt = milliseconds(Date())
        broker.resolve(
            AgentMonitorApprovalResult(
                approvalID: id,
                choice: .approve,
                status: .applied,
                resolvedAtMS: resolvedAt,
                revision: 1
            )
        )
        require(finished.wait(timeout: .now() + 2) == .success, "broker must resolve applied decision")
        require(resultBox.withValue { $0 } == .allow, "only applied approval may allow the hook")

        let expiredPayload = AgentMonitorApprovalHookPayload(
            approvalID: "apr_expired_test",
            taskID: payload.taskID,
            turnID: payload.turnID,
            itemID: payload.itemID,
            kind: payload.kind,
            title: payload.title,
            detail: payload.detail,
            projectLabel: payload.projectLabel,
            taskLabel: payload.taskLabel,
            createdAtMS: payload.createdAtMS,
            expiresAtMS: payload.createdAtMS + 1
        )
        require(
            broker.submit(expiredPayload, now: Date()) == .unavailable,
            "expired approval must fail closed"
        )

        let denied = DispatchSemaphore(value: 0)
        let denyBox = LockedValue<AgentMonitorApprovalHookDecision?>(nil)
        broker.configure(
            sendRequest: { _ in
                denied.signal()
                return 0
            },
            withdrawRequest: { _ in }
        )
        let denyPayload = makeHookPayload(
            now: Date(),
            approvalID: "apr_deny_test_001"
        )
        DispatchQueue.global().async {
            let decision = broker.submit(denyPayload, now: Date())
            denyBox.withValue { $0 = decision }
            finished.signal()
        }
        require(denied.wait(timeout: .now() + 2) == .success, "broker must queue deny test")
        broker.resolve(
            AgentMonitorApprovalResult(
                approvalID: denyPayload.approvalID,
                choice: .deny,
                status: .applied,
                resolvedAtMS: resolvedAt,
                revision: 1
            )
        )
        require(finished.wait(timeout: .now() + 2) == .success, "broker must resolve deny decision")
        require(denyBox.withValue { $0 } == .deny, "applied deny must remain deny")

        broker.clearHandlers()
    }

    static func testSocketServer() throws {
        let token = UUID().uuidString.prefix(8)
        let socketPath = "/private/tmp/ouu-ap-\(token).sock"
        try? FileManager.default.removeItem(atPath: socketPath)
        defer { try? FileManager.default.removeItem(atPath: socketPath) }
        let server = AgentMonitorApprovalSocketServer(socketPath: socketPath) { payload in
            payload.kind == .command ? .deny : .unavailable
        }
        require(server.start(), "socket server must start")
        defer { server.stop() }

        let validRequest = AgentMonitorApprovalWireCodec.encodeHookRequest(
            makeHookPayload(now: Date())
        ) ?? ""
        let response = makeSocketClient(path: socketPath, request: validRequest)
        require(response?.decision == .deny, "socket handler decision must round-trip")

        let badPayload = """
        {"event":"approval_request","payload":{"approval_id":"bad","task_id":"task:x","turn_id":"turn:x","item_id":"item:x","kind":"command","title":"x","detail":"x","project_label":"/private/path","task_label":"x","created_at_ms":1,"expires_at_ms":2}}
        """
        let rejected = makeSocketClient(path: socketPath, request: badPayload)
        require(rejected == nil, "invalid hook payload must receive no decision")
    }

    static func testHookConfig() throws {
        let previousConfig = ProcessInfo.processInfo.environment["OPENUU_CONFIG_DIR"]
        let root = URL(
            fileURLWithPath: NSTemporaryDirectory(),
            isDirectory: true
        ).appendingPathComponent("openuu-approval-config-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            if let previousConfig {
                previousConfig.withCString { _ = setenv("OPENUU_CONFIG_DIR", $0, 1) }
            } else {
                _ = unsetenv("OPENUU_CONFIG_DIR")
            }
            try? FileManager.default.removeItem(at: root)
        }
        let configDir = root.appendingPathComponent("config", isDirectory: true)
        configDir.path.withCString { _ = setenv("OPENUU_CONFIG_DIR", $0, 1) }
        let configURL = root.appendingPathComponent("hooks.json")
        let original: [String: Any] = [
            "other": true,
            "hooks": [
                "Stop": [
                    ["hooks": [["type": "command", "command": "/usr/bin/true"]]],
                ],
                "PermissionRequest": [
                    ["hooks": [["type": "command", "command": "/usr/bin/echo third-party"]]],
                ],
            ],
        ]
        let originalData = try JSONSerialization.data(
            withJSONObject: original,
            options: [.prettyPrinted, .sortedKeys]
        )
        try originalData.write(to: configURL)

        let preview = try AgentMonitorApprovalHookConfigInstaller.previewInstall(
            configURL: configURL,
            now: now
        )
        require(preview.changed && preview.addedHookCount == 1, "install must add exactly one managed hook")
        try AgentMonitorApprovalHookConfigInstaller.apply(preview)
        require(
            AgentMonitorApprovalHookConfigInstaller.status(configURL: configURL).isInstalled,
            "managed hook must be detected after apply"
        )
        let installed = try JSONSerialization.jsonObject(
            with: Data(contentsOf: configURL)
        ) as! [String: Any]
        require(installed["other"] as? Bool == true, "unrelated config keys must be preserved")
        let installedHooks = installed["hooks"] as! [String: Any]
        let stopHooks = installedHooks["Stop"] as! [[String: Any]]
        require(
            (stopHooks.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String
                == "/usr/bin/true",
            "third-party Stop hook must be preserved"
        )
        let permissionHooks = installedHooks["PermissionRequest"] as! [[String: Any]]
        let commands = permissionHooks.flatMap {
            ($0["hooks"] as? [[String: Any]]) ?? []
        }.compactMap { $0["command"] as? String }
        require(commands.contains("/usr/bin/echo third-party"), "third-party PermissionRequest hook must remain")
        require(commands.count == 2, "managed hook must be appended without replacing existing entries")
        require(
            preview.backupURL.map { FileManager.default.fileExists(atPath: $0.path) } == true,
            "install must write a backup before replacing config"
        )
        let secondPreview = try AgentMonitorApprovalHookConfigInstaller.previewInstall(
            configURL: configURL,
            now: now
        )
        require(!secondPreview.changed, "install must be idempotent")

        let stalePreview = try AgentMonitorApprovalHookConfigInstaller.previewUninstall(
            configURL: configURL,
            now: now
        )
        try Data("{}\n".utf8).write(to: configURL)
        var staleFailed = false
        do {
            try AgentMonitorApprovalHookConfigInstaller.apply(stalePreview)
        } catch AgentMonitorApprovalHookConfigError.stalePreview {
            staleFailed = true
        }
        require(staleFailed, "stale preview must be rejected")

        try Data(
            try JSONSerialization.data(
                withJSONObject: installed,
                options: [.prettyPrinted, .sortedKeys]
            )
        ).write(to: configURL)
        let uninstallPreview = try AgentMonitorApprovalHookConfigInstaller.previewUninstall(
            configURL: configURL,
            now: now
        )
        require(uninstallPreview.changed && uninstallPreview.removedHookCount == 1, "uninstall must remove only managed hook")
        try AgentMonitorApprovalHookConfigInstaller.apply(uninstallPreview)
        require(
            !AgentMonitorApprovalHookConfigInstaller.status(configURL: configURL).isInstalled,
            "uninstall must clear managed hook status"
        )
        let restored = try JSONSerialization.jsonObject(
            with: Data(contentsOf: configURL)
        ) as! [String: Any]
        let restoredHooks = restored["hooks"] as! [String: Any]
        let restoredStop = restoredHooks["Stop"] as! [[String: Any]]
        require(
            (restoredStop.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String
                == "/usr/bin/true",
            "uninstall must preserve third-party Stop hook"
        )
        let restoredPermissions = restoredHooks["PermissionRequest"] as! [[String: Any]]
        let restoredCommands = restoredPermissions.flatMap {
            ($0["hooks"] as? [[String: Any]]) ?? []
        }.compactMap { $0["command"] as? String }
        require(restoredCommands == ["/usr/bin/echo third-party"], "uninstall must leave third-party hook intact")

        let invalidURL = root.appendingPathComponent("invalid-hooks.json")
        try Data("{\"hooks\":{\"PermissionRequest\":\"invalid\"}}\n".utf8).write(to: invalidURL)
        var invalidFailed = false
        do {
            _ = try AgentMonitorApprovalHookConfigInstaller.previewInstall(
                configURL: invalidURL,
                now: now
            )
        } catch AgentMonitorApprovalHookConfigError.unsupportedConfigShape {
            invalidFailed = true
        }
        require(invalidFailed, "unsupported hook shapes must not be overwritten")
    }
}
