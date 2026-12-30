import Darwin
import Foundation

enum AgentMonitorApprovalPaths {
    static let hookArgument = "--agent-approval-hook"

    static var configDirectory: URL {
        if let custom = ProcessInfo.processInfo.environment["OPENUU_CONFIG_DIR"],
           !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("openuu", isDirectory: true)
    }

    static var socketURL: URL {
        let preferred = configDirectory.appendingPathComponent("agent-approval.sock")
        if preferred.path.utf8.count < 100 {
            return preferred
        }
        return URL(
            fileURLWithPath: NSTemporaryDirectory(),
            isDirectory: true
        ).appendingPathComponent("openuu-agent-approval-\(getuid()).sock")
    }

    static var codexHooksURL: URL {
        let codexHome: URL
        if let custom = ProcessInfo.processInfo.environment["CODEX_HOME"],
           !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            codexHome = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            codexHome = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".codex", isDirectory: true)
        }
        return codexHome.appendingPathComponent("hooks.json")
    }

    static var antigravityHooksURL: URL {
        let configDir: URL
        if let custom = ProcessInfo.processInfo.environment["ANTIGRAVITY_CONFIG_DIR"],
           !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            configDir = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            configDir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".gemini", isDirectory: true)
                .appendingPathComponent("config", isDirectory: true)
        }
        return configDir.appendingPathComponent("hooks.json")
    }

    static var backupDirectory: URL {
        configDirectory.appendingPathComponent(
            "agent-approval-backups",
            isDirectory: true
        )
    }
}

enum AgentMonitorApprovalHookClient {
    static func runIfRequested() -> Int32? {
        guard CommandLine.arguments.contains(AgentMonitorApprovalPaths.hookArgument) else {
            return nil
        }
        _ = handleHook()
        return 0
    }

    private static func isAntigravityInvocation(rawInput: Data) -> Bool {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--source"),
           idx + 1 < args.count,
           args[idx + 1].lowercased() == "antigravity" {
            return true
        }
        if let root = try? JSONSerialization.jsonObject(with: rawInput) as? [String: Any],
           root["hookEventName"] as? String == "PreToolUse" {
            return true
        }
        return false
    }

    private static func handleHook() -> Bool {
        guard let rawInput = readBoundedStandardInput(
            maxBytes: AgentMonitorApprovalSanitizer.maxHookInputBytes
        ) else {
            return false
        }
        let isAntigravity = isAntigravityInvocation(rawInput: rawInput)
        guard let payload = AgentMonitorApprovalSanitizer.makeHookPayload(
            from: rawInput
        ) else {
            if isAntigravity {
                return writeAntigravityHookDecision(
                    AgentMonitorApprovalHookWireResponse(decision: .unavailable, message: nil)
                )
            }
            return false
        }
        guard let request = AgentMonitorApprovalWireCodec.encodeHookRequest(payload) else {
            if isAntigravity {
                return writeAntigravityHookDecision(
                    AgentMonitorApprovalHookWireResponse(decision: .unavailable, message: nil)
                )
            }
            return false
        }
        guard let response = sendToRunningApp(request: request),
              let data = response.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(
                  AgentMonitorApprovalHookWireResponse.self,
                  from: data
              ) else {
            if isAntigravity {
                return writeAntigravityHookDecision(
                    AgentMonitorApprovalHookWireResponse(decision: .unavailable, message: nil)
                )
            }
            return false
        }
        if isAntigravity {
            return writeAntigravityHookDecision(decoded)
        }
        return writeHookDecision(decoded)
    }

    private static func readBoundedStandardInput(maxBytes: Int) -> Data? {
        guard maxBytes > 0 else {
            return nil
        }
        var result = Data()
        let handle = FileHandle.standardInput
        while result.count <= maxBytes {
            let chunk: Data
            do {
                guard let next = try handle.read(upToCount: min(8_192, maxBytes + 1))
                else {
                    break
                }
                chunk = next
            } catch {
                return nil
            }
            if chunk.isEmpty {
                break
            }
            result.append(chunk)
            if result.count > maxBytes {
                return nil
            }
        }
        return result.isEmpty ? nil : result
    }

