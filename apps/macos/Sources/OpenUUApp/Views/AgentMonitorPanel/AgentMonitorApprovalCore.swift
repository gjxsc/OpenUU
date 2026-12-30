import CryptoKit
import Foundation

enum AgentMonitorApprovalKind: String, Codable, Equatable, Sendable {
    case command
    case fileChange = "file_change"
    case permissions
    case other

    var displayName: String {
        switch self {
        case .command: return "执行命令"
        case .fileChange: return "修改文件"
        case .permissions: return "请求权限"
        case .other: return "工具确认"
        }
    }

    var symbolName: String {
        switch self {
        case .command: return "terminal"
        case .fileChange: return "doc.badge.gearshape"
        case .permissions: return "lock.shield"
        case .other: return "questionmark.circle"
        }
    }
}

enum AgentMonitorApprovalChoice: String, Codable, Equatable, Sendable {
    case approve
    case deny

    var displayName: String {
        switch self {
        case .approve: return "批准"
        case .deny: return "拒绝"
        }
    }
}

struct AgentMonitorApprovalOption: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let label: String
    let choice: AgentMonitorApprovalChoice?

    init(
        id: String,
        label: String,
        choice: AgentMonitorApprovalChoice?
    ) {
        self.id = id
        self.label = label
        self.choice = choice
    }
}

enum AgentMonitorApprovalOptionCodec {
    static let trailerPrefix = " [[options:"
    static let metaTrailerPrefix = " [[meta:"
    static let trailerSuffix = "]]"

    static func encodeTrailer(_ options: [AgentMonitorApprovalOption]) -> String {
        guard !options.isEmpty else {
            return ""
        }
        let encodedItems: [String] = options.prefix(6).compactMap { option in
            let safeLabel = sanitizeTrailerValue(option.label)
            guard !safeLabel.isEmpty else {
                return nil
            }
            let token = option.choice?.rawValue ?? "info"
            return "\(token)=\(safeLabel)"
        }
        guard !encodedItems.isEmpty else {
            return ""
        }
        return trailerPrefix + encodedItems.joined(separator: "|") + trailerSuffix
    }

    static func encodeMetaTrailer(
        source: String?,
        projectLabel: String?,
        taskLabel: String?
    ) -> String {
        var entries: [String] = []
        if let source = source.map(sanitizeTrailerValue), !source.isEmpty {
            entries.append("source=\(source)")
        }
        if let project = projectLabel.map(sanitizeTrailerValue),
           !project.isEmpty,
           project != "未知项目" {
            entries.append("project=\(project)")
        }
        if let task = taskLabel.map(sanitizeTrailerValue), !task.isEmpty {
            entries.append("task=\(task)")
        }
        guard !entries.isEmpty else {
            return ""
        }
        return metaTrailerPrefix + entries.joined(separator: "|") + trailerSuffix
    }

    private static func sanitizeTrailerValue(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "|", with: " ")
            .replacingOccurrences(of: "=", with: " ")
            .replacingOccurrences(of: "[", with: "(")
            .replacingOccurrences(of: "]", with: ")")
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parseDetail(
        _ rawDetail: String
    ) -> (content: String, options: [AgentMonitorApprovalOption]) {
        let parsed = parseDetailWithMetadata(rawDetail)
        return (parsed.content, parsed.options)
    }

