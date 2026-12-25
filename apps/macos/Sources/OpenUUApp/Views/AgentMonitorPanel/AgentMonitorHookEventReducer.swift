import Foundation

extension AgentMonitorAdapterRecord {
    init(
        hookSource source: AgentMonitorSource,
        hostAlias: String,
        canonicalSessionID: String,
        turnKey: String,
        projectIdentity: String,
        projectAlias overrideProjectAlias: String? = nil,
        sessionAlias overrideSessionAlias: String? = nil,
        turnID overrideTurnID: String? = nil,
        taskID overrideTaskID: String? = nil,
        projectLabel: String?,
        taskLabel: String?,
        phase: String,
        confidence: String,
        coverage: String,
        updatedAtMs: UInt64,
        lastProgressAtMs: UInt64,
        nowMs: UInt64,
        stale: Bool
    ) {
        let safeUpdated = min(max(1, updatedAtMs), max(1, nowMs))
        let safeProgress = min(max(1, lastProgressAtMs), safeUpdated)
        let resolvedWaitReason: String
        switch phase {
        case "waiting_approval":
            resolvedWaitReason = "approval"
        case "waiting_input":
            resolvedWaitReason = "user_input"
        default:
            resolvedWaitReason = "unspecified"
        }
        let resolvedTurnID: String
        if let overrideTurnID,
           AgentMonitorHookEventReducer.isSafeToken(overrideTurnID) {
            resolvedTurnID = overrideTurnID
        } else if AgentMonitorHookEventReducer.isSafeToken(turnKey) {
            resolvedTurnID = turnKey
        } else {
            resolvedTurnID = "turn:"
                + AgentMonitorAdapterSanitizer.hexDigest(
                    "\(source.rawValue)|\(canonicalSessionID)|hook",
                    prefix: 24
                )
        }
        self.source = source
        if let overrideTaskID,
           AgentMonitorHookEventReducer.isSafeToken(overrideTaskID) {
            self.taskID = overrideTaskID
        } else {
            self.taskID = "task:"
                + AgentMonitorAdapterSanitizer.hexDigest(
                    "\(source.rawValue)|\(canonicalSessionID)|\(resolvedTurnID)",
                    prefix: 32
                )
        }
        self.canonicalSessionID = canonicalSessionID
        self.turnID = resolvedTurnID
        self.hostAlias = hostAlias
        self.projectAlias = AgentMonitorAdapterSanitizer.sanitizedLabel(
            overrideProjectAlias
        ) ?? (
            "\(source.displayName) 项目 #"
                + AgentMonitorAdapterSanitizer.shortDigest(
                    projectIdentity,
                    prefix: 8
                )
        )
        self.sessionAlias = AgentMonitorAdapterSanitizer.sanitizedLabel(
            overrideSessionAlias
        ) ?? (
            "会话 #"
                + AgentMonitorAdapterSanitizer.shortDigest(
                    "\(source.rawValue)|\(canonicalSessionID)",
                    prefix: 8
                )
        )
        self.projectLabel = AgentMonitorAdapterSanitizer.sanitizedLabel(projectLabel)
        self.taskLabel = AgentMonitorAdapterSanitizer.sanitizedLabel(taskLabel)
        self.phase = phase
        self.waitReason = resolvedWaitReason
        self.confidence = confidence
        self.coverage = coverage
        self.observedAtMs = safeUpdated
        self.updatedAtMs = safeUpdated
        self.lastProgressAtMs = safeProgress
        self.actionable = false
        self.stale = stale
    }
}

enum AgentMonitorHookEventReducer {
    private static let coverage = "Hook events (read-only)"
    private static let activeStaleAfterMs: UInt64 = 600_000
    private static let terminalRetentionMs: UInt64 = 3_600_000

    private struct IndexedEvent {
        let event: AgentMonitorHookEvent
        let index: Int
    }

    private struct DrawnState {
        let phase: String
        let observedAtMs: UInt64
    }

