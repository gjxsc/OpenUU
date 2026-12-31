import Foundation

/// Aggregates the existing Codex JSONL collector with the read-only adapters
/// for the other coding agents, then emits the same snapshot wire format that
/// the observer already decodes. One bad source never blocks the others.
final class AgentMonitorMultiSourceCollector {
    private let streamID: String
    private let hostAlias: String
    private let codexCollector: AgentMonitorCodexCollector
    private let adapters: [any AgentMonitorReadOnlySourceAdapter]
    private let now: () -> Date

    private var cachedCodexSnapshot: CodexSnapshotPayload?
    private var lastSentSources: [SourcePayload]?
    private var lastSentSemanticSources: [String]?
    private var lastSentRecords: [TaskPayload]?
    private var lastWatermark: UInt64 = 0
    private var forcedSnapshotRequested = false
    private(set) var visibleTaskCount: Int = 0

    init(
        streamID: String,
        hostAlias: String = "本机 OpenUU Host",
        codexConfiguration: AgentMonitorCodexCollectorConfiguration? = nil,
        adapters: [any AgentMonitorReadOnlySourceAdapter]? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.streamID = streamID
        self.hostAlias = hostAlias
        self.now = now
        self.codexCollector = AgentMonitorCodexCollector(
            configuration: codexConfiguration ?? AgentMonitorCodexCollectorConfiguration(
                hostAlias: hostAlias,
                streamID: streamID
            )
        )
        self.adapters = adapters ?? Self.defaultAdapters()
    }

    static func defaultAdapters() -> [any AgentMonitorReadOnlySourceAdapter] {
        [
            AgentMonitorOrcaAdapter(),
            AgentMonitorAntigravityAdapter(),
            AgentMonitorZCodeAdapter(),
            AgentMonitorMiniMaxCodeAdapter(),
            AgentMonitorKimiCodeAdapter(),
            AgentMonitorCursorAdapter(),
            AgentMonitorDSHAdapter(),
            AgentMonitorWorkBuddyAdapter(),
            AgentMonitorCodeBuddyAdapter(),
            AgentMonitorTraeAdapter(),
            AgentMonitorT3CodeAdapter(),
            AgentMonitorGeminiAdapter(),
        ]
    }

    func requestForcedSnapshot() {
        forcedSnapshotRequested = true
        codexCollector.requestForcedSnapshot()
    }