    static func parseDetailWithMetadata(
        _ rawDetail: String
    ) -> (
        content: String,
        options: [AgentMonitorApprovalOption],
        source: String?,
        projectLabel: String?,
        taskLabel: String?
    ) {
        var remaining = rawDetail
        var options: [AgentMonitorApprovalOption] = []
        var source: String?
        var projectLabel: String?
        var taskLabel: String?

        while remaining.hasSuffix(trailerSuffix) {
            let optionsRange = remaining.range(of: trailerPrefix, options: .backwards)
            let metaRange = remaining.range(of: metaTrailerPrefix, options: .backwards)

            enum TrailerKind { case options, meta }
            let chosen: (kind: TrailerKind, range: Range<String.Index>)?
            switch (optionsRange, metaRange) {
            case let (o?, m?):
                chosen = o.lowerBound > m.lowerBound ? (.options, o) : (.meta, m)
            case let (o?, nil):
                chosen = (.options, o)
            case let (nil, m?):
                chosen = (.meta, m)
            case (nil, nil):
                chosen = nil
            }
            guard let chosen else {
                break
            }
            let bodyStart = chosen.range.upperBound
            let bodyEnd = remaining.index(remaining.endIndex, offsetBy: -trailerSuffix.count)
            guard bodyStart <= bodyEnd else {
                break
            }
            let body = String(remaining[bodyStart..<bodyEnd])
            remaining = String(remaining[..<chosen.range.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)

            switch chosen.kind {
            case .options:
                if options.isEmpty {
                    for (index, part) in body.split(separator: "|", omittingEmptySubsequences: true).enumerated() {
                        let entry = String(part)
                        guard let eq = entry.firstIndex(of: "=") else {
                            continue
                        }
                        let token = String(entry[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
                        let label = String(entry[entry.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !label.isEmpty else {
                            continue
                        }
                        let choice: AgentMonitorApprovalChoice?
                        switch token {
                        case "approve": choice = .approve
                        case "deny": choice = .deny
                        default: choice = nil
                        }
                        options.append(
                            AgentMonitorApprovalOption(
                                id: "opt-\(index)-\(token)",
                                label: label,
                                choice: choice
                            )
                        )
                    }
                }
            case .meta:
                for part in body.split(separator: "|", omittingEmptySubsequences: true) {
                    let entry = String(part)
                    guard let eq = entry.firstIndex(of: "=") else {
                        continue
                    }
                    let key = String(entry[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let val = String(entry[entry.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !val.isEmpty else {
                        continue
                    }
                    switch key {
                    case "source":
                        if source == nil { source = val }
                    case "project":
                        if projectLabel == nil { projectLabel = val }
                    case "task":
                        if taskLabel == nil { taskLabel = val }
                    default:
                        break
                    }
                }
            }
        }
        return (remaining, options, source, projectLabel, taskLabel)
    }

    static func inferChoice(
        explicitDecision: String?,
        label: String
    ) -> AgentMonitorApprovalChoice? {
        if let raw = explicitDecision?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !raw.isEmpty {
            if raw == "allow"
                || raw == "approve"
                || raw == "accept"
                || raw == "yes"
                || raw == "permit"
                || raw.hasPrefix("allow_")
                || raw.hasPrefix("approve_")
                || raw.contains("always_allow")
                || raw.contains("allow_always") {
                return .approve
            }
            if raw == "deny"
                || raw == "reject"
                || raw == "decline"
                || raw == "block"
                || raw == "cancel"
                || raw == "no"
                || raw.hasPrefix("deny_")
                || raw.hasPrefix("reject_") {
                return .deny
            }
        }
        let lowered = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowered.contains("拒绝")
            || lowered.contains("取消")
            || lowered.contains("禁止")
            || lowered.contains("不同意")
            || lowered.contains("deny")
            || lowered.contains("reject")
            || lowered.contains("decline")
            || lowered.contains("cancel")
            || lowered.contains("block")
            || lowered == "no" {
            return .deny
        }
        if lowered.contains("允许")
            || lowered.contains("批准")
            || lowered.contains("同意")
            || lowered.contains("通过")
            || lowered.contains("继续")
            || lowered.contains("allow")
            || lowered.contains("approve")
            || lowered.contains("accept")
            || lowered.contains("permit")
            || lowered == "yes" {
            return .approve
        }
        return nil
    }
}

enum AgentMonitorApprovalDecisionStatus: String, Codable, Equatable, Sendable {
    case applied
    case rejectedUnauthorized = "rejected_unauthorized"
    case rejectedExpired = "rejected_expired"
    case rejectedStale = "rejected_stale"
    case rejectedDuplicate = "rejected_duplicate"
    case rejectedConflict = "rejected_conflict"
    case rejectedUnavailable = "rejected_unavailable"
    case withdrawn
    case deliveryFailed = "delivery_failed"

    var displayName: String {
        switch self {
        case .applied: return "已送达并处理"
        case .rejectedUnauthorized: return "未授权"
        case .rejectedExpired: return "已过期"
        case .rejectedStale: return "请求已失效"
        case .rejectedDuplicate: return "重复决定已忽略"
        case .rejectedConflict: return "决定冲突"
        case .rejectedUnavailable: return "当前不可用"
        case .withdrawn: return "请求已撤回"
        case .deliveryFailed: return "送达失败"
        }
    }

    var isApplied: Bool {
        self == .applied
    }
}

struct AgentMonitorApprovalRequest: Identifiable, Codable, Equatable, Sendable {
    let approvalID: String
    let taskID: String
    let turnID: String
    let itemID: String
    let kind: AgentMonitorApprovalKind
    let title: String
    let detail: String
    let revision: Int
    let createdAtMS: UInt64
    let expiresAtMS: UInt64
    let projectLabel: String?
    let taskLabel: String?
    let hostAlias: String?
    let sourceHint: String?
    let options: [AgentMonitorApprovalOption]

    init(
        approvalID: String,
        taskID: String,
        turnID: String,
        itemID: String,
        kind: AgentMonitorApprovalKind,
        title: String,
        detail: String,
        revision: Int,
        createdAtMS: UInt64,
        expiresAtMS: UInt64,
        projectLabel: String?,
        taskLabel: String?,
        hostAlias: String?,
        sourceHint: String? = nil,
        options: [AgentMonitorApprovalOption] = []
    ) {
        self.approvalID = approvalID
        self.taskID = taskID
        self.turnID = turnID
        self.itemID = itemID
        self.kind = kind
        self.title = title
        self.detail = detail
        self.revision = revision
        self.createdAtMS = createdAtMS
        self.expiresAtMS = expiresAtMS
        self.projectLabel = projectLabel
        self.taskLabel = taskLabel
        self.hostAlias = hostAlias
        self.sourceHint = sourceHint
        self.options = options
    }

    var id: String { approvalID }

    var createdAt: Date {
        Date(timeIntervalSince1970: Double(createdAtMS) / 1_000)
    }

    var expiresAt: Date {
        Date(timeIntervalSince1970: Double(expiresAtMS) / 1_000)
    }

    func isExpired(at now: Date) -> Bool {
        now.timeIntervalSince1970 * 1_000 >= Double(expiresAtMS)
    }

    var displayContent: String {
        AgentMonitorApprovalOptionCodec.parseDetail(detail)
            .content
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var resolvedOptions: [AgentMonitorApprovalOption] {
        if !options.isEmpty {
            return options
        }
        let parsed = AgentMonitorApprovalOptionCodec.parseDetail(detail).options
        if !parsed.isEmpty {
            return parsed
        }
        return [
            AgentMonitorApprovalOption(id: "approve", label: "批准", choice: .approve),
            AgentMonitorApprovalOption(id: "deny", label: "拒绝", choice: .deny),
        ]
    }

    var displayTitle: String {
        let project = projectLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let task = taskLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (project?.isEmpty == false ? project : nil, task?.isEmpty == false ? task : nil) {
        case let (project?, task?):
            return "\(project) · \(task)"
        case let (project?, nil):
            return project
        case let (nil, task?):
            return task
        case (nil, nil):
            return "\(kind.displayName)审批"
        }
    }
}

enum AgentMonitorApprovalDecisionState: Equatable, Sendable {
    case pending
    case confirming(AgentMonitorApprovalChoice)
    case sending(AgentMonitorApprovalChoice)
    case resolved(choice: AgentMonitorApprovalChoice, status: AgentMonitorApprovalDecisionStatus)
    case localFailure(String)
}

struct AgentMonitorApprovalItem: Identifiable, Equatable, Sendable {
    let request: AgentMonitorApprovalRequest
    var state: AgentMonitorApprovalDecisionState = .pending
    var selectedOptionLabel: String? = nil

    var id: String { request.approvalID }

    func isActionable(at now: Date) -> Bool {
        guard !request.isExpired(at: now) else {
            return false
        }
        return state == .pending
    }

    var isPendingConfirmation: Bool {
        if case .confirming = state {
            return true
        }
        return false
    }

    var isSending: Bool {
        if case .sending = state {
            return true
        }
        return false
    }

    var isResolved: Bool {
        switch state {
        case .resolved:
            return true
        default:
            return false
        }
    }
}

struct AgentMonitorApprovalDecisionPayload: Codable, Equatable, Sendable {
    let approvalID: String
    let expectedRevision: Int
    let choice: AgentMonitorApprovalChoice
    let idempotencyKey: String

    enum CodingKeys: String, CodingKey {
        case approvalID = "approval_id"
        case expectedRevision = "expected_revision"
        case choice
        case idempotencyKey = "idempotency_key"
    }
}

struct AgentMonitorApprovalResult: Codable, Equatable, Sendable {
    let approvalID: String
    let choice: AgentMonitorApprovalChoice?
    let status: AgentMonitorApprovalDecisionStatus
    let resolvedAtMS: UInt64?
    let revision: Int?

    enum CodingKeys: String, CodingKey {
        case approvalID = "approval_id"
        case choice
        case status
        case resolvedAtMS = "resolved_at_ms"
        case revision
    }
}

struct AgentMonitorApprovalHookPayload: Codable, Equatable, Sendable {
    let approvalID: String
    let taskID: String
    let turnID: String
    let itemID: String
    let kind: AgentMonitorApprovalKind
    let title: String
    let detail: String
    let projectLabel: String
    let taskLabel: String
    let createdAtMS: UInt64
    let expiresAtMS: UInt64
    let source: String
    let options: [AgentMonitorApprovalOption]

    init(
        approvalID: String,
        taskID: String,
        turnID: String,
        itemID: String,
        kind: AgentMonitorApprovalKind,
        title: String,
        detail: String,
        projectLabel: String,
        taskLabel: String,
        createdAtMS: UInt64,
        expiresAtMS: UInt64,
        source: String = "codex",
        options: [AgentMonitorApprovalOption] = []
    ) {
        self.approvalID = approvalID
        self.taskID = taskID
        self.turnID = turnID
        self.itemID = itemID
        self.kind = kind
        self.title = title
        self.detail = detail
        self.projectLabel = projectLabel
        self.taskLabel = taskLabel
        self.createdAtMS = createdAtMS
        self.expiresAtMS = expiresAtMS
        self.source = source
        self.options = options
    }

    enum CodingKeys: String, CodingKey {
        case approvalID = "approval_id"
        case taskID = "task_id"
        case turnID = "turn_id"
        case itemID = "item_id"
        case kind
        case title
        case detail
        case projectLabel = "project_label"
        case taskLabel = "task_label"
        case createdAtMS = "created_at_ms"
        case expiresAtMS = "expires_at_ms"
        case source
        case options
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        approvalID = try container.decode(String.self, forKey: .approvalID)
        taskID = try container.decode(String.self, forKey: .taskID)
        turnID = try container.decode(String.self, forKey: .turnID)
        itemID = try container.decode(String.self, forKey: .itemID)
        kind = try container.decode(AgentMonitorApprovalKind.self, forKey: .kind)
        title = try container.decode(String.self, forKey: .title)
        detail = try container.decode(String.self, forKey: .detail)
        projectLabel = try container.decode(String.self, forKey: .projectLabel)
        taskLabel = try container.decode(String.self, forKey: .taskLabel)
        createdAtMS = try container.decode(UInt64.self, forKey: .createdAtMS)
        expiresAtMS = try container.decode(UInt64.self, forKey: .expiresAtMS)
        source = try container.decodeIfPresent(String.self, forKey: .source) ?? "codex"
        options = try container.decodeIfPresent([AgentMonitorApprovalOption].self, forKey: .options) ?? []
    }

    var requestJSON: String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    var ffiRequestJSON: String? {
        guard expiresAtMS > createdAtMS else {
            return nil
        }
        let ttl = min(expiresAtMS - createdAtMS, 5 * 60 * 1_000)
        guard ttl > 0 else {
            return nil
        }
        var wireDetail = detail
        let metaTrailer = AgentMonitorApprovalOptionCodec.encodeMetaTrailer(
            source: source,
            projectLabel: projectLabel,
            taskLabel: taskLabel
        )
        if !metaTrailer.isEmpty && wireDetail.utf8.count + metaTrailer.utf8.count <= 2_048 {
            wireDetail += metaTrailer
        }
        if !options.isEmpty {
            let trailer = AgentMonitorApprovalOptionCodec.encodeTrailer(options)
            if !trailer.isEmpty && wireDetail.utf8.count + trailer.utf8.count <= 2_048 {
                wireDetail += trailer
            }
        }
        let object: [String: Any] = [
            "approval_id": approvalID,
            "task_id": taskID,
            "turn_id": turnID,
            "item_id": itemID,
            "kind": kind.rawValue,
            "title": title,
            "detail": wireDetail,
            "ttl_ms": ttl,
        ]
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(
                  withJSONObject: object,
                  options: [.sortedKeys]
              ) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}

enum AgentMonitorApprovalHookDecision: String, Codable, Equatable, Sendable {
    case allow
    case deny
    case unavailable
}

struct AgentMonitorApprovalHookWireRequest: Codable, Equatable, Sendable {
    let event: String
    let payload: AgentMonitorApprovalHookPayload
}

struct AgentMonitorApprovalHookWireResponse: Codable, Equatable, Sendable {
    let decision: AgentMonitorApprovalHookDecision
    let message: String?
}

enum AgentMonitorApprovalWireCodec {
    private static let maxFrameBytes = 64 * 1024
    private static let allowedIDCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.:@#|"
    )

    static func decodeRequest(_ json: String) -> AgentMonitorApprovalRequest? {
        guard let data = json.data(using: .utf8),
              data.count <= maxFrameBytes,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let request = decodeRequestObject(object) else {
            return nil
        }
        return request
    }

    static func decodeRequestObject(_ object: [String: Any]) -> AgentMonitorApprovalRequest? {
        guard let approvalID = object["approval_id"] as? String,
              let taskID = object["task_id"] as? String,
              let turnID = object["turn_id"] as? String,
              let itemID = object["item_id"] as? String,
              let kindRaw = object["kind"] as? String,
              let kind = AgentMonitorApprovalKind(rawValue: kindRaw),
              let title = object["title"] as? String,
              let detail = object["detail"] as? String,
              let revision = object["revision"] as? Int,
              let createdAt = uint64Value(object["created_at_ms"]),
              let expiresAt = uint64Value(object["expires_at_ms"]) else {
            return nil
        }
        guard isToken(approvalID, maxLength: 128),
              isToken(taskID, maxLength: 128),
              isToken(turnID, maxLength: 128),
              isToken(itemID, maxLength: 128),
              revision == 1,
              createdAt > 0,
              expiresAt > createdAt,
              expiresAt - createdAt <= 5 * 60 * 1_000,
              isValidApprovalText(title, maxBytes: 80, allowEmpty: false),
              isValidApprovalText(detail, maxBytes: 2_048, allowEmpty: true) else {
            return nil
        }
        let projectLabel = decodeOptionalLabel(object["project_label"])
        let taskLabel = decodeOptionalLabel(object["task_label"])
        let hostAlias = decodeOptionalLabel(object["host_alias"])
        if object["project_label"] != nil, projectLabel == nil {
            return nil
        }
        if object["task_label"] != nil, taskLabel == nil {
            return nil
        }
        if object["host_alias"] != nil, hostAlias == nil {
            return nil
        }
        let decodedOptions = decodeOptionsArray(object["options"])
        let parsedTrailer = AgentMonitorApprovalOptionCodec.parseDetailWithMetadata(detail)
        let finalOptions = decodedOptions.isEmpty ? parsedTrailer.options : decodedOptions
        let resolvedProjectLabel: String? = projectLabel ?? parsedTrailer.projectLabel.flatMap {
            isValidLabel($0, maxBytes: 120) ? $0 : nil
        }
        let resolvedTaskLabel: String? = taskLabel ?? parsedTrailer.taskLabel.flatMap {
            isValidLabel($0, maxBytes: 120) ? $0 : nil
        }
        let explicitSource = (object["source"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let inferredSource = (explicitSource?.isEmpty == false ? explicitSource : nil)
            ?? parsedTrailer.source?.lowercased()
            ?? (approvalID.hasPrefix("apr_agy_") ? "antigravity" : nil)
        return AgentMonitorApprovalRequest(
            approvalID: approvalID,
            taskID: taskID,
            turnID: turnID,
            itemID: itemID,
            kind: kind,
            title: title,
            detail: detail,
            revision: revision,
            createdAtMS: createdAt,
            expiresAtMS: expiresAt,
            projectLabel: resolvedProjectLabel,
            taskLabel: resolvedTaskLabel,
            hostAlias: hostAlias,
            sourceHint: inferredSource,
            options: finalOptions
        )
    }

    private static func decodeOptionsArray(_ raw: Any?) -> [AgentMonitorApprovalOption] {
        guard let items = raw as? [Any] else {
            return []
        }
        var result: [AgentMonitorApprovalOption] = []
        for (index, item) in items.prefix(6).enumerated() {
            if let text = item as? String,
               isValidApprovalText(text, maxBytes: 80, allowEmpty: false) {
                let choice = AgentMonitorApprovalOptionCodec.inferChoice(
                    explicitDecision: nil,
                    label: text
                )
                result.append(
                    AgentMonitorApprovalOption(
                        id: "opt-\(index)",
                        label: text,
                        choice: choice
                    )
                )
            } else if let obj = item as? [String: Any] {
                let rawLabel = (obj["label"] as? String)
                    ?? (obj["title"] as? String)
                    ?? (obj["text"] as? String)
                    ?? (obj["name"] as? String)
                guard let rawLabel,
                      isValidApprovalText(rawLabel, maxBytes: 80, allowEmpty: false) else {
                    continue
                }
                let rawDecision = (obj["choice"] as? String)
                    ?? (obj["behavior"] as? String)
                    ?? (obj["decision"] as? String)
                    ?? (obj["action"] as? String)
                    ?? (obj["value"] as? String)
                let choice = AgentMonitorApprovalOptionCodec.inferChoice(
                    explicitDecision: rawDecision,
                    label: rawLabel
                )
                let id = (obj["id"] as? String).flatMap { isToken($0, maxLength: 64) ? $0 : nil }
                    ?? "opt-\(index)"
                result.append(
                    AgentMonitorApprovalOption(
                        id: id,
                        label: rawLabel,
                        choice: choice
                    )
                )
            }
        }
        return result
    }

    static func decodeDecision(_ json: String) -> AgentMonitorApprovalDecisionPayload? {
        guard let data = json.data(using: .utf8),
              data.count <= maxFrameBytes,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let approvalID = object["approval_id"] as? String,
              let revision = object["expected_revision"] as? Int,
              let choiceRaw = object["choice"] as? String,
              let choice = AgentMonitorApprovalChoice(rawValue: choiceRaw),
              let idempotencyKey = object["idempotency_key"] as? String,
              isToken(approvalID, maxLength: 128),
              revision == 1,
              isToken(idempotencyKey, maxLength: 80),
              idempotencyKey.count >= 16 else {
            return nil
        }
        return AgentMonitorApprovalDecisionPayload(
            approvalID: approvalID,
            expectedRevision: revision,
            choice: choice,
            idempotencyKey: idempotencyKey
        )
    }

    static func decodeResult(_ json: String) -> AgentMonitorApprovalResult? {
        guard let data = json.data(using: .utf8),
              data.count <= maxFrameBytes,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return decodeResultObject(object)
    }

    static func decodeResultObject(_ object: [String: Any]) -> AgentMonitorApprovalResult? {
        guard let approvalID = object["approval_id"] as? String,
              isToken(approvalID, maxLength: 128),
              let statusRaw = object["status"] as? String,
              let status = AgentMonitorApprovalDecisionStatus(rawValue: statusRaw) else {
            return nil
        }
        var choice: AgentMonitorApprovalChoice?
        if let choiceRaw = object["choice"] as? String, !choiceRaw.isEmpty {
            guard let parsed = AgentMonitorApprovalChoice(rawValue: choiceRaw) else {
                return nil
            }
            choice = parsed
        }
        let resolvedAt = uint64Value(object["resolved_at_ms"])
        let revision = object["revision"] as? Int
        return AgentMonitorApprovalResult(
            approvalID: approvalID,
            choice: choice,
            status: status,
            resolvedAtMS: resolvedAt,
            revision: revision
        )
    }

    static func decodeHookPayload(_ json: String) -> AgentMonitorApprovalHookPayload? {
        guard let data = json.data(using: .utf8),
              data.count <= maxFrameBytes,
              let payload = try? JSONDecoder().decode(
                  AgentMonitorApprovalHookPayload.self,
                  from: data
              ),
              payload.requestJSON != nil,
              validateHookPayload(payload) else {
            return nil
        }
        return payload
    }

    static func validateHookPayload(_ payload: AgentMonitorApprovalHookPayload) -> Bool {
        isToken(payload.approvalID, maxLength: 128)
            && isToken(payload.taskID, maxLength: 128)
            && isToken(payload.turnID, maxLength: 128)
            && isToken(payload.itemID, maxLength: 128)
            && isValidApprovalText(payload.title, maxBytes: 80, allowEmpty: false)
            && isValidApprovalText(payload.detail, maxBytes: 2_048, allowEmpty: true)
            && isValidLabel(payload.projectLabel, maxBytes: 120)
            && isValidLabel(payload.taskLabel, maxBytes: 120)
            && payload.createdAtMS > 0
            && payload.expiresAtMS > payload.createdAtMS
            && payload.expiresAtMS - payload.createdAtMS <= 5 * 60 * 1_000
    }

    static func encodeDecision(_ payload: AgentMonitorApprovalDecisionPayload) -> String? {
        encodeJSON(payload)
    }

    static func encodeHookRequest(_ payload: AgentMonitorApprovalHookPayload) -> String? {
        encodeJSON(
            AgentMonitorApprovalHookWireRequest(
                event: "approval_request",
                payload: payload
            )
        )
    }

    static func encodeHookResponse(
        decision: AgentMonitorApprovalHookDecision,
        message: String? = nil
    ) -> String? {
        encodeJSON(
            AgentMonitorApprovalHookWireResponse(
                decision: decision,
                message: message
            )
        )
    }

    static func encodeJSON<T: Encodable>(_ value: T) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func isToken(_ value: String, maxLength: Int) -> Bool {
        !value.isEmpty
            && value.utf8.count <= maxLength
            && value.unicodeScalars.allSatisfy {
                allowedIDCharacters.contains($0)
            }
    }

    static func isValidApprovalText(
        _ value: String,
        maxBytes: Int,
        allowEmpty: Bool
    ) -> Bool {
        if value.isEmpty {
            return allowEmpty
        }
        guard value.utf8.count <= maxBytes else {
            return false
        }
        return !value.unicodeScalars.contains { scalar in
            return scalar.properties.generalCategory == .control
                || scalar.properties.generalCategory == .lineSeparator
                || scalar.properties.generalCategory == .paragraphSeparator
                || isBidiControl(scalar.value)
        }
    }

    static func isValidLabel(_ value: String?, maxBytes: Int) -> Bool {
        guard let value, !value.isEmpty else {
            return true
        }
        guard value.utf8.count <= maxBytes else {
            return false
        }
        return !value.unicodeScalars.contains { scalar in
            scalar.properties.generalCategory == .control
                || scalar.properties.generalCategory == .lineSeparator
                || scalar.properties.generalCategory == .paragraphSeparator
                || scalar.value == 0x2F
                || scalar.value == 0x5C
                || scalar.value == 0x3C
                || scalar.value == 0x3E
                || scalar.value == 0x22
                || scalar.value == 0x27
                || scalar.value == 0x60
                || isBidiControl(scalar.value)
        }
    }

    static func isBidiControl(_ value: UInt32) -> Bool {
        value == 0x200E
            || value == 0x200F
            || (0x202A...0x202E).contains(value)
            || (0x2066...0x2069).contains(value)
    }

    private static func decodeOptionalLabel(_ raw: Any?) -> String? {
        guard let raw else {
            return nil
        }
        guard let label = raw as? String, isValidLabel(label, maxBytes: 120) else {
            return nil
        }
        return label
    }

    private static func uint64Value(_ raw: Any?) -> UInt64? {
        if let value = raw as? UInt64 {
            return value
        }
        if let value = raw as? Int, value >= 0 {
            return UInt64(value)
        }
        if let value = raw as? NSNumber {
            let doubleValue = value.doubleValue
            guard doubleValue >= 0, doubleValue <= Double(UInt64.max) else {
                return nil
            }
            return UInt64(doubleValue)
        }
        return nil
    }
}

struct AgentMonitorPendingApprovalGrant: Codable, Equatable, Sendable {
    let pending: Bool
    let subjectDeviceID: String
    let scopes: [String]
    let expectedRevision: Int
    let expiresAtMS: UInt64?
    let direction: String
    let purpose: String
    let hostGeneration: Int

    enum CodingKeys: String, CodingKey {
        case pending
        case subjectDeviceID = "subject_device_id"
        case scopes
        case expectedRevision = "expected_revision"
        case expiresAtMS = "expires_at_ms"
        case direction
        case purpose
        case hostGeneration = "host_generation"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pending = try container.decodeIfPresent(Bool.self, forKey: .pending) ?? false
        subjectDeviceID = try container.decodeIfPresent(String.self, forKey: .subjectDeviceID) ?? ""
        scopes = try container.decodeIfPresent([String].self, forKey: .scopes) ?? []
        expectedRevision = try container.decodeIfPresent(Int.self, forKey: .expectedRevision) ?? 0
        expiresAtMS = try container.decodeIfPresent(UInt64.self, forKey: .expiresAtMS)
        direction = try container.decodeIfPresent(String.self, forKey: .direction) ?? ""
        purpose = try container.decodeIfPresent(String.self, forKey: .purpose) ?? ""
        hostGeneration = try container.decodeIfPresent(Int.self, forKey: .hostGeneration) ?? 0
    }

    init(
        pending: Bool,
        subjectDeviceID: String,
        scopes: [String],
        expectedRevision: Int,
        expiresAtMS: UInt64?,
        direction: String,
        purpose: String,
        hostGeneration: Int
    ) {
        self.pending = pending
        self.subjectDeviceID = subjectDeviceID
        self.scopes = scopes
        self.expectedRevision = expectedRevision
        self.expiresAtMS = expiresAtMS
        self.direction = direction
        self.purpose = purpose
        self.hostGeneration = hostGeneration
    }

    var subjectAlias: String {
        AgentMonitorRuntimeAlias.device(subjectDeviceID)
    }

    var expiryDate: Date? {
        expiresAtMS.map { Date(timeIntervalSince1970: Double($0) / 1_000) }
    }

    func isActive(at now: Date) -> Bool {
        guard pending,
              !subjectDeviceID.isEmpty,
              expectedRevision >= 0,
              direction == "observer_to_host",
              purpose == "native_action",
              scopes.contains("approval.read"),
              scopes.contains("approval.decide"),
              let expiresAtMS,
              expiresAtMS > 0 else {
            return false
        }
        return UInt64(max(0, now.timeIntervalSince1970 * 1_000)) < expiresAtMS
    }
}

enum AgentMonitorApprovalFrameDecoder {
    static func decodeRequestFrame(_ json: String) -> AgentMonitorApprovalRequest? {
        guard let object = topLevelObject(json),
              (object["frame_tag"] as? Int) == 21,
              let request = object["approval_request"] as? [String: Any] else {
            return nil
        }
        return AgentMonitorApprovalWireCodec.decodeRequestObject(request)
    }

    static func decodeResultFrame(_ json: String) -> AgentMonitorApprovalResult? {
        guard let object = topLevelObject(json),
              (object["frame_tag"] as? Int) == 23,
              let result = object["approval_result"] as? [String: Any] else {
            return nil
        }
        return AgentMonitorApprovalWireCodec.decodeResultObject(result)
    }

    static func decodeWithdrawFrame(
        _ json: String
    ) -> (approvalID: String, revision: Int, reasonCode: String)? {
        guard let object = topLevelObject(json),
              (object["frame_tag"] as? Int) == 24,
              let withdraw = object["approval_withdraw"] as? [String: Any],
              let approvalID = withdraw["approval_id"] as? String,
              !approvalID.isEmpty,
              approvalID.utf8.count <= 128,
              let revision = withdraw["revision"] as? Int,
              revision == 1 else {
            return nil
        }
        let reason = (withdraw["reason_code"] as? String) ?? ""
        return (approvalID, revision, reason)
    }

    static func decodeDecisionApprovalID(_ json: String) -> String? {
        guard let object = topLevelObject(json),
              (object["frame_tag"] as? Int) == 22,
              let decision = object["approval_decision"] as? [String: Any],
              let approvalID = decision["approval_id"] as? String,
              !approvalID.isEmpty,
              approvalID.utf8.count <= 128 else {
            return nil
        }
        return approvalID
    }

    private static func topLevelObject(_ json: String) -> [String: Any]? {
        guard let data = json.data(using: .utf8),
              data.count <= 64 * 1024 else {
            return nil
        }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

enum AgentMonitorApprovalSanitizer {
    static let maxHookInputBytes = 64 * 1024
    static let approvalTTLMS: UInt64 = 4 * 60 * 1_000

    static func makeHookPayload(
        from rawInput: Data,
        metadataStore: AgentMonitorCodexMetadataStore = AgentMonitorCodexMetadataStore(),
        now: Date = Date()
    ) -> AgentMonitorApprovalHookPayload? {
        guard rawInput.count <= maxHookInputBytes,
              let root = try? JSONSerialization.jsonObject(with: rawInput) as? [String: Any] else {
            return nil
        }
        let codexEvent = root["hook_event_name"] as? String
        let agyEvent = root["hookEventName"] as? String
        let isAntigravityPreToolUse = agyEvent == "PreToolUse"
        if !isAntigravityPreToolUse,
           let eventName = codexEvent,
           eventName != "PermissionRequest" {
            return nil
        }

        let sessionID: String
        let turnID: String
        let toolNameRaw: String
        let cwd: String?
        let toolInput: Any?

        if isAntigravityPreToolUse {
            guard let conversationID = root["conversationId"] as? String,
                  !conversationID.isEmpty,
                  let toolCall = root["toolCall"] as? [String: Any],
                  let name = toolCall["name"] as? String,
                  !name.isEmpty else {
                return nil
            }
            guard requiresAntigravityPreToolApproval(
                toolName: name,
                toolInput: toolCall["args"],
                root: root
            ) else {
                return nil
            }
            sessionID = conversationID
            if let callID = toolCall["id"] as? String, !callID.isEmpty {
                turnID = callID
            } else if let stepIdx = root["stepIdx"] as? Int {
                turnID = "step-\(stepIdx)"
            } else {
                turnID = "agy-pretool"
            }
            toolNameRaw = name
            let workspaceFirst = (root["workspacePaths"] as? [String])?.first
            cwd = (root["cwd"] as? String) ?? workspaceFirst
            toolInput = toolCall["args"]
        } else {
            guard let sid = root["session_id"] as? String,
                  !sid.isEmpty,
                  let tid = root["turn_id"] as? String,
                  !tid.isEmpty,
                  let name = root["tool_name"] as? String,
                  !name.isEmpty else {
                return nil
            }
            sessionID = sid
            turnID = tid
            toolNameRaw = name
            cwd = root["cwd"] as? String
            toolInput = root["tool_input"]
        }

        let toolName = sanitizeIdentifier(toolNameRaw, maxBytes: 64) ?? "tool"
        let kind = approvalKind(toolName: toolName, toolInput: toolInput)
        let title = approvalTitle(kind: kind, toolName: toolName)
        let extractedOptions = extractRequestOptions(root: root, toolInput: toolInput)
        let detail = approvalDetail(
            kind: kind,
            toolName: toolName,
            toolInput: toolInput,
            root: root
        )

        let source = isAntigravityPreToolUse ? "antigravity" : "codex"
        let metadata = isAntigravityPreToolUse
            ? nil
            : metadataStore.metadata(forSessionIdentifier: sessionID)
        let projectLabel = metadata?.projectName
            ?? projectBasename(from: cwd)
            ?? "未知项目"
        let taskLabel: String
        if isAntigravityPreToolUse {
            taskLabel = "会话 #\(shortDigest("antigravity|\(sessionID)").prefix(8))"
        } else {
            taskLabel = metadata?.taskName
                ?? "任务 \(shortDigest(sessionID).prefix(8))"
        }

        let nowMS = max(1, UInt64(now.timeIntervalSince1970 * 1_000))
        let expiresMS = nowMS.saturatingAdd(approvalTTLMS)
        let inputDigest = digestHex(serializedToolInput(toolInput))
        let approvalPrefix = isAntigravityPreToolUse ? "apr_agy_" : "apr_"
        let approvalHashLength = isAntigravityPreToolUse ? 20 : 24
        let approvalID = approvalPrefix + digestHex(
            "\(sessionID)|\(turnID)|\(toolName)|\(inputDigest)"
        ).prefix(approvalHashLength)
        let taskDigest = digestHex("task|\(sessionID)|\(turnID)")
        let turnDigest = digestHex("turn|\(turnID)")
        let itemDigest = digestHex("item|\(sessionID)|\(turnID)|\(toolName)|\(inputDigest)")

        let payload = AgentMonitorApprovalHookPayload(
            approvalID: approvalID,
            taskID: "task:\(taskDigest.prefix(24))",
            turnID: "turn:\(turnDigest.prefix(32))",
            itemID: "item:\(itemDigest.prefix(24))",
            kind: kind,
            title: title,
            detail: detail,
            projectLabel: projectLabel,
            taskLabel: taskLabel,
            createdAtMS: nowMS,
            expiresAtMS: expiresMS,
            source: source,
            options: extractedOptions
        )
        return AgentMonitorApprovalWireCodec.validateHookPayload(payload) ? payload : nil
    }

    static func requiresAntigravityPreToolApproval(
        toolName: String,
        toolInput: Any?,
        root: [String: Any]
    ) -> Bool {
        if let args = toolInput as? [String: Any],
           let bypass = args["BypassSandbox"] ?? args["bypassSandbox"] ?? args["bypass_sandbox"] {
            if let flag = bypass as? Bool, flag {
                return true
            }
            if let num = bypass as? NSNumber, num.boolValue {
                return true
            }
            if let text = bypass as? String,
               text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true" {
                return true
            }
        }
        if toolName.lowercased() == "run_command" {
            // Sandboxed run_command calls are auto-approved by Antigravity and must not stall or spam remote approvals.
            return false
        }
        return !extractRequestOptions(root: root, toolInput: toolInput).isEmpty
    }

    static func hookInputAllowedForBridge(_ rawInput: Data) -> Bool {
        makeHookPayload(from: rawInput, now: Date()) != nil
    }

    static func approvalKind(toolName: String, toolInput: Any?) -> AgentMonitorApprovalKind {
        let lowered = toolName.lowercased()
        if lowered == "bash"
            || lowered.contains("shell")
            || lowered.contains("exec")
            || lowered.contains("command") {
            return .command
        }
        if lowered.contains("apply_patch")
            || lowered.contains("edit")
            || lowered.contains("write")
            || lowered.contains("file") {
            return .fileChange
        }
        if lowered.contains("permission") || lowered.contains("approval") {
            return .permissions
        }
        if let object = toolInput as? [String: Any],
           object["command"] != nil || object["cmd"] != nil || object["command_line"] != nil {
            return .command
        }
        return .other
    }

    static func approvalTitle(kind: AgentMonitorApprovalKind, toolName: String) -> String {
        switch kind {
        case .command: return "运行命令"
        case .fileChange: return "修改文件"
        case .permissions: return "请求权限"
        case .other:
            let clean = sanitizeLabel(toolName, maxBytes: 48) ?? "工具"
            return "确认 \(clean)"
        }
    }

    static func approvalDetail(
        kind: AgentMonitorApprovalKind,
        toolName: String,
        toolInput: Any?,
        root: [String: Any] = [:]
    ) -> String {
        let requestSummary = extractSafeRequestSummary(root: root, toolInput: toolInput)
        let baseDetail: String
        switch kind {
        case .command:
            baseDetail = "运行命令请求；命令文本、参数、路径与输出未传输，请在受控端核对。"
        case .fileChange:
            let count = fileChangeTargetCount(toolInput)
            if count > 0 {
                baseDetail = "文件变更请求：\(count) 个目标；路径与正文未传输。"
            } else {
                baseDetail = "文件变更请求；路径与正文未传输。"
            }
        case .permissions:
            baseDetail = "宿主请求额外权限；提示词、参数值与会话内容未传输。"
        case .other:
            let base = "工具：\(sanitizeLabel(toolName, maxBytes: 48) ?? "未知")"
            baseDetail = base + "；参数、路径与工具输出未传输。"
        }
        if let requestSummary, !requestSummary.isEmpty {
            return "\(requestSummary)（\(baseDetail)）"
        }
        return baseDetail
    }

    static func extractSafeRequestSummary(
        root: [String: Any],
        toolInput: Any?
    ) -> String? {
        var candidates: [String] = []
        for key in ["message", "reason", "description", "summary", "tool_summary", "toolSummary"] {
            if let value = root[key] as? String {
                candidates.append(value)
            }
        }
        if let obj = toolInput as? [String: Any] {
            for key in ["toolSummary", "summary", "description", "question", "reason", "message"] {
                if let value = obj[key] as? String {
                    candidates.append(value)
                }
            }
            if let questions = obj["questions"] as? [[String: Any]],
               let firstQ = questions.first?["question"] as? String {
                candidates.append(firstQ)
            }
        }
        for raw in candidates {
            let trimmed = raw
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\t", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                continue
            }
            let lower = trimmed.lowercased()
            // Never transmit raw URLs, credentials, or absolute file paths.
            if lower.contains("://")
                || lower.contains("bearer ")
                || lower.contains("basic ")
                || lower.contains("password")
                || lower.contains("token")
                || trimmed.contains("/Users/")
                || trimmed.contains("/Volumes/")
                || trimmed.contains("/private/") {
                continue
            }
            if let safe = truncateUTF8(trimmed, maxBytes: 240),
               AgentMonitorApprovalWireCodec.isValidApprovalText(safe, maxBytes: 240, allowEmpty: false) {
                return safe
            }
        }
        return nil
    }

    static func extractRequestOptions(
        root: [String: Any],
        toolInput: Any?
    ) -> [AgentMonitorApprovalOption] {
        var rawArrays: [[Any]] = []
        for key in ["options", "choices", "permission_suggestions", "allowed_decisions", "decisions"] {
            if let arr = root[key] as? [Any], !arr.isEmpty {
                rawArrays.append(arr)
            }
        }
        if let obj = toolInput as? [String: Any] {
            for key in ["options", "choices"] {
                if let arr = obj[key] as? [Any], !arr.isEmpty {
                    rawArrays.append(arr)
                }
            }
            if let questions = obj["questions"] as? [[String: Any]],
               let firstOpts = questions.first?["options"] as? [Any],
               !firstOpts.isEmpty {
                rawArrays.append(firstOpts)
            }
        }
        guard let sourceArray = rawArrays.first else {
            return []
        }
        var parsed: [AgentMonitorApprovalOption] = []
        var seenLabels: Set<String> = []
        for (index, entry) in sourceArray.prefix(6).enumerated() {
            var rawLabel: String?
            var explicitDecision: String?
            if let text = entry as? String {
                rawLabel = text
            } else if let dict = entry as? [String: Any] {
                rawLabel = (dict["label"] as? String)
                    ?? (dict["title"] as? String)
                    ?? (dict["text"] as? String)
                    ?? (dict["name"] as? String)
                    ?? (dict["description"] as? String)
                    ?? (dict["type"] as? String)
                explicitDecision = (dict["choice"] as? String)
                    ?? (dict["behavior"] as? String)
                    ?? (dict["decision"] as? String)
                    ?? (dict["action"] as? String)
                    ?? (dict["value"] as? String)
                    ?? (dict["type"] as? String)
            }
            guard let labelCandidate = rawLabel else {
                continue
            }
            let cleaned = labelCandidate
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\t", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty,
                  let truncated = truncateUTF8(cleaned, maxBytes: 72),
                  AgentMonitorApprovalWireCodec.isValidApprovalText(truncated, maxBytes: 72, allowEmpty: false),
                  seenLabels.insert(truncated.lowercased()).inserted else {
                continue
            }
            let choice = AgentMonitorApprovalOptionCodec.inferChoice(
                explicitDecision: explicitDecision,
                label: truncated
            )
            parsed.append(
                AgentMonitorApprovalOption(
                    id: "opt-\(index)",
                    label: truncated,
                    choice: choice
                )
            )
        }
        return parsed
    }

    static func fileChangeTargetCount(_ toolInput: Any?) -> Int {
        var count = 0
        if let patch = toolInput as? String {
            count += patchTargetCount(patch)
        }
        if let object = toolInput as? [String: Any] {
            for key in ["file_path", "path", "target_file", "notebook_path"]
                where object[key] is String {
                count += 1
            }
            if let paths = object["paths"] as? [String] {
                count += paths.count
            }
            if let patch = object["patch"] as? String {
                count += patchTargetCount(patch)
            }
        }
        return min(count, 999)
    }

    private static func patchTargetCount(_ patch: String) -> Int {
        patch.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { total, line in
            let text = String(line)
            let matched = [
                "*** Update File: ",
                "*** Add File: ",
                "*** Delete File: ",
                "*** Move to: ",
            ].contains { text.hasPrefix($0) }
            return total + (matched ? 1 : 0)
        }
    }


    static func projectBasename(from rawCWD: String?) -> String? {
        guard let rawCWD else {
            return nil
        }
        let trimmed = rawCWD.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "/", !trimmed.contains("\0") else {
            return nil
        }
        let last = URL(fileURLWithPath: trimmed).lastPathComponent
        return sanitizeLabel(last, maxBytes: 120)
    }

    static func sanitizeIdentifier(_ raw: String, maxBytes: Int) -> String? {
        let cleaned = raw.unicodeScalars.filter { scalar in
            scalar.properties.isAlphabetic
                || scalar.properties.numericType != nil
                || scalar == "_"
                || scalar == "-"
                || scalar == "."
                || scalar == ":"
        }
        guard !cleaned.isEmpty else {
            return nil
        }
        let value = String(String.UnicodeScalarView(cleaned))
        return truncateUTF8(value, maxBytes: maxBytes)
    }

    static func sanitizeLabel(_ raw: String, maxBytes: Int) -> String? {
        guard let base = AgentMonitorCodexMetadataStore.sanitizeLabel(
            raw,
            maxUTF8Bytes: maxBytes
        ) else {
            return nil
        }
        guard AgentMonitorApprovalWireCodec.isValidLabel(base, maxBytes: maxBytes) else {
            let filtered = base.unicodeScalars.filter { scalar in
                !(scalar == "/" || scalar == "\\" || scalar == ":" || scalar == "<"
                    || scalar == ">" || scalar == "\"" || scalar == "'" || scalar == "`")
            }
            let fallback = String(String.UnicodeScalarView(filtered))
                .split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ")
            guard !fallback.isEmpty,
                  AgentMonitorApprovalWireCodec.isValidLabel(
                      fallback,
                      maxBytes: maxBytes
                  ) else {
                return nil
            }
            return truncateUTF8(fallback, maxBytes: maxBytes)
        }
        return base
    }

    static func truncateUTF8(_ value: String, maxBytes: Int) -> String? {
        guard maxBytes > 0 else {
            return nil
        }
        if value.utf8.count <= maxBytes {
            return value
        }
        let ellipsis = "…"
        let budget = max(0, maxBytes - ellipsis.utf8.count)
        var output = ""
        for character in value {
            guard output.utf8.count + character.utf8.count <= budget else {
                break
            }
            output.append(character)
        }
        output = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !output.isEmpty else {
            return nil
        }
        return output + ellipsis
    }

    static func digestHex(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func shortDigest(_ value: String) -> String {
        String(digestHex(value).prefix(16))
    }

    private static func serializedToolInput(_ toolInput: Any?) -> String {
        guard let toolInput,
              JSONSerialization.isValidJSONObject(toolInput),
              let data = try? JSONSerialization.data(
                  withJSONObject: toolInput,
                  options: [.sortedKeys]
              ) else {
            if let text = toolInput as? String {
                return text
            }
            return ""
        }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

extension UInt64 {
    func saturatingAdd(_ other: UInt64) -> UInt64 {
        let (result, overflow) = addingReportingOverflow(other)
        return overflow ? UInt64.max : result
    }
}