    private static func sendToRunningApp(request: String) -> String? {
        let sock = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else {
            return nil
        }
        defer {
            Darwin.close(sock)
        }
        disableSigPipe(fd: sock)

        var sendTimeout = timeval(tv_sec: 10, tv_usec: 0)
        var receiveTimeout = timeval(tv_sec: 250, tv_usec: 0)
        _ = setsockopt(
            sock,
            SOL_SOCKET,
            SO_SNDTIMEO,
            &sendTimeout,
            socklen_t(MemoryLayout<timeval>.size)
        )
        _ = setsockopt(
            sock,
            SOL_SOCKET,
            SO_RCVTIMEO,
            &receiveTimeout,
            socklen_t(MemoryLayout<timeval>.size)
        )

        let path = AgentMonitorApprovalPaths.socketURL.path
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8)
        let maxLength = MemoryLayout.size(ofValue: address.sun_path) - 1
        guard !pathBytes.isEmpty, pathBytes.count <= maxLength else {
            return nil
        }
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            let raw = UnsafeMutableRawPointer(pointer).assumingMemoryBound(to: UInt8.self)
            for (index, byte) in pathBytes.enumerated() {
                raw[index] = byte
            }
            raw[pathBytes.count] = 0
        }
        let connectResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.connect(
                    sock,
                    sockaddrPointer,
                    socklen_t(MemoryLayout<sockaddr_un>.size)
                )
            }
        }
        guard connectResult == 0 else {
            return nil
        }
        guard writeAll(fd: sock, data: Data((request + "\n").utf8)) else {
            return nil
        }
        guard let responseData = readLine(fd: sock, maxBytes: 8_192) else {
            return nil
        }
        return String(data: responseData, encoding: .utf8)
    }

    private static func writeAntigravityHookDecision(
        _ response: AgentMonitorApprovalHookWireResponse
    ) -> Bool {
        let payload: [String: Any]
        switch response.decision {
        case .allow:
            payload = ["decision": "allow"]
        case .deny:
            payload = [
                "decision": "deny",
                "reason": sanitizedDenyMessage(response.message),
            ]
        case .unavailable:
            // Pass through to Antigravity's native sandbox/permission rules instead of forcing "ask".
            payload = [:]
        }
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(
                  withJSONObject: payload,
                  options: [.sortedKeys]
              ) else {
            return false
        }
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([0x0A]))
        return true
    }

    private static func writeHookDecision(
        _ response: AgentMonitorApprovalHookWireResponse
    ) -> Bool {
        let behavior: String
        var decision: [String: Any]
        switch response.decision {
        case .allow:
            behavior = "allow"
            decision = ["behavior": behavior]
        case .deny:
            behavior = "deny"
            decision = [
                "behavior": behavior,
                "message": sanitizedDenyMessage(response.message),
            ]
        case .unavailable:
            return false
        }
        let payload: [String: Any] = [
            "hookSpecificOutput": [
                "hookEventName": "PermissionRequest",
                "decision": decision,
            ],
        ]
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(
                  withJSONObject: payload,
                  options: [.sortedKeys]
              ) else {
            return false
        }
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([0x0A]))
        return true
    }

    private static func sanitizedDenyMessage(_ raw: String?) -> String {
        let text = AgentMonitorApprovalSanitizer.sanitizeLabel(
            raw ?? "远程审批已拒绝",
            maxBytes: 120
        ) ?? "远程审批已拒绝"
        return text
    }

    fileprivate static func disableSigPipe(fd: Int32) {
        var value: Int32 = 1
        _ = setsockopt(
            fd,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &value,
            socklen_t(MemoryLayout<Int32>.size)
        )
    }

    fileprivate static func writeAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                return data.isEmpty
            }
            var written = 0
            while written < data.count {
                let result = Darwin.write(
                    fd,
                    base.advanced(by: written),
                    data.count - written
                )
                if result < 0 {
                    if errno == EINTR {
                        continue
                    }
                    return false
                }
                if result == 0 {
                    return false
                }
                written += result
            }
            return true
        }
    }

    fileprivate static func readLine(fd: Int32, maxBytes: Int) -> Data? {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 2_048)
        while result.count <= maxBytes {
            let count = buffer.withUnsafeMutableBytes { rawBuffer in
                Darwin.read(fd, rawBuffer.baseAddress, rawBuffer.count)
            }
            if count < 0 {
                if errno == EINTR {
                    continue
                }
                return nil
            }
            if count == 0 {
                break
            }
            let chunk = Data(buffer.prefix(count))
            if let newline = chunk.firstIndex(of: 0x0A) {
                result.append(chunk.prefix(upTo: newline))
                return result.isEmpty ? nil : result
            }
            result.append(chunk)
            if result.count > maxBytes {
                return nil
            }
        }
        return result.isEmpty ? nil : result
    }
}

