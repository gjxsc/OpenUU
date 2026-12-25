import Darwin
import Foundation

struct AgentMonitorHookEvent: Codable, Equatable, Sendable {
    let source: String
    let event: String
    let canonicalSessionID: String
    let turnKey: String
    let projectLabel: String?
    let status: String?
    let reason: String?
    let notificationType: String?
    let taskKind: String?
    let observedAtMs: UInt64
}

private struct AgentMonitorHookJSONScanner {
    private static let whitelistedStringKeys: Set<String> = [
        "hook_event_name",
        "hookEventName",
        "event",
        "hook_event",
        "session_id",
        "sessionId",
        "conversation_id",
        "conversationId",
        "turn_id",
        "turnId",
        "generation_id",
        "cwd",
        "status",
        "reason",
        "notification_type",
        "notificationType",
        "kind",
        "task_kind",
        "taskKind",
    ]
    private static let maxKeyBytes = 128
    private static let maxStringBytes = 8 * 1024
    private static let maxDepth = 64

    private let bytes: [UInt8]
    private var index = 0
    private var depth = 0
    private(set) var stringValues: [String: String] = [:]
    private(set) var firstWorkspaceRoot: String?

    init(_ data: Data) {
        self.bytes = Array(data)
    }

    mutating func parseTopLevel() -> Bool {
        skipWhitespace()
        guard consume(0x7B) else {
            return false
        }
        skipWhitespace()
        if consume(0x7D) {
            skipWhitespace()
            return index == bytes.count
        }
        while index < bytes.count {
            guard let key = parseKey() else {
                return false
            }
            skipWhitespace()
            guard consume(0x3A) else {
                return false
            }
            skipWhitespace()
            if key == "workspace_roots" || key == "workspacePaths" {
                guard parseWorkspaceRoots() else {
                    return false
                }
            } else if Self.whitelistedStringKeys.contains(key) {
                if peek == 0x22 {
                    guard let value = parseString(
                        maxBytes: Self.maxStringBytes
                    ) else {
                        return false
                    }
                    stringValues[key] = value
                } else {
                    guard skipValue() else {
                        return false
                    }
                }
            } else {
                guard skipValue() else {
                    return false
                }
            }
            skipWhitespace()
            if consume(0x2C) {
                skipWhitespace()
                continue
            }
            if consume(0x7D) {
                skipWhitespace()
                return index == bytes.count
            }
            return false
        }
        return false
    }

    private mutating func parseWorkspaceRoots() -> Bool {
        guard consume(0x5B) else {
            return false
        }
        skipWhitespace()
        firstWorkspaceRoot = nil
        if consume(0x5D) {
            return true
        }
        var elementIndex = 0
        while index < bytes.count {
            if elementIndex == 0, peek == 0x22 {
                guard let value = parseString(
                    maxBytes: Self.maxStringBytes
                ) else {
                    return false
                }
                firstWorkspaceRoot = value
            } else {
                guard skipValue() else {
                    return false
                }
            }
            elementIndex += 1
            skipWhitespace()
            if consume(0x2C) {
                skipWhitespace()
                continue
            }
            if consume(0x5D) {
                return true
            }
            return false
        }
        return false
    }

    private var peek: UInt8? {
        index < bytes.count ? bytes[index] : nil
    }

    private mutating func consume(_ byte: UInt8) -> Bool {
        guard peek == byte else {
            return false
        }
        index += 1
        return true
    }

    private mutating func skipWhitespace() {
        while index < bytes.count {
            switch bytes[index] {
            case 0x20, 0x09, 0x0A, 0x0D:
                index += 1
            default:
                return
            }
        }
    }

    private mutating func parseKey() -> String? {
        guard peek == 0x22 else {
            return nil
        }
        let start = index
        guard skipString() else {
            return nil
        }
        let tokenLength = index - start
        guard tokenLength <= Self.maxKeyBytes else {
            return nil
        }
        let token = Data(bytes[start..<index])
        guard let value = try? JSONSerialization.jsonObject(
            with: token,
            options: [.fragmentsAllowed]
        ) as? String else {
            return nil
        }
        return value
    }

    private mutating func parseString(
        maxBytes: Int
    ) -> String? {
        guard peek == 0x22 else {
            return nil
        }
        let start = index
        guard skipString() else {
            return nil
        }
        guard index - start <= maxBytes else {
            return nil
        }
        let token = Data(bytes[start..<index])
        guard let value = try? JSONSerialization.jsonObject(
            with: token,
            options: [.fragmentsAllowed]
        ) as? String else {
            return nil
        }
        return value
    }