    func poll(
        includeMetadata: Bool,
        allowToolDisplayTitles: Bool,
        hideSessionTitles: Bool,
        hookEvents: [AgentMonitorHookEvent] = []
    ) -> String? {
        let currentDate = now()
        let nowMs = UInt64(max(0, currentDate.timeIntervalSince1970 * 1_000).rounded())

        if let codexJSON = codexCollector.poll(includeMetadata: includeMetadata),
           let data = codexJSON.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(CodexSnapshotPayload.self, from: data) {
            cachedCodexSnapshot = decoded
        }

        let context = AgentMonitorAdapterContext(
            now: currentDate,
            allowToolDisplayTitles: includeMetadata && allowToolDisplayTitles,
            hideSessionTitles: hideSessionTitles,
            hostAlias: sanitizedHostAlias(hostAlias)
        )

        var sourcesBySource: [AgentMonitorSource: SourcePayload] = [:]
        var recordsBySession: [String: [TaskPayload]] = [:]
        var orderKeys: [String] = []

        // Codex (existing production collector).
        if let codex = cachedCodexSnapshot {
            for source in codex.sources {
                guard let kind = AgentMonitorSource(rawValue: source.source) else {
                    continue
                }
                sourcesBySource[kind] = SourcePayload(
                    source: source.source,
                    status: source.status,
                    hostVersion: safeWireLabel(
                        source.hostVersion,
                        fallback: "Codex JSONL",
                        maxBytes: 64
                    ),
                    coverage: safeWireLabel(
                        source.coverage,
                        fallback: "Codex JSONL lifecycle (read-only)"
                    ),
                    confidence: source.confidence,
                    observedAtMs: source.observedAtMs
                )
            }
            for record in codex.records {
                let payload = TaskPayload(
                    taskID: record.taskID,
                    canonicalSessionID: record.canonicalSessionID,
                    turnID: record.turnID,
                    source: record.source,
                    hostAlias: safeWireLabel(
                        record.hostAlias,
                        fallback: "OpenUU Host"
                    ),
                    projectAlias: safeWireLabel(
                        record.projectAlias,
                        fallback: "Codex 项目"
                    ),
                    sessionAlias: safeWireLabel(
                        record.sessionAlias,
                        fallback: "会话"
                    ),
                    phase: record.phase,
                    waitReason: record.waitReason,
                    confidence: record.confidence,
                    coverage: safeWireLabel(
                        record.coverage,
                        fallback: "Codex JSONL lifecycle (read-only)"
                    ),
                    observedAtMs: record.observedAtMs,
                    updatedAtMs: record.updatedAtMs,
                    lastProgressAtMs: record.lastProgressAtMs,
                    actionable: false,
                    stale: record.stale,
                    projectLabel: includeMetadata ? record.projectLabel : nil,
                    taskLabel: includeMetadata && !hideSessionTitles ? record.taskLabel : nil
                )
                let key = "codex|\(record.canonicalSessionID)"
                if recordsBySession[key] == nil {
                    orderKeys.append(key)
                }
                recordsBySession[key, default: []].append(payload)
            }
        }
        if sourcesBySource[.codex] == nil {
            sourcesBySource[.codex] = SourcePayload(
                source: "codex",
                status: "unknown",
                hostVersion: "Codex JSONL",
                coverage: "Codex JSONL lifecycle (read-only)",
                confidence: "unknown",
                observedAtMs: nowMs
            )
        }

        // Sources that intentionally do not have a production collector yet.
        for unsupported in [AgentMonitorSource.claudeCode] {
            sourcesBySource[unsupported] = SourcePayload(
                source: unsupported.rawValue,
                status: "unsupported",
                hostVersion: "OpenUU",
                coverage: "Native adapter not connected",
                confidence: "unknown",
                observedAtMs: nowMs
            )
        }

        // Nine new read-only adapters + hook reducer overlay.
        for adapter in adapters {
            let source = adapter.source
            let output = adapter.collect(context: context)
            var health = output.health

            var metadataHints: [String: AgentMonitorSessionMetadataHint] = [:]
            for record in output.records {
                metadataHints[record.canonicalSessionID] = AgentMonitorSessionMetadataHint(
                    canonicalSessionID: record.canonicalSessionID,
                    projectIdentity: record.projectAlias,
                    projectLabel: record.projectLabel,
                    taskLabel: record.taskLabel,
                    projectAlias: record.projectAlias,
                    sessionAlias: record.sessionAlias,
                    turnID: record.turnID,
                    taskID: record.taskID
                )
            }

            let sourceEvents = hookEvents.filter { $0.source == source.rawValue }
            let hookRecords = sourceEvents.isEmpty
                ? []
                : AgentMonitorHookEventReducer.reduce(
                    source: source,
                    events: sourceEvents,
                    metadataBySession: metadataHints,
                    context: context
                )

            var bySession: [String: [TaskPayload]] = [:]
            for record in output.records {
                bySession[record.canonicalSessionID] = [
                    payload(
                        from: record,
                        includeMetadata: includeMetadata,
                        hideSessionTitles: hideSessionTitles
                    )
                ]
            }
            for record in hookRecords {
                bySession[record.canonicalSessionID] = [
                    payload(
                        from: record,
                        includeMetadata: includeMetadata,
                        hideSessionTitles: hideSessionTitles
                    )
                ]
            }
            for (sessionID, payloads) in bySession {
                let key = "\(source.rawValue)|\(sessionID)"
                if recordsBySession[key] == nil {
                    orderKeys.append(key)
                }
                recordsBySession[key] = payloads
            }

            if !hookRecords.isEmpty {
                health = AgentMonitorAdapterHealth(
                    source: source,
                    status: "ok",
                    hostVersion: health.hostVersion,
                    coverage: "Hook events and local metadata (read-only)",
                    confidence: "reported",
                    observedAtMs: nowMs,
                    detail: health.detail
                )
            }
            sourcesBySource[source] = SourcePayload(
                source: source.rawValue,
                status: health.status,
                hostVersion: safeWireLabel(
                    health.hostVersion,
                    fallback: "OpenUU",
                    maxBytes: 64
                ),
                coverage: safeWireLabel(
                    health.coverage,
                    fallback: "metadata (read-only)"
                ),
                confidence: health.confidence,
                observedAtMs: health.observedAtMs
            )
        }

        let sources = AgentMonitorSource.allCases.compactMap { sourcesBySource[$0] }
        var records = orderKeys.flatMap { recordsBySession[$0] ?? [] }
        records.sort { lhs, rhs in
            let lhsRank = priorityRank(lhs.phase)
            let rhsRank = priorityRank(rhs.phase)
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            if lhs.updatedAtMs != rhs.updatedAtMs {
                return lhs.updatedAtMs > rhs.updatedAtMs
            }
            return lhs.taskID < rhs.taskID
        }
        if records.count > 256 {
            records = Array(records.prefix(256))
        }
        visibleTaskCount = records.count

        let semanticSources = sources.map {
            "\($0.source)|\($0.status)|\($0.hostVersion)|\($0.coverage)|\($0.confidence)"
        }
        let healthChanged = lastSentSemanticSources != semanticSources
        let recordsChanged = lastSentRecords != records
        let isFirstSnapshot = lastSentRecords == nil
        guard forcedSnapshotRequested || isFirstSnapshot || healthChanged || recordsChanged else {
            return nil
        }

        let outgoingSources = healthChanged ? sources : (lastSentSources ?? sources)
        let watermark: UInt64
        if lastWatermark == .max {
            watermark = .max
        } else {
            watermark = max(lastWatermark + 1, nowMs)
        }
        let payload = SnapshotPayload(
            streamID: streamID,
            watermark: watermark,
            earliestReplayable: 0,
            generatedAtMs: nowMs,
            sources: outgoingSources,
            records: records
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }
        lastWatermark = watermark
        lastSentSources = outgoingSources
        lastSentSemanticSources = semanticSources
        lastSentRecords = records
        forcedSnapshotRequested = false
        return json
    }