final class AgentMonitorApprovalSocketServer: @unchecked Sendable {
    typealias Handler = @Sendable (AgentMonitorApprovalHookPayload) -> AgentMonitorApprovalHookDecision

    private let socketPath: String
    private let handler: Handler
    private let queue = DispatchQueue(
        label: "ren.onekb.openuu.agent-approval.socket",
        qos: .userInitiated
    )
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var isRunning = false

    init(
        socketPath: String = AgentMonitorApprovalPaths.socketURL.path,
        handler: @escaping Handler
    ) {
        self.socketPath = socketPath
        self.handler = handler
    }

    deinit {
        stop()
    }

    @discardableResult
    func start() -> Bool {
        lock.lock()
        if isRunning {
            lock.unlock()
            return true
        }
        lock.unlock()

        let parent = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: parent,
            withIntermediateDirectories: true
        )
        unlink(socketPath)
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return false
        }
        AgentMonitorApprovalHookClient.disableSigPipe(fd: fd)

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxLength = MemoryLayout.size(ofValue: address.sun_path) - 1
        guard !pathBytes.isEmpty, pathBytes.count <= maxLength else {
            Darwin.close(fd)
            return false
        }
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            let raw = UnsafeMutableRawPointer(pointer).assumingMemoryBound(to: UInt8.self)
            for (index, byte) in pathBytes.enumerated() {
                raw[index] = byte
            }
            raw[pathBytes.count] = 0
        }
        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.bind(
                    fd,
                    sockaddrPointer,
                    socklen_t(MemoryLayout<sockaddr_un>.size)
                )
            }
        }
        guard bindResult == 0 else {
            Darwin.close(fd)
            return false
        }
        _ = chmod(socketPath, S_IRUSR | S_IWUSR)
        guard Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            unlink(socketPath)
            return false
        }
        lock.lock()
        listenFD = fd
        isRunning = true
        lock.unlock()
        queue.async { [weak self] in
            self?.acceptLoop(listenFD: fd)
        }
        return true
    }

    func stop() {
        lock.lock()
        let fd = listenFD
        listenFD = -1
        isRunning = false
        lock.unlock()
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
        unlink(socketPath)
    }

    private func acceptLoop(listenFD: Int32) {
        while true {
            var clientAddress = sockaddr_un()
            var clientLength = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddress) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                    Darwin.accept(listenFD, sockaddrPointer, &clientLength)
                }
            }
            if clientFD < 0 {
                if errno == EINTR {
                    continue
                }
                break
            }
            AgentMonitorApprovalHookClient.disableSigPipe(fd: clientFD)
            var peerUID: uid_t = 0
            var peerGID: gid_t = 0
            guard getpeereid(clientFD, &peerUID, &peerGID) == 0,
                  peerUID == getuid() else {
                Darwin.close(clientFD)
                continue
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handleClient(fd: clientFD)
            }
        }
    }

    private func handleClient(fd: Int32) {
        defer {
            Darwin.close(fd)
        }
        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        _ = setsockopt(
            fd,
            SOL_SOCKET,
            SO_RCVTIMEO,
            &timeout,
            socklen_t(MemoryLayout<timeval>.size)
        )
        guard let line = AgentMonitorApprovalHookClient.readLine(
            fd: fd,
            maxBytes: 64 * 1024
        ),
            let text = String(data: line, encoding: .utf8),
            let data = text.data(using: .utf8),
            let request = try? JSONDecoder().decode(
                AgentMonitorApprovalHookWireRequest.self,
                from: data
            ),
            request.event == "approval_request",
            AgentMonitorApprovalWireCodec.validateHookPayload(request.payload) else {
            return
        }
        let decision = handler(request.payload)
        guard let response = AgentMonitorApprovalWireCodec.encodeHookResponse(
            decision: decision
        ), let responseData = (response + "\n").data(using: .utf8) else {
            return
        }
        _ = AgentMonitorApprovalHookClient.writeAll(fd: fd, data: responseData)
    }
}