    static func reduce(
        source: AgentMonitorSource,
        events: [AgentMonitorHookEvent],
        metadataBySession: [String: AgentMonitorSessionMetadataHint],
        context: AgentMonitorAdapterContext
    ) -> [AgentMonitorAdapterRecord] {
        var grouped: [String: [IndexedEvent]] = [:]
        for (index, event) in events.enumerated() {
            guard event.source == source.rawValue,
                  isSafeToken(event.canonicalSessionID) else {
                continue
            }
            grouped[event.canonicalSessionID, default: []].append(
                IndexedEvent(event: event, index: index)
            )
        }

        var records: [AgentMonitorAdapterRecord] = []
        for (sessionID, sessionEvents) in grouped {
            let sorted = sessionEvents.sorted { lhs, rhs in
                if lhs.event.observedAtMs != rhs.event.observedAtMs {
                    return lhs.event.observedAtMs < rhs.event.observedAtMs
                }
                return lhs.index < rhs.index
            }
            var latestState: DrawnState?
            var latestHeartbeatMs: UInt64?
            for indexed in sorted {
                let event = indexed.event
                let canonicalEvent = canonicalEventName(event.event)
                if let phase = mappedPhase(
                    source: source,
                    event: event
                ) {
                    latestState = DrawnState(
                        phase: phase,
                        observedAtMs: event.observedAtMs
                    )
                } else if canonicalEvent == "sessionheartbeat" {
                    latestHeartbeatMs = event.observedAtMs
                }
            }
            guard let latestState else {
                continue
            }

            var phase = latestState.phase
            var progressAtMs = latestState.observedAtMs
            if let latestHeartbeatMs,
               isActiveState(phase),
               latestHeartbeatMs >= latestState.observedAtMs {
                progressAtMs = latestHeartbeatMs
            }

            let age = ageMilliseconds(
                observedAtMs: progressAtMs,
                nowMs: context.nowMs
            )
            if age > terminalRetentionMs {
                continue
            }
            var stale = false
            if age > activeStaleAfterMs,
               (
                   phase == "running"
                       || phase == "waiting_approval"
                       || phase == "waiting_input"
                       || phase == "loaded"
               ) {
                phase = "stopped_unconfirmed"
                stale = true
            }

            let metadata = metadataBySession[sessionID]
            let projectIdentity: String
            let projectLabel: String?
            let taskLabel: String?
            if let metadata {
                projectIdentity = metadata.projectIdentity
                projectLabel = AgentMonitorAdapterSanitizer.sanitizedLabel(
                    metadata.projectLabel
                )
                taskLabel = context.hideSessionTitles
                    ? nil
                    : AgentMonitorAdapterSanitizer.sanitizedLabel(
                        metadata.taskLabel
                    )
            } else {
                projectLabel = AgentMonitorAdapterSanitizer.sanitizedLabel(
                    sorted.last?.event.projectLabel
                        ?? latestEventProjectLabel(
                            sorted: sorted,
                            observedAtMs: latestState.observedAtMs
                        )
                )
                projectIdentity = projectLabel ?? sessionID
                taskLabel = nil
            }

            records.append(
                AgentMonitorAdapterRecord(
                    hookSource: source,
                    hostAlias: context.hostAlias,
                    canonicalSessionID: sessionID,
                    turnKey: latestTurnKey(in: sorted),
                    projectIdentity: projectIdentity,
                    projectAlias: metadata?.projectAlias,
                    sessionAlias: metadata?.sessionAlias,
                    turnID: metadata?.turnID,
                    taskID: metadata?.taskID,
                    projectLabel: projectLabel,
                    taskLabel: taskLabel,
                    phase: phase,
                    confidence: stale ? "inferred" : "reported",
                    coverage: coverage,
                    updatedAtMs: progressAtMs,
                    lastProgressAtMs: progressAtMs,
                    nowMs: context.nowMs,
                    stale: stale
                )
            )
        }
        records.sort { lhs, rhs in
            if lhs.updatedAtMs != rhs.updatedAtMs {
                return lhs.updatedAtMs > rhs.updatedAtMs
            }
            return lhs.canonicalSessionID < rhs.canonicalSessionID
        }
        return records
    }

    static func isSafeToken(
        _ value: String
    ) -> Bool {
        guard !value.isEmpty,
              value.utf8.count <= 128 else {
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
                || byte == 64
                || byte == 35
                || byte == 124
        }
    }