    private mutating func skipString() -> Bool {
        guard consume(0x22) else {
            return false
        }
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if byte == 0x5C {
                guard index < bytes.count else {
                    return false
                }
                index += 1
            } else if byte == 0x22 {
                return true
            } else if byte < 0x20 {
                return false
            }
        }
        return false
    }

    private mutating func skipValue() -> Bool {
        skipWhitespace()
        guard depth < Self.maxDepth,
              index < bytes.count else {
            return false
        }
        switch bytes[index] {
        case 0x22:
            return skipString()
        case 0x7B:
            return skipObject()
        case 0x5B:
            return skipArray()
        default:
            return skipPrimitive()
        }
    }

    private mutating func skipObject() -> Bool {
        guard consume(0x7B) else {
            return false
        }
        depth += 1
        defer {
            depth -= 1
        }
        skipWhitespace()
        if consume(0x7D) {
            return true
        }
        while index < bytes.count {
            guard skipString() else {
                return false
            }
            skipWhitespace()
            guard consume(0x3A) else {
                return false
            }
            guard skipValue() else {
                return false
            }
            skipWhitespace()
            if consume(0x2C) {
                skipWhitespace()
                continue
            }
            return consume(0x7D)
        }
        return false
    }

    private mutating func skipArray() -> Bool {
        guard consume(0x5B) else {
            return false
        }
        depth += 1
        defer {
            depth -= 1
        }
        skipWhitespace()
        if consume(0x5D) {
            return true
        }
        while index < bytes.count {
            guard skipValue() else {
                return false
            }
            skipWhitespace()
            if consume(0x2C) {
                skipWhitespace()
                continue
            }
            return consume(0x5D)
        }
        return false
    }

    private mutating func skipPrimitive() -> Bool {
        let start = index
        while index < bytes.count {
            let byte = bytes[index]
            switch byte {
            case 0x20, 0x09, 0x0A, 0x0D, 0x2C, 0x7D, 0x5D:
                return index > start
            case 0x2B, 0x2D, 0x2E, 0x30...0x39,
                 0x41...0x5A, 0x61...0x7A:
                index += 1
            default:
                return false
            }
        }
        return index > start
    }
}

enum AgentMonitorHookEventBridgeClient {
    static let hookArgument = "--agent-monitor-hook"
    private static let maxInputBytes = 512 * 1024

    static func runIfRequested() -> Int32? {
        let arguments = CommandLine.arguments
        guard let flagIndex = arguments.firstIndex(
            of: hookArgument
        ) else {
            return nil
        }
        guard flagIndex + 1 < arguments.count,
              let source = AgentMonitorSource(
                  rawValue: arguments[flagIndex + 1]
              ),
              AgentMonitorHookConfigInstaller.supportedSources.contains(source),
              let stdinData = readBoundedStandardInput(
                  maxBytes: maxInputBytes
              ) else {
            return 0
        }
        let nowMs = UInt64(
            max(0, Date().timeIntervalSince1970 * 1_000).rounded()
        )
        guard let event = parseEvent(
            source: source,
            stdinData: stdinData,
            nowMs: nowMs
        ) else {
            return 0
        }
        _ = AgentMonitorHookEventStore.append(event)
        return 0
    }

    static func parseEvent(
        source: AgentMonitorSource,
        stdinData: Data,
        nowMs: UInt64
    ) -> AgentMonitorHookEvent? {
        guard !stdinData.isEmpty,
              stdinData.count <= maxInputBytes else {
            return nil
        }
        var scanner = AgentMonitorHookJSONScanner(stdinData)
        guard scanner.parseTopLevel() else {
            return nil
        }

        guard let event = sanitizedEventName(
            firstString(
                in: scanner.stringValues,
                keys: [
                    "hook_event_name",
                    "hookEventName",
                    "event",
                    "hook_event",
                ]
            )
        ) else {
            return nil
        }

        let sessionRawID = firstString(
            in: scanner.stringValues,
            keys: [
                "session_id",
                "sessionId",
                "conversation_id",
                "conversationId",
            ]
        )
        let turnRawID = firstString(
            in: scanner.stringValues,
            keys: ["turn_id", "turnId", "generation_id"]
        )

        let canonicalSessionID: String
        let turnKey: String
        if let sessionRawID {
            canonicalSessionID = "session:"
                + AgentMonitorAdapterSanitizer.hexDigest(
                    "\(source.rawValue)|\(sessionRawID)",
                    prefix: 24
                )
            if let turnRawID {
                turnKey = "turn:"
                    + AgentMonitorAdapterSanitizer.hexDigest(
                        "\(source.rawValue)|\(sessionRawID)|\(turnRawID)",
                        prefix: 24
                    )
            } else {
                turnKey = ""
            }
        } else {
            canonicalSessionID = ""
            turnKey = ""
        }

        let cwdLabel = AgentMonitorAdapterSanitizer.basename(
            scanner.stringValues["cwd"]
        )
        let workspaceLabel = AgentMonitorAdapterSanitizer.basename(
            scanner.firstWorkspaceRoot
        )
        let projectLabel = cwdLabel ?? workspaceLabel

        return AgentMonitorHookEvent(
            source: source.rawValue,
            event: event,
            canonicalSessionID: canonicalSessionID,
            turnKey: turnKey,
            projectLabel: projectLabel,
            status: sanitizedASCIIEnum(scanner.stringValues["status"]),
            reason: sanitizedASCIIEnum(scanner.stringValues["reason"]),
            notificationType: sanitizedASCIIEnum(
                scanner.stringValues["notification_type"]
                    ?? scanner.stringValues["notificationType"]
            ),
            taskKind: sanitizedASCIIEnum(
                scanner.stringValues["kind"]
                    ?? scanner.stringValues["task_kind"]
                    ?? scanner.stringValues["taskKind"]
            ),
            observedAtMs: nowMs
        )
    }