final class AgentMonitorApprovalHostBroker: @unchecked Sendable {
    private let condition = NSCondition()
    private var waiting: Set<String> = []
    private var resolutions: [String: AgentMonitorApprovalHookDecision] = [:]
    private var sendRequest: ((String) -> Int32)?
    private var withdrawRequest: ((String) -> Void)?

    func configure(
        sendRequest: @escaping (String) -> Int32,
        withdrawRequest: @escaping (String) -> Void
    ) {
        condition.lock()
        self.sendRequest = sendRequest
        self.withdrawRequest = withdrawRequest
        condition.unlock()
    }

    func clearHandlers() {
        condition.lock()
        sendRequest = nil
        withdrawRequest = nil
        waiting.removeAll()
        resolutions.removeAll()
        condition.broadcast()
        condition.unlock()
    }

    func submit(
        _ payload: AgentMonitorApprovalHookPayload,
        now: Date = Date()
    ) -> AgentMonitorApprovalHookDecision {
        guard !payload.approvalID.isEmpty,
              payload.expiresAtMS > payload.createdAtMS else {
            return .unavailable
        }
        let expiresAt = Date(
            timeIntervalSince1970: Double(payload.expiresAtMS) / 1_000
        )
        let deadline = min(expiresAt, now.addingTimeInterval(245))
        guard deadline > now else {
            return .unavailable
        }
        guard let requestJSON = payload.ffiRequestJSON else {
            return .unavailable
        }

        condition.lock()
        if waiting.contains(payload.approvalID) {
            condition.unlock()
            return .unavailable
        }
        waiting.insert(payload.approvalID)
        resolutions.removeValue(forKey: payload.approvalID)
        let send = sendRequest
        condition.unlock()

        let rc = send?(requestJSON) ?? -1
        if rc != 0 {
            removeWaiter(payload.approvalID)
            return .unavailable
        }

        condition.lock()
        var decision: AgentMonitorApprovalHookDecision?
        while decision == nil && Date() < deadline {
            if let resolved = resolutions.removeValue(forKey: payload.approvalID) {
                decision = resolved
                break
            }
            _ = condition.wait(until: deadline)
        }
        if decision == nil {
            decision = resolutions.removeValue(forKey: payload.approvalID)
        }
        waiting.remove(payload.approvalID)
        let withdraw = withdrawRequest
        condition.unlock()

        if decision == nil {
            withdraw?(payload.approvalID)
            return .unavailable
        }
        return decision ?? .unavailable
    }

    func resolve(_ result: AgentMonitorApprovalResult) {
        let decision: AgentMonitorApprovalHookDecision
        if result.status.isApplied {
            switch result.choice {
            case .approve:
                decision = .allow
            case .deny:
                decision = .deny
            case nil:
                decision = .unavailable
            }
        } else {
            decision = .unavailable
        }
        condition.lock()
        if waiting.contains(result.approvalID) {
            resolutions[result.approvalID] = decision
            condition.broadcast()
        }
        condition.unlock()
    }

    private func removeWaiter(_ approvalID: String) {
        condition.lock()
        waiting.remove(approvalID)
        resolutions.removeValue(forKey: approvalID)
        condition.unlock()
    }
}

enum AgentMonitorApprovalHookConfigError: Error, Equatable {
    case unsupportedConfigShape
    case invalidJSON
    case stalePreview
    case backupFailed
    case writeFailed
}

struct AgentMonitorApprovalHookConfigPreview: Equatable, Sendable {
    let targetURL: URL
    let changed: Bool
    let beforeSHA256: String?
    let afterSHA256: String
    let backupURL: URL?
    let diff: String
    let addedHookCount: Int
    let removedHookCount: Int
    let afterData: Data
}

struct AgentMonitorApprovalHookInstallStatus: Equatable, Sendable {
    let isInstalled: Bool
    let configURL: URL
    let detail: String
}