    private func payload(
        from record: AgentMonitorAdapterRecord,
        includeMetadata: Bool,
        hideSessionTitles: Bool
    ) -> TaskPayload {
        TaskPayload(
            taskID: record.taskID,
            canonicalSessionID: record.canonicalSessionID,
            turnID: record.turnID,
            source: record.source.rawValue,
            hostAlias: safeWireLabel(
                record.hostAlias,
                fallback: "OpenUU Host"
            ),
            projectAlias: safeWireLabel(
                record.projectAlias,
                fallback: "\(record.source.displayName) 项目"
            ),
            sessionAlias: safeWireLabel(
                record.sessionAlias,
                fallback: "会话"
            ),
            phase: record.phase,
            waitReason: record.waitReason,
            confidence: record.confidence,
            coverage: safeWireLabel(
                record.coverage,
                fallback: "metadata (read-only)"
            ),
            observedAtMs: record.observedAtMs,
            updatedAtMs: record.updatedAtMs,
            lastProgressAtMs: record.lastProgressAtMs,
            actionable: record.actionable,
            stale: record.stale,
            projectLabel: includeMetadata
                ? AgentMonitorAdapterSanitizer.sanitizedLabel(record.projectLabel)
                : nil,
            taskLabel: includeMetadata && !hideSessionTitles
                ? AgentMonitorAdapterSanitizer.sanitizedLabel(record.taskLabel)
                : nil
        )
    }

    private func safeWireLabel(
        _ raw: String,
        fallback: String,
        maxBytes: Int = 120
    ) -> String {
        guard let sanitized = AgentMonitorAdapterSanitizer.sanitizedLabel(raw) else {
            return fallback
        }
        // Match crates/openuu-core/src/agent_wire.rs validate_label so no
        // single adapter string (e.g. '+' or '&') can reject the full snapshot.
        let permittedPunctuation = Set(" _-.:·()[]#@".unicodeScalars)
        var filtered = ""
        filtered.reserveCapacity(min(sanitized.utf8.count, maxBytes))
        var previousWasSpace = false
        for scalar in sanitized.unicodeScalars {
            let isControl = scalar.properties.generalCategory == .control
            let isAllowed = !isControl && (
                scalar.properties.isAlphabetic
                    || scalar.properties.numericType != nil
                    || permittedPunctuation.contains(scalar)
            )
            if isAllowed {
                if scalar == " " {
                    if !previousWasSpace && !filtered.isEmpty {
                        filtered.append(" ")
                        previousWasSpace = true
                    }
                } else {
                    filtered.unicodeScalars.append(scalar)
                    previousWasSpace = false
                }
            } else if !previousWasSpace && !filtered.isEmpty {
                filtered.append(" ")
                previousWasSpace = true
            }
        }
        let collapsed = filtered.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else {
            return fallback
        }
        var capped = ""
        var byteCount = 0
        for scalar in collapsed.unicodeScalars {
            let scalarText = String(scalar)
            let scalarBytes = scalarText.utf8.count
            if byteCount + scalarBytes > maxBytes {
                break
            }
            capped.append(scalarText)
            byteCount += scalarBytes
        }
        let finalLabel = capped.trimmingCharacters(in: .whitespacesAndNewlines)
        return finalLabel.isEmpty ? fallback : finalLabel
    }