    private static func mappedPhase(
        source: AgentMonitorSource,
        event: AgentMonitorHookEvent
    ) -> String? {
        switch canonicalEventName(event.event) {
        case "sessionstart":
            return "loaded"
        case "userpromptsubmit", "beforesubmitprompt", "turnstarted", "preinvocation":
            return "running"
        case "permissionrequest":
            return "waiting_approval"
        case "permissionresult":
            let status = normalized(event.status)
            if status == "approved" || status == "allowed" {
                return "running"
            }
            return nil
        case "taskstarted":
            if normalized(event.taskKind) == "question" {
                return "waiting_input"
            }
            return nil
        case "stop":
            if source == .cursor {
                switch normalized(event.status) {
                case "completed":
                    return "completed"
                case "aborted":
                    return "cancelled"
                case "error":
                    return "failed"
                default:
                    return "stopped_unconfirmed"
                }
            }
            if source == .codebuddy {
                switch normalized(event.status) {
                case "aborted", "cancelled", "canceled":
                    return "cancelled"
                case "error", "failed":
                    return "failed"
                case "limited":
                    return "limited"
                default:
                    return "stopped_unconfirmed"
                }
            }
            switch normalized(event.status) {
            case "aborted":
                return "cancelled"
            case "error":
                return "failed"
            default:
                return "completed"
            }
        case "stopfailure":
            let category = normalized(event.status).isEmpty
                ? normalized(event.reason)
                : normalized(event.status)
            switch category {
            case "limited", "max_tokens", "max-tokens", "rate_limit", "quota":
                return "limited"
            case "aborted", "cancelled", "canceled", "interrupted":
                return "cancelled"
            default:
                return "failed"
            }
        case "interrupt":
            return "cancelled"
        case "notification":
            guard source == .trae else {
                return nil
            }
            switch normalized(event.notificationType) {
            case "permission_prompt":
                return "waiting_approval"
            case "ask_user_question", "document_review", "browser_interaction":
                return "waiting_input"
            case "idle_prompt":
                return "completed"
            default:
                return nil
            }
        case "sessionend":
            if source == .codebuddy {
                return "stopped_unconfirmed"
            }
            switch normalized(event.reason) {
            case "completed", "exit":
                return "completed"
            case "aborted":
                return "cancelled"
            case "error":
                return "failed"
            case "archive", "window_close", "user_close":
                return "stopped_unconfirmed"
            default:
                return "stopped_unconfirmed"
            }
        default:
            return nil
        }
    }

    private static func canonicalEventName(
        _ raw: String
    ) -> String {
        String(
            raw.unicodeScalars.filter { scalar in
                (scalar.value >= 48 && scalar.value <= 57)
                    || (scalar.value >= 65 && scalar.value <= 90)
                    || (scalar.value >= 97 && scalar.value <= 122)
            }
        ).lowercased()
    }

    private static func normalized(
        _ raw: String?
    ) -> String {
        (raw ?? "").trimmingCharacters(
            in: .whitespacesAndNewlines
        ).lowercased()
    }

    private static func isActiveState(
        _ phase: String
    ) -> Bool {
        phase == "running"
            || phase == "waiting_approval"
            || phase == "waiting_input"
            || phase == "loaded"
    }

    private static func ageMilliseconds(
        observedAtMs: UInt64,
        nowMs: UInt64
    ) -> UInt64 {
        guard nowMs >= observedAtMs else {
            return 0
        }
        return nowMs - observedAtMs
    }

    private static func latestTurnKey(
        in events: [IndexedEvent]
    ) -> String {
        for indexed in events.reversed() {
            if !indexed.event.turnKey.isEmpty {
                return indexed.event.turnKey
            }
        }
        return ""
    }

    private static func latestEventProjectLabel(
        sorted: [IndexedEvent],
        observedAtMs: UInt64
    ) -> String? {
        for indexed in sorted.reversed()
        where indexed.event.observedAtMs == observedAtMs {
            if let label = indexed.event.projectLabel {
                return label
            }
        }
        return nil
    }
}