enum AgentMonitorApprovalHookConfigInstaller {
    private static let managedArgument = AgentMonitorApprovalPaths.hookArgument
    private static let hookTimeoutSeconds = 300
    private static let statusMessage = "OpenUU 远程审批"

    static func currentCommand() -> String {
        let executable = Bundle.main.executableURL?.path
            ?? CommandLine.arguments.first
            ?? "/Applications/OpenUU.app/Contents/MacOS/OpenUU"
        return shellQuote(executable) + " " + managedArgument
    }

    static func status(
        configURL: URL = AgentMonitorApprovalPaths.codexHooksURL
    ) -> AgentMonitorApprovalHookInstallStatus {
        guard let data = try? Data(contentsOf: configURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = root["hooks"] as? [String: Any],
              let eventEntries = hooks["PermissionRequest"] as? [Any] else {
            return AgentMonitorApprovalHookInstallStatus(
                isInstalled: false,
                configURL: configURL,
                detail: "未发现 Codex PermissionRequest hooks 配置。"
            )
        }
        let installed = eventEntries.contains { group in
            guard let group = group as? [String: Any],
                  let hookEntries = group["hooks"] as? [Any] else {
                return false
            }
            return hookEntries.contains { hook in
                guard let hook = hook as? [String: Any],
                      let command = hook["command"] as? String else {
                    return false
                }
                return isManagedCommand(command)
            }
        }
        return AgentMonitorApprovalHookInstallStatus(
            isInstalled: installed,
            configURL: configURL,
            detail: installed
                ? "已安装 OpenUU 远程审批 Hook；需保持 Codex Hook 已信任。"
                : "尚未安装 OpenUU 远程审批 Hook。"
        )
    }

    static func previewInstall(
        configURL: URL = AgentMonitorApprovalPaths.codexHooksURL,
        now: Date = Date()
    ) throws -> AgentMonitorApprovalHookConfigPreview {
        let before = try? Data(contentsOf: configURL)
        var root = try parseRoot(before)
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        guard root["hooks"] == nil || root["hooks"] is [String: Any] else {
            throw AgentMonitorApprovalHookConfigError.unsupportedConfigShape
        }
        var eventEntries = hooks["PermissionRequest"] as? [Any] ?? []
        guard hooks["PermissionRequest"] == nil || hooks["PermissionRequest"] is [Any] else {
            throw AgentMonitorApprovalHookConfigError.unsupportedConfigShape
        }
        try validateEventGroups(eventEntries)

        let alreadyInstalled = eventEntries.contains { group in
            managedHookCommand(in: group) != nil
        }
        var added = 0
        if !alreadyInstalled {
            let managedHook: [String: Any] = [
                "type": "command",
                "command": currentCommand(),
                "timeout": hookTimeoutSeconds,
                "statusMessage": statusMessage,
            ]
            eventEntries.append(["hooks": [managedHook]])
            hooks["PermissionRequest"] = eventEntries
            root["hooks"] = hooks
            added = 1
        }
        let afterData = try serialize(root)
        let changed = before != afterData
        let preview = AgentMonitorApprovalHookConfigPreview(
            targetURL: configURL,
            changed: changed,
            beforeSHA256: before.map(sha256Hex),
            afterSHA256: sha256Hex(afterData),
            backupURL: changed && before != nil
                ? backupURL(for: configURL, now: now)
                : nil,
            diff: renderDiff(
                target: configURL,
                before: before,
                after: afterData
            ),
            addedHookCount: added,
            removedHookCount: 0,
            afterData: afterData
        )
        return preview
    }

    static func apply(
        _ preview: AgentMonitorApprovalHookConfigPreview
    ) throws {
        guard preview.changed else {
            return
        }
        let current = try? Data(contentsOf: preview.targetURL)
        let currentSHA = current.map(sha256Hex)
        guard currentSHA == preview.beforeSHA256 else {
            throw AgentMonitorApprovalHookConfigError.stalePreview
        }
        try prepareParentAndBackup(
            targetURL: preview.targetURL,
            before: current,
            backupURL: preview.backupURL
        )
        do {
            try preview.afterData.write(to: preview.targetURL, options: .atomic)
        } catch {
            throw AgentMonitorApprovalHookConfigError.writeFailed
        }
    }

    static func previewUninstall(
        configURL: URL = AgentMonitorApprovalPaths.codexHooksURL,
        now: Date = Date()
    ) throws -> AgentMonitorApprovalHookConfigPreview {
        let before = try? Data(contentsOf: configURL)
        guard let before else {
            return AgentMonitorApprovalHookConfigPreview(
                targetURL: configURL,
                changed: false,
                beforeSHA256: nil,
                afterSHA256: sha256Hex(Data()),
                backupURL: nil,
                diff: "",
                addedHookCount: 0,
                removedHookCount: 0,
                afterData: Data()
            )
        }
        var root = try parseRoot(before)
        guard var hooks = root["hooks"] as? [String: Any],
              let eventEntries = hooks["PermissionRequest"] as? [Any] else {
            return AgentMonitorApprovalHookConfigPreview(
                targetURL: configURL,
                changed: false,
                beforeSHA256: sha256Hex(before),
                afterSHA256: sha256Hex(before),
                backupURL: nil,
                diff: "",
                addedHookCount: 0,
                removedHookCount: 0,
                afterData: before
            )
        }
        try validateEventGroups(eventEntries)
        var removed = 0
        var updatedGroups: [Any] = []
        for entry in eventEntries {
            guard var group = entry as? [String: Any],
                  var hookEntries = group["hooks"] as? [Any] else {
                throw AgentMonitorApprovalHookConfigError.unsupportedConfigShape
            }
            let beforeCount = hookEntries.count
            hookEntries.removeAll { hook in
                guard let hook = hook as? [String: Any],
                      let command = hook["command"] as? String else {
                    return false
                }
                return isManagedCommand(command)
            }
            let removedHere = beforeCount - hookEntries.count
            removed += removedHere
            if hookEntries.isEmpty, group.count == 1, group["hooks"] != nil {
                continue
            }
            if removedHere > 0 {
                group["hooks"] = hookEntries
                updatedGroups.append(group)
            } else {
                updatedGroups.append(entry)
            }
        }
        if removed > 0 {
            if updatedGroups.isEmpty {
                hooks.removeValue(forKey: "PermissionRequest")
            } else {
                hooks["PermissionRequest"] = updatedGroups
            }
            root["hooks"] = hooks
        }
        let afterData = try serialize(root)
        let changed = afterData != before
        return AgentMonitorApprovalHookConfigPreview(
            targetURL: configURL,
            changed: changed,
            beforeSHA256: sha256Hex(before),
            afterSHA256: sha256Hex(afterData),
            backupURL: changed ? backupURL(for: configURL, now: now) : nil,
            diff: renderDiff(target: configURL, before: before, after: afterData),
            addedHookCount: 0,
            removedHookCount: removed,
            afterData: afterData
        )
    }

    private static func parseRoot(_ data: Data?) throws -> [String: Any] {
        guard let data, !data.isEmpty else {
            var root: [String: Any] = [:]
            root["hooks"] = [:] as [String: Any]
            return root
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AgentMonitorApprovalHookConfigError.invalidJSON
        }
        return root
    }

    private static func validateEventGroups(_ entries: [Any]) throws {
        for entry in entries {
            guard let group = entry as? [String: Any],
                  let hooks = group["hooks"] as? [Any] else {
                throw AgentMonitorApprovalHookConfigError.unsupportedConfigShape
            }
            for hook in hooks {
                guard let hook = hook as? [String: Any],
                      hook["type"] as? String == "command",
                      let command = hook["command"] as? String,
                      !command.isEmpty else {
                    throw AgentMonitorApprovalHookConfigError.unsupportedConfigShape
                }
            }
        }
    }

    private static func managedHookCommand(in group: Any) -> String? {
        guard let group = group as? [String: Any],
              let hooks = group["hooks"] as? [Any] else {
            return nil
        }
        for hook in hooks {
            guard let hook = hook as? [String: Any],
                  let command = hook["command"] as? String,
                  isManagedCommand(command) else {
                continue
            }
            return command
        }
        return nil
    }

    private static func isManagedCommand(_ command: String) -> Bool {
        command == currentCommand()
            || (
                command.hasSuffix(" " + managedArgument)
                    && command.contains("OpenUU")
            )
    }

    private static func serialize(_ root: [String: Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(root) else {
            throw AgentMonitorApprovalHookConfigError.invalidJSON
        }
        do {
            return try JSONSerialization.data(
                withJSONObject: root,
                options: [.prettyPrinted, .sortedKeys]
            ) + Data([0x0A])
        } catch {
            throw AgentMonitorApprovalHookConfigError.invalidJSON
        }
    }

    private static func prepareParentAndBackup(
        targetURL: URL,
        before: Data?,
        backupURL: URL?
    ) throws {
        do {
            try FileManager.default.createDirectory(
                at: targetURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if let before, let backupURL {
                try FileManager.default.createDirectory(
                    at: backupURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try before.write(to: backupURL, options: .atomic)
            }
        } catch {
            throw AgentMonitorApprovalHookConfigError.backupFailed
        }
    }

    private static func backupURL(for configURL: URL, now: Date) -> URL {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let safeTimestamp = formatter.string(from: now)
            .replacingOccurrences(of: ":", with: "-")
        return AgentMonitorApprovalPaths.backupDirectory
            .appendingPathComponent(
                "hooks-\(safeTimestamp)-\(URL(fileURLWithPath: configURL.path).deletingPathExtension().lastPathComponent).json"
            )
    }

    private static func renderDiff(target: URL, before: Data?, after: Data) -> String {
        let beforeText = before.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let afterText = String(data: after, encoding: .utf8) ?? ""
        if beforeText == afterText {
            return ""
        }
        var lines: [String] = [
            "--- a/\(target.lastPathComponent)",
            "+++ b/\(target.lastPathComponent)",
        ]
        let beforeLines = beforeText.split(separator: "\n", omittingEmptySubsequences: false)
        let afterLines = afterText.split(separator: "\n", omittingEmptySubsequences: false)
        var beforeIndex = 0
        var afterIndex = 0
        var outputCount = 0
        while outputCount < 80,
              beforeIndex < beforeLines.count || afterIndex < afterLines.count {
            if beforeIndex < beforeLines.count,
               afterIndex < afterLines.count,
               beforeLines[beforeIndex] == afterLines[afterIndex] {
                beforeIndex += 1
                afterIndex += 1
                continue
            }
            if afterIndex < afterLines.count {
                lines.append("+" + String(afterLines[afterIndex]))
                afterIndex += 1
            } else if beforeIndex < beforeLines.count {
                lines.append("-" + String(beforeLines[beforeIndex]))
                beforeIndex += 1
            }
            outputCount += 1
        }
        if beforeIndex < beforeLines.count || afterIndex < afterLines.count {
            lines.append("…（预览已截断）")
        }
        return lines.joined(separator: "\n")
    }

    private static func shellQuote(_ value: String) -> String {
        let safe = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-"
        )
        if value.unicodeScalars.allSatisfy({ safe.contains($0) }) {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func sha256Hex(_ data: Data) -> String {
        AgentMonitorApprovalSanitizer.digestHex(
            String(decoding: data, as: UTF8.self)
        )
    }
}

enum AgentMonitorAntigravityApprovalHookConfigInstaller {
    private static let managedHookName = "openuu-agent-approval"
    private static let managedMatcher = "run_command"
    private static let hookTimeoutSeconds = 295

    static func isAntigravityPresent(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        let fm = FileManager.default
        let agyDir = homeDirectory
            .appendingPathComponent(".gemini", isDirectory: true)
            .appendingPathComponent("antigravity", isDirectory: true)
        let configDir = homeDirectory
            .appendingPathComponent(".gemini", isDirectory: true)
            .appendingPathComponent("config", isDirectory: true)
        return fm.fileExists(atPath: agyDir.path) || fm.fileExists(atPath: configDir.path)
    }

    static func currentCommand() -> String {
        AgentMonitorApprovalHookConfigInstaller.currentCommand() + " --source antigravity"
    }

    static func status(
        configURL: URL = AgentMonitorApprovalPaths.antigravityHooksURL
    ) -> AgentMonitorApprovalHookInstallStatus {
        guard let data = try? Data(contentsOf: configURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let spec = root[managedHookName] as? [String: Any],
              let groups = spec["PreToolUse"] as? [Any] else {
            return AgentMonitorApprovalHookInstallStatus(
                isInstalled: false,
                configURL: configURL,
                detail: "未安装 Antigravity PreToolUse 远程审批 Hook。"
            )
        }
        let installed = groups.contains { group in
            guard let groupDict = group as? [String: Any],
                  let hooks = groupDict["hooks"] as? [Any] else {
                return false
            }
            return hooks.contains { item in
                guard let hook = item as? [String: Any],
                      let command = hook["command"] as? String else {
                    return false
                }
                return command.contains(AgentMonitorApprovalPaths.hookArgument)
            }
        }
        return AgentMonitorApprovalHookInstallStatus(
            isInstalled: installed,
            configURL: configURL,
            detail: installed
                ? "已安装 Antigravity PreToolUse 远程审批 Hook（离线/超时自动回退本地弹窗）。"
                : "尚未安装 Antigravity PreToolUse 远程审批 Hook。"
        )
    }

    static func previewInstall(
        configURL: URL = AgentMonitorApprovalPaths.antigravityHooksURL,
        now: Date = Date()
    ) throws -> AgentMonitorApprovalHookConfigPreview {
        let before = try? Data(contentsOf: configURL)
        var root: [String: Any]
        if let before, !before.isEmpty {
            guard let parsed = try? JSONSerialization.jsonObject(with: before) as? [String: Any] else {
                throw AgentMonitorApprovalHookConfigError.invalidJSON
            }
            root = parsed
        } else {
            root = [:]
        }
        if let existing = root[managedHookName], !(existing is [String: Any]) {
            throw AgentMonitorApprovalHookConfigError.unsupportedConfigShape
        }
        var spec = (root[managedHookName] as? [String: Any]) ?? [:]
        if let raw = spec["PreToolUse"], !(raw is [Any]) {
            throw AgentMonitorApprovalHookConfigError.unsupportedConfigShape
        }
        var groups = (spec["PreToolUse"] as? [Any]) ?? []
        let alreadyInstalled = groups.contains { item in
            guard let dict = item as? [String: Any],
                  let hooks = dict["hooks"] as? [Any] else {
                return false
            }
            return hooks.contains { h in
                (h as? [String: Any])?["command"]
                    .flatMap { $0 as? String }?
                    .contains(AgentMonitorApprovalPaths.hookArgument) == true
            }
        }
        var added = 0
        if !alreadyInstalled {
            let group: [String: Any] = [
                "matcher": managedMatcher,
                "hooks": [
                    [
                        "type": "command",
                        "command": currentCommand(),
                        "timeout": hookTimeoutSeconds,
                    ] as [String: Any],
                ],
            ]
            groups.append(group)
            spec["PreToolUse"] = groups
            root[managedHookName] = spec
            added = 1
        }
        guard JSONSerialization.isValidJSONObject(root),
              let rawJSON = try? JSONSerialization.data(
                  withJSONObject: root,
                  options: [.prettyPrinted, .sortedKeys]
              ) else {
            throw AgentMonitorApprovalHookConfigError.writeFailed
        }
        var afterData = rawJSON
        if afterData.last != 0x0A {
            afterData.append(0x0A)
        }
        let changed = before != afterData
        let beforeSHA = before.map {
            AgentMonitorApprovalSanitizer.digestHex(String(decoding: $0, as: UTF8.self))
        }
        let afterSHA = AgentMonitorApprovalSanitizer.digestHex(
            String(decoding: afterData, as: UTF8.self)
        )
        let backupURL: URL? = changed && before != nil
            ? AgentMonitorApprovalPaths.backupDirectory.appendingPathComponent(
                "antigravity-hooks-\(Int(now.timeIntervalSince1970)).bak.json"
            )
            : nil
        return AgentMonitorApprovalHookConfigPreview(
            targetURL: configURL,
            changed: changed,
            beforeSHA256: beforeSHA,
            afterSHA256: afterSHA,
            backupURL: backupURL,
            diff: "",
            addedHookCount: added,
            removedHookCount: 0,
            afterData: afterData
        )
    }

    static func apply(
        _ preview: AgentMonitorApprovalHookConfigPreview
    ) throws {
        try AgentMonitorApprovalHookConfigInstaller.apply(preview)
    }
}