    private func priorityRank(_ phase: String) -> Int {
        switch phase {
        case "waiting_approval", "waiting_input":
            return 0
        case "running":
            return 1
        case "stopped_unconfirmed":
            return 2
        default:
            return 3
        }
    }

    private func sanitizedHostAlias(_ input: String) -> String {
        let permittedPunctuation = Set(" _-.:·()[]#@".unicodeScalars)
        var output = ""
        var byteCount = 0
        for scalar in input.unicodeScalars {
            let token: String
            if CharacterSet.alphanumerics.contains(scalar)
                || permittedPunctuation.contains(scalar) {
                token = String(scalar)
            } else {
                token = "-"
            }
            let tokenBytes = token.utf8.count
            if byteCount + tokenBytes > 120 {
                break
            }
            output.append(token)
            byteCount += tokenBytes
        }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "OpenUU Host" : trimmed
    }
}

// MARK: - Wire payloads

private struct SnapshotPayload: Encodable {
    let streamID: String
    let watermark: UInt64
    let earliestReplayable: UInt64
    let generatedAtMs: UInt64
    let sources: [SourcePayload]
    let records: [TaskPayload]

    enum CodingKeys: String, CodingKey {
        case streamID = "stream_id"
        case watermark
        case earliestReplayable = "earliest_replayable"
        case generatedAtMs = "generated_at_ms"
        case sources
        case records
    }
}

private struct SourcePayload: Encodable, Equatable {
    let source: String
    let status: String
    let hostVersion: String
    let coverage: String
    let confidence: String
    let observedAtMs: UInt64

    enum CodingKeys: String, CodingKey {
        case source
        case status
        case hostVersion = "host_version"
        case coverage
        case confidence
        case observedAtMs = "observed_at_ms"
    }
}

private struct TaskPayload: Encodable, Equatable {
    let taskID: String
    let canonicalSessionID: String
    let turnID: String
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
    let projectLabel: String?
    let taskLabel: String?

    enum CodingKeys: String, CodingKey {
        case taskID = "task_id"
        case canonicalSessionID = "canonical_session_id"
        case turnID = "turn_id"
        case source
        case hostAlias = "host_alias"
        case projectAlias = "project_alias"
        case sessionAlias = "session_alias"
        case phase
        case waitReason = "wait_reason"
        case confidence
        case coverage
        case observedAtMs = "observed_at_ms"
        case updatedAtMs = "updated_at_ms"
        case lastProgressAtMs = "last_progress_at_ms"
        case actionable
        case stale
        case projectLabel = "project_label"
        case taskLabel = "task_label"
    }
}

// MARK: - Codex snapshot decoding

private struct CodexSnapshotPayload: Decodable {
    let sources: [CodexSourcePayload]
    let records: [CodexTaskPayload]
}

private struct CodexSourcePayload: Decodable {
    let source: String
    let status: String
    let hostVersion: String
    let coverage: String
    let confidence: String
    let observedAtMs: UInt64

    enum CodingKeys: String, CodingKey {
        case source
        case status
        case hostVersion = "host_version"
        case coverage
        case confidence
        case observedAtMs = "observed_at_ms"
    }
}

private struct CodexTaskPayload: Decodable {
    let taskID: String
    let canonicalSessionID: String
    let turnID: String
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
    let projectLabel: String?
    let taskLabel: String?

    enum CodingKeys: String, CodingKey {
        case taskID = "task_id"
        case canonicalSessionID = "canonical_session_id"
        case turnID = "turn_id"
        case source
        case hostAlias = "host_alias"
        case projectAlias = "project_alias"
        case sessionAlias = "session_alias"
        case phase
        case waitReason = "wait_reason"
        case confidence
        case coverage
        case observedAtMs = "observed_at_ms"
        case updatedAtMs = "updated_at_ms"
        case lastProgressAtMs = "last_progress_at_ms"
        case actionable
        case stale
        case projectLabel = "project_label"
        case taskLabel = "task_label"
    }
}