    private static func readBoundedStandardInput(
        maxBytes: Int
    ) -> Data? {
        guard maxBytes > 0 else {
            return nil
        }
        var result = Data()
        let handle = FileHandle.standardInput
        while result.count <= maxBytes {
            let remaining = maxBytes - result.count + 1
            let chunk: Data
            do {
                guard let next = try handle.read(
                    upToCount: min(8_192, remaining)
                ) else {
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

    private static func firstString(
        in values: [String: String],
        keys: [String]
    ) -> String? {
        for key in keys {
            guard let raw = values[key] else {
                continue
            }
            let trimmed = raw.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    private static func sanitizedEventName(
        _ raw: String?
    ) -> String? {
        guard let raw else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= 64,
              trimmed.utf8.allSatisfy({ byte in
                  (byte >= 48 && byte <= 57)
                      || (byte >= 65 && byte <= 90)
                      || (byte >= 97 && byte <= 122)
                      || byte == 95
                      || byte == 45
              }) else {
            return nil
        }
        return trimmed
    }

    private static func sanitizedASCIIEnum(
        _ raw: String?
    ) -> String? {
        guard let raw else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !trimmed.isEmpty,
              trimmed.utf8.allSatisfy({ byte in
                  (byte >= 48 && byte <= 57)
                      || (byte >= 65 && byte <= 90)
                      || (byte >= 97 && byte <= 122)
                      || byte == 95
                      || byte == 45
              }) else {
            return nil
        }
        return String(trimmed.prefix(32))
    }
}

enum AgentMonitorHookEventStore {
    private static let maxSpoolBytes = 512 * 1024
    private static let keptLineCount = 300

    static func spoolURL() -> URL {
        AgentMonitorApprovalPaths.configDirectory
            .appendingPathComponent("agent-monitor", isDirectory: true)
            .appendingPathComponent("hook-events.jsonl")
    }

    @discardableResult
    static func append(
        _ event: AgentMonitorHookEvent,
        spoolURL: URL? = nil
    ) -> Bool {
        let target = spoolURL ?? Self.spoolURL()
        do {
            let directory = target.deletingLastPathComponent()
            try ensureDirectory700(directory)
            let lockURL = directory.appendingPathComponent(
                ".hook-events.lock"
            )
            let lockFD = Darwin.open(
                lockURL.path,
                O_CREAT | O_RDWR | O_CLOEXEC,
                0o600
            )
            guard lockFD >= 0 else {
                return false
            }
            defer {
                unlockFile(lockFD)
                Darwin.close(lockFD)
            }
            guard lockFileExclusive(lockFD) else {
                return false
            }
            _ = Darwin.fchmod(lockFD, 0o600)

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var encoded = try encoder.encode(event)
            encoded.append(0x0A)

            let fd = Darwin.open(
                target.path,
                O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC,
                0o600
            )
            guard fd >= 0 else {
                return false
            }
            _ = Darwin.fchmod(fd, 0o600)
            let writeSucceeded = encoded.withUnsafeBytes { rawBuffer -> Bool in
                guard let base = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                    return encoded.isEmpty
                }
                var offset = 0
                while offset < encoded.count {
                    let written = Darwin.write(
                        fd,
                        base.advanced(by: offset),
                        encoded.count - offset
                    )
                    if written < 0 {
                        if errno == EINTR {
                            continue
                        }
                        return false
                    }
                    if written == 0 {
                        return false
                    }
                    offset += written
                }
                return true
            }
            var status = stat()
            let size = Darwin.fstat(fd, &status) == 0
                ? UInt64(max(0, status.st_size))
                : 0
            Darwin.close(fd)
            guard writeSucceeded else {
                return false
            }
            if size > UInt64(maxSpoolBytes) {
                try trimSpool(at: target)
            }
            return true
        } catch {
            return false
        }
    }

    static func readEvents(
        nowMs: UInt64,
        maxAgeMs: UInt64 = 1_800_000,
        maxCount: Int = 400,
        source: String? = nil,
        spoolURL: URL? = nil
    ) -> [AgentMonitorHookEvent] {
        guard maxCount > 0 else {
            return []
        }
        let target = spoolURL ?? Self.spoolURL()
        guard let data = try? Data(contentsOf: target),
              !data.isEmpty else {
            return []
        }
        let futureLimit: UInt64
        if nowMs > UInt64.max - 60_000 {
            futureLimit = UInt64.max
        } else {
            futureLimit = nowMs + 60_000
        }

        struct IndexedEvent {
            let event: AgentMonitorHookEvent
            let index: Int
        }
        var accepted: [IndexedEvent] = []
        let decoder = JSONDecoder()
        for (index, line) in data.split(
            separator: 0x0A,
            omittingEmptySubsequences: true
        ).enumerated() {
            guard let event = try? decoder.decode(
                AgentMonitorHookEvent.self,
                from: Data(line)
            ) else {
                continue
            }
            if let source, event.source != source {
                continue
            }
            if event.observedAtMs > futureLimit {
                continue
            }
            if nowMs >= event.observedAtMs,
               nowMs - event.observedAtMs > maxAgeMs {
                continue
            }
            accepted.append(
                IndexedEvent(event: event, index: index)
            )
        }
        accepted.sort { lhs, rhs in
            if lhs.event.observedAtMs != rhs.event.observedAtMs {
                return lhs.event.observedAtMs < rhs.event.observedAtMs
            }
            return lhs.index < rhs.index
        }
        if accepted.count > maxCount {
            accepted = Array(accepted.suffix(maxCount))
        }
        return accepted.map(\.event)
    }

    private static func trimSpool(
        at url: URL
    ) throws {
        let data = try Data(contentsOf: url)
        let lines = data.split(
            separator: 0x0A,
            omittingEmptySubsequences: true
        )
        let kept = lines.suffix(keptLineCount)
        var output = Data()
        for line in kept {
            output.append(contentsOf: line)
            output.append(0x0A)
        }
        let directory = url.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(
            ".hook-events-\(getpid())-\(UUID().uuidString).tmp"
        )
        let fd = Darwin.open(
            temporary.path,
            O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC,
            0o600
        )
        guard fd >= 0 else {
            throw HookStoreError.io
        }
        var renamed = false
        defer {
            Darwin.close(fd)
            if !renamed {
                _ = temporary.path.withCString {
                    Darwin.unlink($0)
                }
            }
        }
        let wrote = output.withUnsafeBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                return output.isEmpty
            }
            var offset = 0
            while offset < output.count {
                let result = Darwin.write(
                    fd,
                    base.advanced(by: offset),
                    output.count - offset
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
                offset += result
            }
            return true
        }
        guard wrote else {
            throw HookStoreError.io
        }
        _ = Darwin.fsync(fd)
        guard Darwin.rename(temporary.path, url.path) == 0 else {
            throw HookStoreError.io
        }
        renamed = true
        _ = Darwin.chmod(url.path, 0o600)
    }

    private static func ensureDirectory700(
        _ url: URL
    ) throws {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        if manager.fileExists(
            atPath: url.path,
            isDirectory: &isDirectory
        ) {
            guard isDirectory.boolValue else {
                throw HookStoreError.io
            }
            return
        }
        try manager.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try manager.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: url.path
        )
    }

    private static func lockFileExclusive(
        _ fd: Int32
    ) -> Bool {
        var lock = flock()
        lock.l_type = Int16(F_WRLCK)
        lock.l_whence = Int16(SEEK_SET)
        lock.l_start = 0
        lock.l_len = 0
        while Darwin.fcntl(fd, F_SETLKW, &lock) != 0 {
            if errno != EINTR {
                return false
            }
        }
        return true
    }

    private static func unlockFile(
        _ fd: Int32
    ) {
        var lock = flock()
        lock.l_type = Int16(F_UNLCK)
        lock.l_whence = Int16(SEEK_SET)
        lock.l_start = 0
        lock.l_len = 0
        _ = Darwin.fcntl(fd, F_SETLK, &lock)
    }

    private enum HookStoreError: Error {
        case io
    }
}
