using System.Text.Json;

namespace OpenUU.AgentMonitor;

public enum AgentMonitorConfirmationKind
{
    EnableRemoteApproval,
    RevokeAuthorization,
    DisableMonitoring
}

public sealed class AgentMonitorConfirmation
{
    public AgentMonitorConfirmationKind Kind { get; init; }
    public string Title { get; init; } = "";
    public string Message { get; init; } = "";
    public string ConfirmLabel { get; init; } = "确认";
    public bool IsDestructive { get; init; }
    public string? DeviceId { get; init; }
    public AgentMonitorAuthorization? Authorization { get; init; }

    public static AgentMonitorConfirmation ForEnableRemoteApproval(string deviceId, string deviceName) => new()
    {
        Kind = AgentMonitorConfirmationKind.EnableRemoteApproval,
        Title = "开启远程审批",
        Message = $"开启后，你可在本机直接向「{deviceName}」发送单次批准/拒绝决定（权限仅跟随当前 OpenUU 信任连接，可随时关闭或撤销）。确定开启？",
        ConfirmLabel = "开启远程审批",
        IsDestructive = false,
        DeviceId = deviceId
    };

    public static AgentMonitorConfirmation ForRevokeAuthorization(AgentMonitorAuthorization auth, string hostName) => new()
    {
        Kind = AgentMonitorConfirmationKind.RevokeAuthorization,
        Title = "撤销设备授权",
        Message = $"确定撤销「{hostName}」的授权（r{auth.Revision}）？撤销后对应投影或远程审批通道会立即失效。",
        ConfirmLabel = "确认撤销",
        IsDestructive = true,
        Authorization = auth
    };

    public static AgentMonitorConfirmation ForDisableMonitoring() => new()
    {
        Kind = AgentMonitorConfirmationKind.DisableMonitoring,
        Title = "关闭 Agent 监控",
        Message = "关闭后将停止 Agent 监控运行时并恢复托盘左键原始行为，可随时从托盘右键重新启用。确定关闭？",
        ConfirmLabel = "关闭监控",
        IsDestructive = true
    };
}

public sealed class AgentMonitorNoteSyncTargetHost
{
    public string HostKey { get; init; } = "";
    public string? HostDeviceId { get; init; }
    public string DisplayName { get; init; } = "";
    public bool IsConnected { get; init; }
    public string Id => !string.IsNullOrEmpty(HostDeviceId) ? HostDeviceId! : HostKey;
}

public sealed class AgentMonitorNoteDraft
{
    public string? EditingNoteId { get; set; }
    public AgentMonitorNoteScope Scope { get; set; } = AgentMonitorNoteScope.General;
    public string HostKey { get; set; } = "";
    public string? HostDeviceId { get; set; }
    public string HostDisplayName { get; set; } = "";
    public bool RequiresHostSelection { get; set; }
    public AgentMonitorSource? Source { get; set; }
    public string ProjectName { get; set; } = "";
    public string SessionName { get; set; } = "";
    public string? TaskId { get; set; }
    public string Title { get; set; } = "";
    public string Content { get; set; } = "";
}

public sealed class AgentMonitorAgentSummary
{
    public string HostKey { get; init; } = "";
    public AgentMonitorSource Source { get; init; }
    public string DisplayName => Source.DisplayName();
    public int TaskCount { get; init; }
    public int PendingCount { get; init; }
    public int RunningCount { get; init; }
    public int UnseenEndedCount { get; init; }
    public DateTimeOffset? LatestActivityAt { get; init; }
    public AgentMonitorRunningApp? RunningApp { get; init; }
}

public sealed class AgentMonitorHostSummary
{
    public string HostKey { get; init; } = "";
    public string? HostDeviceId { get; init; }
    public string DisplayName { get; init; } = "";
    public bool IsAuthorized { get; init; }
    public bool IsConnected { get; init; }
    public List<AgentMonitorAgentSummary> Agents { get; init; } = new();
    public int PendingCount => Agents.Sum(a => a.PendingCount);
    public int RunningCount => Agents.Sum(a => a.RunningCount);
    public int UnseenEndedCount => Agents.Sum(a => a.UnseenEndedCount);
}

/// <summary>
/// Central UI state model for Windows Agent Monitor, keeping feature parity with macOS
/// <c>AgentMonitorPanelModel</c>: multi-turn accumulation with superseded-turn auto-closing,
/// 3-level hierarchy drill-down, agent priority sorting, optional cascading notepad associations,
/// controlled-host sync selection, and lock-screen privacy protection.
/// </summary>
public sealed class AgentMonitorPanelModel
{
    public event Action? StateChanged;
    public event Action<List<AgentMonitorSystemNotificationEvent>>? SystemNotificationEvents;

    public Func<AgentMonitorNoteSyncEnvelope, string, string?, bool>? OnNoteSyncRequested { get; set; }
    public Func<AgentMonitorAuthorization, AgentMonitorRuntimeActionResult>? RevokeAuthorizationHandler { get; set; }
    public Func<AgentMonitorPendingSubscription, AgentMonitorRuntimeActionResult>? ApprovePendingSubscriptionHandler { get; set; }
    public Func<AgentMonitorPendingSubscription, AgentMonitorRuntimeActionResult>? RejectPendingSubscriptionHandler { get; set; }
    public Func<AgentMonitorPendingApprovalGrant, AgentMonitorRuntimeActionResult>? ApproveApprovalGrantHandler { get; set; }
    public Func<AgentMonitorPendingApprovalGrant, AgentMonitorRuntimeActionResult>? RejectApprovalGrantHandler { get; set; }
    public Func<ulong, AgentMonitorRuntimeActionResult>? RequestObserverApprovalGrantHandler { get; set; }
    public Func<AgentMonitorApprovalDecisionPayload, AgentMonitorRuntimeActionResult>? SendApprovalDecisionHandler { get; set; }
    public Action<IReadOnlyCollection<string>>? OnRemoteApprovalAuthorizedDeviceIdsChanged { get; set; }
    public Func<string, ushort, string, string, AgentMonitorRuntimeActionResult>? ConnectObserverHandler { get; set; }
    public Func<AgentMonitorRuntimeActionResult>? DisconnectObserverHandler { get; set; }
    public Func<AgentMonitorRuntimeActionResult>? RefreshRuntimeHandler { get; set; }
    public Func<string, string?, AgentMonitorRuntimeActionResult>? OpenRemoteDesktopHandler { get; set; }
    public Func<string, string?, AgentMonitorSource, string, string, AgentMonitorRuntimeActionResult>? OpenRemoteAppHandler { get; set; }
    public Func<AgentMonitorSource, AgentMonitorRuntimeActionResult>? InstallHookHandler { get; set; }
    public Func<AgentMonitorSource, AgentMonitorRuntimeActionResult>? UninstallHookHandler { get; set; }
    public Action<bool>? OnLeftClickPreferenceChanged { get; set; }
    public Action<bool>? OnGlobalHotkeyPreferenceChanged { get; set; }
    public Action<bool, bool>? OnTitlePreferencesChanged { get; set; }
    public Action? OnDisableMonitoringRequested { get; set; }

    public DateTimeOffset ReferenceTime { get; private set; } = DateTimeOffset.UtcNow;
    public string StreamId { get; private set; } = "";
    public ulong Watermark { get; private set; }
    public List<AgentMonitorTask> Tasks { get; private set; } = new();
    public List<AgentMonitorSourceHealth> Sources { get; private set; } = BuildDefaultSources(DateTimeOffset.UtcNow);
    public List<AgentMonitorAuthorization> Authorizations { get; private set; } = new();

    public AgentMonitorRuntimeStatus? HostRuntimeStatus { get; private set; }
    public AgentMonitorRuntimeStatus? ObserverRuntimeStatus { get; private set; }
    public AgentMonitorPendingSubscription? PendingHostSubscription { get; private set; }
    public AgentMonitorPendingApprovalGrant? PendingApprovalGrant { get; private set; }
    public List<AgentMonitorApprovalItem> ApprovalItems { get; private set; } = new();
    public HashSet<string> RemoteApprovalAuthorizedDeviceIds { get; } = new(StringComparer.Ordinal);
    public AgentMonitorConfirmation? PendingConfirmation { get; private set; }

    public AgentMonitorPanelSection SelectedSection { get; set; } = AgentMonitorPanelSection.Tasks;
    public AgentMonitorTaskGroup SelectedGroup { get; set; } = AgentMonitorTaskGroup.All;
    public string? SelectedHostKey { get; private set; }
    public AgentMonitorSource? SelectedAgentSource { get; private set; }
    public string? SelectedTaskId { get; private set; }
    public string SearchText { get; set; } = "";
    public bool UnreadOnly { get; set; }
    public AgentMonitorSource? SourceFilter { get; set; }

    public bool IsAllMuted { get; private set; }
    public bool IsScreenLocked { get; private set; }
    public bool IsSettingsOverlayOpen { get; set; }

    public bool LeftClickOpensMenuPreference { get; set; }
    public bool AllowToolDisplayTitlesPreference { get; set; } = true;
    public bool HideSessionTitlesPreference { get; set; }
    public bool EnableGlobalHotkeyPreference { get; set; } = true;

    public string ObserverTargetInput { get; set; } = "";
    public string ObserverPortInput { get; set; } = "39481";
    public string ObserverPinInput { get; set; } = "";
    public string LastConnectionFeedback { get; private set; } = "";
    public string LastHookFeedback { get; private set; } = "";

    // Notepad state
    public List<AgentMonitorNote> Notes { get; private set; } = new();
    public AgentMonitorNoteFilter NoteFilter { get; set; } = AgentMonitorNoteFilter.All;
    public AgentMonitorNoteScope? NoteScopeFilter { get; set; }
    public AgentMonitorSource? NoteSourceFilter { get; set; }
    public string NoteSearchText { get; set; } = "";
    public AgentMonitorNoteDraft? NoteDraft { get; private set; }

    private string? _noteStoragePath;
    private string? _customConfigDir;
    private readonly HashSet<string> _unreadTaskIds = new(StringComparer.Ordinal);
    private readonly HashSet<string> _mutedTaskIds = new(StringComparer.Ordinal);
    private readonly HashSet<string> _viewedEndedKeys = new(StringComparer.Ordinal);
    private readonly HashSet<string> _emittedNotificationKeys = new(StringComparer.Ordinal);
    private readonly Dictionary<string, string> _hostDisplayAliases = new(StringComparer.Ordinal);
    private readonly HashSet<string> _connectedRemoteDeviceIds = new(StringComparer.Ordinal);
    private readonly Dictionary<string, Dictionary<AgentMonitorSource, AgentMonitorRunningApp>> _runningAppsByHostSource = new(StringComparer.Ordinal);
    private bool _hasEstablishedInitialBaseline;

    public int OnlineDeviceCount
    {
        get
        {
            int c = ControlledHostSummaries.Count(h => h.IsConnected || h.IsAuthorized);
            if (c > 0) return c;
            return ObserverRuntimeStatus?.Connected == true ? 1 : 0;
        }
    }

    public int ActionableCount
    {
        get
        {
            var waitingTaskIds = new HashSet<string>(
                Tasks
                    .Where(t => t.Resolution == AgentMonitorTaskResolution.Active && t.Phase.IsWaitingForAction())
                    .Select(t => t.Id),
                StringComparer.Ordinal
            );
            int extraApprovals = ApprovalItems.Count(item =>
                item.CanSubmitDecision(ReferenceTime) &&
                (string.IsNullOrEmpty(item.Request.TaskId) || !waitingTaskIds.Contains(item.Request.TaskId))
            );
            return waitingTaskIds.Count + extraApprovals;
        }
    }

    public int UnreadCount => _unreadTaskIds.Count(id => Tasks.Any(t => t.Id == id && t.Resolution == AgentMonitorTaskResolution.Active));
    public int ActiveNoteCount => Notes.Count(n => !n.IsCompleted);
    public bool CanDismissPanel => !IsSettingsOverlayOpen && PendingConfirmation == null;

    public AgentMonitorAuthorization? ActiveApprovalGrant =>
        Authorizations.FirstOrDefault(a =>
            a.IsObserverRole &&
            string.Equals(a.Purpose, "native_action", StringComparison.OrdinalIgnoreCase) &&
            a.IsActive(ReferenceTime));

    public bool HasActiveApprovalGrant =>
        ObserverRuntimeStatus?.ApprovalAuthorized == true || ActiveApprovalGrant != null;

    public bool CanRequestObserverApprovalGrant =>
        ObserverRuntimeStatus is { Connected: true, LogicalOpen: true, Authorized: true } obs &&
        !obs.ApprovalAuthorized &&
        ((obs.NegotiatedFeatures ?? 0) & (1 << 7)) != 0;

    public bool PendingApprovalGrantIsActive =>
        PendingApprovalGrant is { Pending: true } p && !p.IsExpired(ReferenceTime);

    public List<AgentMonitorApprovalItem> PendingApprovalItems =>
        ApprovalItems
            .Where(i => i.CanSubmitDecision(ReferenceTime))
            .OrderByDescending(i => i.ReceivedAt)
            .ToList();

    public AgentMonitorTask? SelectedTask =>
        SelectedTaskId is null ? null : Tasks.FirstOrDefault(t => t.Id == SelectedTaskId);

    public void NotifyChanged() => StateChanged?.Invoke();

    public void Tick(DateTimeOffset? now = null)
    {
        ReferenceTime = now ?? DateTimeOffset.UtcNow;
        NotifyChanged();
    }

    public void SetScreenLocked(bool locked)
    {
        if (IsScreenLocked == locked) return;
        IsScreenLocked = locked;
        NotifyChanged();
    }

    public void ToggleAllMuted()
    {
        IsAllMuted = !IsAllMuted;
        NotifyChanged();
    }

    public bool IsTaskUnread(string taskId) => _unreadTaskIds.Contains(taskId);
    public bool IsTaskMuted(string taskId) => _mutedTaskIds.Contains(taskId);

    public void ToggleTaskMuted(string taskId)
    {
        if (!_mutedTaskIds.Add(taskId))
            _mutedTaskIds.Remove(taskId);
        NotifyChanged();
    }

    public void MarkTaskRead(string taskId)
    {
        if (_unreadTaskIds.Remove(taskId))
            NotifyChanged();
    }

    public void MarkAllTasksRead()
    {
        if (_unreadTaskIds.Count == 0) return;
        _unreadTaskIds.Clear();
        NotifyChanged();
    }

    public void RegisterHostDisplayAlias(string deviceId, string alias)
    {
        string id = (deviceId ?? "").Trim();
        string clean = (alias ?? "").Trim();
        if (string.IsNullOrEmpty(id) || string.IsNullOrEmpty(clean)) return;
        if (_hostDisplayAliases.TryGetValue(id, out var existing) && existing == clean) return;
        _hostDisplayAliases[id] = clean;
        NotifyChanged();
    }

    public string DisplayHostName(string hostAlias)
    {
        var auth = Authorizations.FirstOrDefault(a => a.HostAlias == hostAlias && !string.IsNullOrEmpty(a.HostDeviceId));
        if (auth?.HostDeviceId is { } devId && _hostDisplayAliases.TryGetValue(devId, out var mapped))
            return mapped;
        foreach (var id in _connectedRemoteDeviceIds)
        {
            if (AgentMonitorRuntimeAlias.Host(id) == hostAlias && _hostDisplayAliases.TryGetValue(id, out var alias))
                return alias;
        }
        if (_hostDisplayAliases.TryGetValue(hostAlias, out var direct))
            return direct;
        return hostAlias;
    }

    public void SetConnectedRemoteDeviceIds(IEnumerable<string> deviceIds)
    {
        var next = new HashSet<string>(
            deviceIds.Select(d => (d ?? "").Trim()).Where(d => !string.IsNullOrEmpty(d)),
            StringComparer.Ordinal
        );
        if (_connectedRemoteDeviceIds.SetEquals(next)) return;
        _connectedRemoteDeviceIds.Clear();
        foreach (var id in next) _connectedRemoteDeviceIds.Add(id);
        ReconcileNavigation();
        NotifyChanged();
    }

    public void UpdateRunningApps(string deviceId, IEnumerable<AgentMonitorRunningApp> apps)
    {
        string id = (deviceId ?? "").Trim();
        if (string.IsNullOrEmpty(id)) return;
        string hostKey = AgentMonitorRuntimeAlias.Host(id);
        var mapped = AgentMonitorRunningAppClassifier.MapStartedApps(apps);
        if (mapped.Count == 0)
            _runningAppsByHostSource.Remove(hostKey);
        else
            _runningAppsByHostSource[hostKey] = mapped;
        NotifyChanged();
    }

    public void ClearRunningApps(string deviceId)
    {
        string id = (deviceId ?? "").Trim();
        if (string.IsNullOrEmpty(id)) return;
        if (_runningAppsByHostSource.Remove(AgentMonitorRuntimeAlias.Host(id)))
            NotifyChanged();
    }

    public AgentMonitorRunningApp? GetRunningApp(AgentMonitorSource source, string? preferredHostKey = null)
    {
        if (!string.IsNullOrEmpty(preferredHostKey) &&
            _runningAppsByHostSource.TryGetValue(preferredHostKey, out var hostMap) &&
            hostMap.TryGetValue(source, out var direct))
            return direct;

        foreach (var map in _runningAppsByHostSource.Values)
        {
            if (map.TryGetValue(source, out var found)) return found;
        }
        return null;
    }

    public void UpdateRuntimeStatus(
        AgentMonitorRuntimeStatus? hostStatus,
        AgentMonitorRuntimeStatus? observerStatus,
        AgentMonitorPendingSubscription? pendingSub,
        List<AgentMonitorAuthorization> authorizations,
        AgentMonitorPendingApprovalGrant? pendingApprovalGrant = null
    )
    {
        HostRuntimeStatus = hostStatus;
        ObserverRuntimeStatus = observerStatus;
        PendingHostSubscription = pendingSub;
        PendingApprovalGrant = pendingApprovalGrant;
        Authorizations = authorizations;
        NotifyChanged();
    }

    // MARK: - Guarded Confirmation Modal

    public void RequestConfirmation(AgentMonitorConfirmation confirmation)
    {
        PendingConfirmation = confirmation;
        NotifyChanged();
    }

    public void CancelConfirmation()
    {
        if (PendingConfirmation == null) return;
        PendingConfirmation = null;
        NotifyChanged();
    }

    public void ConfirmPendingAction()
    {
        var pending = PendingConfirmation;
        if (pending == null) return;
        PendingConfirmation = null;

        switch (pending.Kind)
        {
            case AgentMonitorConfirmationKind.EnableRemoteApproval:
                if (!string.IsNullOrWhiteSpace(pending.DeviceId))
                    SetRemoteApprovalEnabled(pending.DeviceId!, true);
                break;
            case AgentMonitorConfirmationKind.RevokeAuthorization:
                if (pending.Authorization != null)
                {
                    var res = RevokeAuthorizationHandler?.Invoke(pending.Authorization);
                    if (res != null && !string.IsNullOrEmpty(res.Message))
                        LastConnectionFeedback = res.Message;
                }
                break;
            case AgentMonitorConfirmationKind.DisableMonitoring:
                IsSettingsOverlayOpen = false;
                OnDisableMonitoringRequested?.Invoke();
                break;
        }
        NotifyChanged();
    }

    // MARK: - Remote Approval State & Wire Handlers

    public void LoadRemoteApprovalAuthorizedDeviceIds(IEnumerable<string>? deviceIds)
    {
        RemoteApprovalAuthorizedDeviceIds.Clear();
        if (deviceIds != null)
        {
            foreach (var raw in deviceIds)
            {
                string id = (raw ?? "").Trim();
                if (!string.IsNullOrEmpty(id))
                    RemoteApprovalAuthorizedDeviceIds.Add(id);
            }
        }
    }

    public bool IsRemoteApprovalEnabled(string? deviceId)
    {
        string id = (deviceId ?? "").Trim();
        return !string.IsNullOrEmpty(id) && RemoteApprovalAuthorizedDeviceIds.Contains(id);
    }

    public void SetRemoteApprovalEnabled(string deviceId, bool enabled)
    {
        string id = (deviceId ?? "").Trim();
        if (string.IsNullOrEmpty(id)) return;

        bool changed = enabled
            ? RemoteApprovalAuthorizedDeviceIds.Add(id)
            : RemoteApprovalAuthorizedDeviceIds.Remove(id);

        if (changed)
            OnRemoteApprovalAuthorizedDeviceIdsChanged?.Invoke(RemoteApprovalAuthorizedDeviceIds.ToList());

        if (enabled)
        {
            if (CanRequestObserverApprovalGrant &&
                string.Equals(ObserverRuntimeStatus?.PeerDeviceId?.Trim(), id, StringComparison.Ordinal))
            {
                var res = RequestObserverApprovalGrantHandler?.Invoke(12UL * 3_600_000UL);
                if (res != null && !string.IsNullOrEmpty(res.Message))
                    LastConnectionFeedback = res.Message;
            }
        }
        else
        {
            var activeGrant = Authorizations.FirstOrDefault(a =>
                a.IsObserverRole &&
                string.Equals(a.Purpose, "native_action", StringComparison.OrdinalIgnoreCase) &&
                a.IsActive(ReferenceTime) &&
                string.Equals(a.HostDeviceId, id, StringComparison.Ordinal));
            if (activeGrant != null)
            {
                var res = RevokeAuthorizationHandler?.Invoke(activeGrant);
                if (res != null && !string.IsNullOrEmpty(res.Message))
                    LastConnectionFeedback = res.Message;
            }
        }
        NotifyChanged();
    }

    public List<AgentMonitorApprovalItem> ApprovalItemsForTask(AgentMonitorTask task)
    {
        return ApprovalItems
            .Where(item =>
            {
                if (!string.IsNullOrEmpty(item.Request.TaskId) && item.Request.TaskId == task.Id)
                    return true;
                if (!string.IsNullOrEmpty(item.HostKey) && item.HostKey != task.HostAlias)
                    return false;
                if (!string.IsNullOrEmpty(item.Request.TaskLabel) &&
                    string.Equals(item.Request.TaskLabel, task.DisplayTaskName, StringComparison.OrdinalIgnoreCase))
                    return true;
                return false;
            })
            .OrderByDescending(i => i.CanSubmitDecision(ReferenceTime))
            .ThenByDescending(i => i.ReceivedAt)
            .ToList();
    }

    public void ApplyApprovalRequest(AgentMonitorApprovalRequest request, string hostKey, string? hostDeviceId)
    {
        var now = DateTimeOffset.UtcNow;
        ReferenceTime = now;

        int idx = ApprovalItems.FindIndex(i => i.Request.ApprovalId == request.ApprovalId);
        bool isNew = idx < 0;
        if (idx >= 0)
        {
            var existing = ApprovalItems[idx];
            if (request.Revision > existing.Request.Revision)
            {
                ApprovalItems[idx] = new AgentMonitorApprovalItem
                {
                    Request = request,
                    HostKey = hostKey,
                    HostDeviceId = hostDeviceId,
                    State = AgentMonitorApprovalItemState.Pending,
                    ReceivedAt = now
                };
            }
        }
        else
        {
            ApprovalItems.Insert(0, new AgentMonitorApprovalItem
            {
                Request = request,
                HostKey = hostKey,
                HostDeviceId = hostDeviceId,
                State = AgentMonitorApprovalItemState.Pending,
                ReceivedAt = now
            });
            if (ApprovalItems.Count > 64)
                ApprovalItems.RemoveRange(64, ApprovalItems.Count - 64);
        }

        if (!string.IsNullOrEmpty(request.TaskId))
            _unreadTaskIds.Add(request.TaskId);

        NotifyChanged();

        if (isNew && !IsAllMuted && !request.IsExpired(now))
        {
            var matchedTask = !string.IsNullOrEmpty(request.TaskId)
                ? Tasks.FirstOrDefault(t => t.Id == request.TaskId)
                : null;
            if (matchedTask != null && _mutedTaskIds.Contains(matchedTask.Id))
                return;

            string dedupeKey = $"approval:{request.ApprovalId}:r{request.Revision}";
            if (_emittedNotificationKeys.Add(dedupeKey))
            {
                if (_emittedNotificationKeys.Count > 512) _emittedNotificationKeys.Clear();
                string hostName = DisplayHostName(hostKey);
                string proj = request.ProjectLabel ?? matchedTask?.DisplayProjectName ?? "远端会话";
                string detail = CleanedWaitingDetailSummary(request.ParsedDetail.Content)
                    ?? CleanedWaitingDetailSummary(request.Title)
                    ?? "收到一条远程审批请求，点击查看并处理。";
                if (detail.Length > 100) detail = detail[..99] + "…";

                var ev = new AgentMonitorSystemNotificationEvent
                {
                    DedupeKey = dedupeKey,
                    TaskId = !string.IsNullOrEmpty(request.TaskId) ? request.TaskId : request.ApprovalId,
                    Source = matchedTask?.Source ?? AgentMonitorSource.Codex,
                    HostKey = hostKey,
                    Title = $"{(matchedTask?.Source.DisplayName() ?? "Agent")} · 请求审批 ({request.Kind.DisplayName()})",
                    Subtitle = $"{hostName} · {proj}",
                    Body = detail
                };
                SystemNotificationEvents?.Invoke(new List<AgentMonitorSystemNotificationEvent> { ev });
            }
        }
    }

    public void ApplyApprovalResult(AgentMonitorApprovalResult result)
    {
        ReferenceTime = DateTimeOffset.UtcNow;
        var item = ApprovalItems.FirstOrDefault(i => i.Request.ApprovalId == result.ApprovalId);
        if (item == null) return;
        item.Result = result;
        item.State = result.Status == AgentMonitorApprovalDecisionStatus.Withdrawn
            ? AgentMonitorApprovalItemState.Withdrawn
            : AgentMonitorApprovalItemState.Resolved;
        item.FailureMessage = null;
        NotifyChanged();
    }

    public void ApplyApprovalWithdraw(string approvalId, int revision, string reasonCode)
    {
        ReferenceTime = DateTimeOffset.UtcNow;
        var item = ApprovalItems.FirstOrDefault(i => i.Request.ApprovalId == approvalId);
        if (item == null) return;
        if (revision > 0 && revision < item.Request.Revision) return;
        item.State = AgentMonitorApprovalItemState.Withdrawn;
        item.WithdrawReason = string.IsNullOrWhiteSpace(reasonCode) ? "withdrawn" : reasonCode;
        item.FailureMessage = null;
        NotifyChanged();
    }

    public AgentMonitorRuntimeActionResult SubmitApprovalDecision(string approvalId, AgentMonitorApprovalChoice choice)
    {
        var item = ApprovalItems.FirstOrDefault(i => i.Request.ApprovalId == approvalId);
        if (item == null)
            return AgentMonitorRuntimeActionResult.Fail("未找到对应的审批请求。");
        if (!item.CanSubmitDecision(ReferenceTime))
            return AgentMonitorRuntimeActionResult.Fail("该审批请求已过期或已处理。");

        item.State = AgentMonitorApprovalItemState.Submitting;
        item.SubmittedChoice = choice;
        item.FailureMessage = null;
        NotifyChanged();

        var payload = AgentMonitorApprovalDecisionPayload.Create(
            item.Request.ApprovalId,
            item.Request.Revision,
            choice
        );
        var res = SendApprovalDecisionHandler?.Invoke(payload)
            ?? AgentMonitorRuntimeActionResult.Fail("审批发送通道未就绪。");
        if (!res.Succeeded)
        {
            item.State = AgentMonitorApprovalItemState.Failed;
            item.FailureMessage = res.Message;
        }
        NotifyChanged();
        return res;
    }

    public string? CleanedWaitingDetailSummary(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        string stripped = AgentMonitorApprovalOptionCodec.ParseDetail(raw).Content;
        string text = stripped
            .Replace("\r\n", " ")
            .Replace('\n', ' ')
            .Replace('\t', ' ')
            .Trim();
        if (string.IsNullOrEmpty(text)) return null;

        foreach (string sep in new[] { " · ", " - " })
        {
            int idx = text.IndexOf(sep, StringComparison.Ordinal);
            if (idx > 0)
            {
                string head = text[..idx].ToLowerInvariant();
                if (head.Contains("read-only") || head.Contains("sqlite") || head.Contains("jsonl"))
                {
                    string tail = text[(idx + sep.Length)..].Trim();
                    if (!string.IsNullOrEmpty(tail)) text = tail;
                }
            }
        }

        string lower = text.ToLowerInvariant();
        if (lower is "sqlite metadata (read-only)"
            or "jsonl metadata (read-only)"
            or "json metadata (read-only)"
            or "read-only"
            or "hook projection"
            or "等待审批"
            or "等待批准"
            or "等待回复"
            or "waiting approval"
            or "waiting input")
            return null;

        return text;
    }

    public void SetConnectionFeedback(string message)
    {
        LastConnectionFeedback = message;
        NotifyChanged();
    }

    public void SetHookFeedback(string message)
    {
        LastHookFeedback = message;
        NotifyChanged();
    }

    // MARK: - Projection Ingestion & Multi-Turn Reconciliation

    public void ApplySnapshot(AgentMonitorProjectionWireDecoder.DecodedSnapshot snapshot, DateTimeOffset? now = null)
    {
        var ts = now ?? DateTimeOffset.UtcNow;
        ReferenceTime = ts;
        StreamId = snapshot.StreamId;
        Watermark = snapshot.Watermark;

        var prevById = Tasks.ToDictionary(t => t.Id, StringComparer.Ordinal);
        var prevBySession = new Dictionary<string, AgentMonitorTask>(StringComparer.Ordinal);
        foreach (var prev in Tasks)
        {
            string sKey = SessionKey(prev);
            if (!prevBySession.TryGetValue(sKey, out var ex) || prev.UpdatedAt >= ex.UpdatedAt)
                prevBySession[sKey] = prev;
        }

        var notifications = new List<AgentMonitorSystemNotificationEvent>();
        var nextTasks = new List<AgentMonitorTask>(snapshot.Tasks.Count);

        foreach (var incoming in snapshot.Tasks)
        {
            AgentMonitorTask? prev = prevById.TryGetValue(incoming.Id, out var byId)
                ? byId
                : (prevBySession.TryGetValue(SessionKey(incoming), out var bySess) ? bySess : null);

            if (prev != null)
            {
                MergeObservedTurns(prev, incoming);
                if (prev.Phase != incoming.Phase)
                {
                    _unreadTaskIds.Add(incoming.Id);
                    if (_hasEstablishedInitialBaseline)
                        MaybeCollectNotification(prev, incoming, notifications);
                }
            }
            else
            {
                incoming.Turns = ReconcileSupersededTurns(incoming.Turns, incoming.Phase, incoming.UpdatedAt);
                if (_hasEstablishedInitialBaseline && incoming.Phase.IsWaitingForAction())
                {
                    _unreadTaskIds.Add(incoming.Id);
                    MaybeCollectNotification(null, incoming, notifications);
                }
            }
            nextTasks.Add(incoming);
        }

        Tasks = nextTasks;
        Sources = NormalizeSources(snapshot.Sources, snapshot.GeneratedAt);
        _hasEstablishedInitialBaseline = true;
        ReconcileNavigation();
        NotifyChanged();

        if (notifications.Count > 0 && !IsAllMuted)
            SystemNotificationEvents?.Invoke(notifications);
    }

    public void ApplyDelta(AgentMonitorProjectionWireDecoder.DecodedDelta delta, DateTimeOffset? now = null)
    {
        var ts = now ?? DateTimeOffset.UtcNow;
        ReferenceTime = ts;
        if (delta.Watermark > Watermark) Watermark = delta.Watermark;
        if (delta.Sources.Count > 0)
            Sources = NormalizeSources(delta.Sources, delta.ObservedAt);

        var byId = Tasks.ToDictionary(t => t.Id, StringComparer.Ordinal);
        var notifications = new List<AgentMonitorSystemNotificationEvent>();

        foreach (var incoming in delta.Upserted)
        {
            if (byId.TryGetValue(incoming.Id, out var prev))
            {
                MergeObservedTurns(prev, incoming);
                if (prev.Phase != incoming.Phase)
                {
                    _unreadTaskIds.Add(incoming.Id);
                    if (_hasEstablishedInitialBaseline)
                        MaybeCollectNotification(prev, incoming, notifications);
                }
            }
            else
            {
                incoming.Turns = ReconcileSupersededTurns(incoming.Turns, incoming.Phase, incoming.UpdatedAt);
                if (_hasEstablishedInitialBaseline && incoming.Phase.IsWaitingForAction())
                {
                    _unreadTaskIds.Add(incoming.Id);
                    MaybeCollectNotification(null, incoming, notifications);
                }
            }
            byId[incoming.Id] = incoming;
        }

        foreach (var resolvedId in delta.ResolvedTaskIds)
        {
            if (byId.TryGetValue(resolvedId, out var t))
            {
                t.Resolution = AgentMonitorTaskResolution.Resolved;
                t.Actionable = false;
                t.Turns = ReconcileSupersededTurns(t.Turns, AgentMonitorPhase.Completed, ts);
            }
        }

        Tasks = byId.Values.ToList();
        _hasEstablishedInitialBaseline = true;
        ReconcileNavigation();
        NotifyChanged();

        if (notifications.Count > 0 && !IsAllMuted)
            SystemNotificationEvents?.Invoke(notifications);
    }

    private void MaybeCollectNotification(
        AgentMonitorTask? prev,
        AgentMonitorTask current,
        List<AgentMonitorSystemNotificationEvent> output
    )
    {
        if (_mutedTaskIds.Contains(current.Id)) return;

        bool isWaiting = current.Phase.IsWaitingForAction() && prev?.Phase != current.Phase;
        bool isCompleted = current.Phase == AgentMonitorPhase.Completed && prev != null && prev.Phase.IsInProgressForCompletion();
        if (!isWaiting && !isCompleted) return;

        string kind = isWaiting ? current.Phase.ToString() : "completed";
        string dedupeKey = $"{current.Id}:{kind}:{current.UpdatedAt.ToUnixTimeSeconds() / 5}";
        if (!_emittedNotificationKeys.Add(dedupeKey)) return;
        if (_emittedNotificationKeys.Count > 512) _emittedNotificationKeys.Clear();

        string hostName = DisplayHostName(current.HostAlias);
        string title = isWaiting
            ? $"{current.Source.DisplayName()} · {current.Phase.DisplayName()}"
            : $"{current.Source.DisplayName()} · 任务已完成";
        string subtitle = $"{hostName} · {current.DisplayProjectName}";
        string body = isWaiting
            ? $"「{current.DisplayTaskName}」正在{current.Phase.DisplayName()}，点击查看详情。"
            : $"「{current.DisplayTaskName}」已完成本轮执行。";

        output.Add(new AgentMonitorSystemNotificationEvent
        {
            DedupeKey = dedupeKey,
            TaskId = current.Id,
            Source = current.Source,
            HostKey = current.HostAlias,
            Title = title,
            Subtitle = subtitle,
            Body = body
        });
    }

    public List<AgentMonitorTurn> SessionTurns(AgentMonitorTask task)
    {
        var related = Tasks.Where(t =>
            t.HostAlias == task.HostAlias &&
            t.Source == task.Source &&
            t.SessionAlias == task.SessionAlias
        ).ToList();
        if (related.Count == 0) related.Add(task);

        var byId = new Dictionary<string, AgentMonitorTurn>(StringComparer.Ordinal);
        foreach (var item in related)
        {
            foreach (var turn in item.Turns)
            {
                if (byId.TryGetValue(turn.Id, out var existing))
                {
                    var waitReason = turn.Phase.IsWaitingForAction()
                        ? (turn.WaitReason ?? existing.WaitReason)
                        : turn.WaitReason;
                    byId[turn.Id] = new AgentMonitorTurn
                    {
                        Id = turn.Id,
                        Number = Math.Max(existing.Number, turn.Number),
                        Phase = turn.Phase,
                        WaitReason = waitReason,
                        StartedAt = existing.StartedAt < turn.StartedAt ? existing.StartedAt : turn.StartedAt,
                        EndedAt = turn.EndedAt ?? existing.EndedAt,
                        Confidence = turn.Confidence
                    };
                }
                else
                {
                    byId[turn.Id] = turn;
                }
            }
        }

        var latest = related.OrderByDescending(t => t.UpdatedAt).First();
        return ReconcileSupersededTurns(byId.Values.ToList(), latest.Phase, latest.UpdatedAt);
    }

    private static void MergeObservedTurns(AgentMonitorTask previous, AgentMonitorTask current)
    {
        var merged = new List<AgentMonitorTurn>(previous.Turns);
        foreach (var incomingTurn in current.Turns)
        {
            int idx = merged.FindIndex(t => t.Id == incomingTurn.Id);
            if (idx >= 0)
            {
                var ex = merged[idx];
                merged[idx] = new AgentMonitorTurn
                {
                    Id = incomingTurn.Id,
                    Number = Math.Max(ex.Number, incomingTurn.Number),
                    Phase = incomingTurn.Phase,
                    WaitReason = incomingTurn.WaitReason,
                    StartedAt = ex.StartedAt < incomingTurn.StartedAt ? ex.StartedAt : incomingTurn.StartedAt,
                    EndedAt = incomingTurn.EndedAt ?? ex.EndedAt,
                    Confidence = incomingTurn.Confidence
                };
            }
            else
            {
                int maxNum = merged.Count == 0 ? 0 : merged.Max(t => t.Number);
                merged.Add(new AgentMonitorTurn
                {
                    Id = incomingTurn.Id,
                    Number = Math.Max(incomingTurn.Number, maxNum + 1),
                    Phase = incomingTurn.Phase,
                    WaitReason = incomingTurn.WaitReason,
                    StartedAt = incomingTurn.StartedAt,
                    EndedAt = incomingTurn.EndedAt,
                    Confidence = incomingTurn.Confidence
                });
            }
        }
        merged = ReconcileSupersededTurns(merged, current.Phase, current.UpdatedAt);
        if (merged.Count > 64)
            merged = merged.Skip(merged.Count - 64).ToList();
        current.Turns = merged;
    }

    public static List<AgentMonitorTurn> ReconcileSupersededTurns(
        List<AgentMonitorTurn> turns,
        AgentMonitorPhase currentTaskPhase,
        DateTimeOffset currentTaskUpdatedAt
    )
    {
        var sorted = turns
            .OrderBy(t => t.Number)
            .ThenBy(t => t.StartedAt)
            .ThenBy(t => t.Id, StringComparer.Ordinal)
            .ToList();
        if (sorted.Count == 0) return sorted;

        for (int i = 0; i < sorted.Count; i++)
        {
            var turn = sorted[i];
            if (i + 1 < sorted.Count)
            {
                var nextTurn = sorted[i + 1];
                if (turn.Phase.IsInProgressForCompletion() || turn.EndedAt is null)
                {
                    var closedPhase = turn.Phase.IsInProgressForCompletion()
                        ? AgentMonitorPhase.Completed
                        : turn.Phase;
                    var endAt = turn.EndedAt ?? (nextTurn.StartedAt > turn.StartedAt ? nextTurn.StartedAt : turn.StartedAt);
                    sorted[i] = new AgentMonitorTurn
                    {
                        Id = turn.Id,
                        Number = turn.Number,
                        Phase = closedPhase,
                        WaitReason = closedPhase.IsWaitingForAction() ? turn.WaitReason : null,
                        StartedAt = turn.StartedAt,
                        EndedAt = endAt,
                        Confidence = turn.Confidence
                    };
                }
            }
            else
            {
                bool terminal = currentTaskPhase is AgentMonitorPhase.Completed
                    or AgentMonitorPhase.Failed
                    or AgentMonitorPhase.Cancelled;
                if (terminal && (turn.Phase.IsInProgressForCompletion() || turn.EndedAt is null))
                {
                    var closedPhase = turn.Phase.IsInProgressForCompletion() ? currentTaskPhase : turn.Phase;
                    var endAt = turn.EndedAt ?? (currentTaskUpdatedAt > turn.StartedAt ? currentTaskUpdatedAt : turn.StartedAt);
                    sorted[i] = new AgentMonitorTurn
                    {
                        Id = turn.Id,
                        Number = turn.Number,
                        Phase = closedPhase,
                        WaitReason = null,
                        StartedAt = turn.StartedAt,
                        EndedAt = endAt,
                        Confidence = turn.Confidence
                    };
                }
                else if (!turn.Phase.IsWaitingForAction() && turn.WaitReason != null)
                {
                    sorted[i] = new AgentMonitorTurn
                    {
                        Id = turn.Id,
                        Number = turn.Number,
                        Phase = turn.Phase,
                        WaitReason = null,
                        StartedAt = turn.StartedAt,
                        EndedAt = turn.EndedAt,
                        Confidence = turn.Confidence
                    };
                }
            }
        }
        return sorted;
    }

    // MARK: - Hierarchy & Sorting (matches macOS priority: Pending > Running > Unseen Ended > Rest)

    public List<AgentMonitorHostSummary> ControlledHostSummaries
    {
        get
        {
            var hostKeys = new HashSet<string>(StringComparer.Ordinal);
            var devIdByKey = new Dictionary<string, string>(StringComparer.Ordinal);
            var authKeys = new HashSet<string>(StringComparer.Ordinal);

            foreach (var devId in _connectedRemoteDeviceIds)
            {
                string hk = AgentMonitorRuntimeAlias.Host(devId);
                hostKeys.Add(hk);
                devIdByKey[hk] = devId;
            }
            if (ObserverRuntimeStatus?.Connected == true && !string.IsNullOrWhiteSpace(ObserverRuntimeStatus.PeerDeviceId))
            {
                string pid = ObserverRuntimeStatus.PeerDeviceId!.Trim();
                string hk = AgentMonitorRuntimeAlias.Host(pid);
                hostKeys.Add(hk);
                devIdByKey.TryAdd(hk, pid);
            }
            foreach (var auth in Authorizations.Where(a => a.IsObserverRole && a.IsActive(ReferenceTime)))
            {
                hostKeys.Add(auth.HostAlias);
                authKeys.Add(auth.HostAlias);
                if (!string.IsNullOrWhiteSpace(auth.HostDeviceId))
                    devIdByKey.TryAdd(auth.HostAlias, auth.HostDeviceId!);
            }
            foreach (var task in Tasks.Where(t => t.Resolution == AgentMonitorTaskResolution.Active))
                hostKeys.Add(task.HostAlias);

            var list = new List<AgentMonitorHostSummary>();
            foreach (var hk in hostKeys)
            {
                devIdByKey.TryGetValue(hk, out var devId);
                bool isConn = (devId != null && _connectedRemoteDeviceIds.Contains(devId))
                    || (ObserverRuntimeStatus?.Connected == true && ObserverRuntimeStatus.PeerDeviceId == devId);

                var hostTasks = SessionTasks.Where(t => t.Resolution == AgentMonitorTaskResolution.Active && t.HostAlias == hk).ToList();
                var startedSources = new HashSet<AgentMonitorSource>();
                if (_runningAppsByHostSource.TryGetValue(hk, out var runningMap))
                {
                    foreach (var s in runningMap.Keys) startedSources.Add(s);
                }
                foreach (var t in hostTasks)
                    startedSources.Add(t.Source);

                var agents = new List<AgentMonitorAgentSummary>();
                foreach (var src in startedSources)
                {
                    var sTasks = hostTasks.Where(t => t.Source == src).ToList();
                    int pending = sTasks.Count(t => t.Group == AgentMonitorTaskGroup.Pending);
                    int running = sTasks.Count(t => t.Group == AgentMonitorTaskGroup.Running);
                    int unseenEnded = sTasks.Count(t => t.Group == AgentMonitorTaskGroup.Ended && !_viewedEndedKeys.Contains(EndedKey(t)));
                    DateTimeOffset? latest = sTasks.Count > 0 ? sTasks.Max(t => t.UpdatedAt) : null;
                    agents.Add(new AgentMonitorAgentSummary
                    {
                        HostKey = hk,
                        Source = src,
                        TaskCount = sTasks.Count,
                        PendingCount = pending,
                        RunningCount = running,
                        UnseenEndedCount = unseenEnded,
                        LatestActivityAt = latest,
                        RunningApp = GetRunningApp(src, hk)
                    });
                }

                agents.Sort((a, b) =>
                {
                    int rankA = AgentPriorityRank(a);
                    int rankB = AgentPriorityRank(b);
                    if (rankA != rankB) return rankA.CompareTo(rankB);
                    if (a.LatestActivityAt != b.LatestActivityAt)
                        return Nullable.Compare(b.LatestActivityAt, a.LatestActivityAt);
                    return string.Compare(a.DisplayName, b.DisplayName, StringComparison.OrdinalIgnoreCase);
                });

                list.Add(new AgentMonitorHostSummary
                {
                    HostKey = hk,
                    HostDeviceId = devId,
                    DisplayName = DisplayHostName(hk),
                    IsAuthorized = authKeys.Contains(hk),
                    IsConnected = isConn,
                    Agents = agents
                });
            }

            return list
                .OrderByDescending(h => h.PendingCount)
                .ThenByDescending(h => h.RunningCount)
                .ThenByDescending(h => h.IsConnected)
                .ThenBy(h => h.DisplayName, StringComparer.OrdinalIgnoreCase)
                .ToList();
        }
    }

    private static int AgentPriorityRank(AgentMonitorAgentSummary a)
    {
        if (a.PendingCount > 0) return 0;
        if (a.RunningCount > 0) return 1;
        if (a.UnseenEndedCount > 0) return 2;
        return 3;
    }

    public List<AgentMonitorTask> SessionTasks => LatestTaskPerSession(Tasks);

    private static List<AgentMonitorTask> LatestTaskPerSession(IEnumerable<AgentMonitorTask> tasks)
    {
        var order = new List<string>();
        var bestBySession = new Dictionary<string, AgentMonitorTask>(StringComparer.Ordinal);
        foreach (var task in tasks)
        {
            string key = string.IsNullOrEmpty(task.SessionAlias) ? task.Id : SessionKey(task);
            if (bestBySession.TryGetValue(key, out var existing))
            {
                if (IsMoreRecentSessionRepresentative(task, existing))
                    bestBySession[key] = task;
            }
            else
            {
                order.Add(key);
                bestBySession[key] = task;
            }
        }
        var result = new List<AgentMonitorTask>(order.Count);
        foreach (var key in order)
            result.Add(bestBySession[key]);
        return result;
    }

    private static bool IsMoreRecentSessionRepresentative(AgentMonitorTask candidate, AgentMonitorTask existing)
    {
        if (candidate.Resolution != existing.Resolution)
            return candidate.Resolution == AgentMonitorTaskResolution.Active;
        if (candidate.UpdatedAt != existing.UpdatedAt)
            return candidate.UpdatedAt > existing.UpdatedAt;
        int cRank = SessionGroupPrecedence(candidate.Group);
        int eRank = SessionGroupPrecedence(existing.Group);
        if (cRank != eRank) return cRank < eRank;
        int cTurn = candidate.Turns.Count > 0 ? candidate.Turns.Max(t => t.Number) : 0;
        int eTurn = existing.Turns.Count > 0 ? existing.Turns.Max(t => t.Number) : 0;
        if (cTurn != eTurn) return cTurn > eTurn;
        return string.CompareOrdinal(candidate.Id, existing.Id) < 0;
    }

    private static int SessionGroupPrecedence(AgentMonitorTaskGroup group) => group switch
    {
        AgentMonitorTaskGroup.Pending => 0,
        AgentMonitorTaskGroup.Running => 1,
        AgentMonitorTaskGroup.Abnormal => 2,
        AgentMonitorTaskGroup.Ended => 3,
        _ => 4
    };

    public List<AgentMonitorTask> VisibleTasksForCurrentSelection()
    {
        string q = (SearchText ?? "").Trim().ToLowerInvariant();
        return SessionTasks
            .Where(t =>
            {
                if (!string.IsNullOrEmpty(SelectedHostKey) && t.HostAlias != SelectedHostKey) return false;
                if (SelectedAgentSource is { } src && t.Source != src) return false;
                if (SourceFilter is { } sf && t.Source != sf) return false;
                if (UnreadOnly && !_unreadTaskIds.Contains(t.Id)) return false;
                if (!SelectedGroup.Includes(t.Group)) return false;
                if (!string.IsNullOrEmpty(q))
                {
                    bool hit = t.DisplayProjectName.Contains(q, StringComparison.OrdinalIgnoreCase)
                        || t.DisplayTaskName.Contains(q, StringComparison.OrdinalIgnoreCase)
                        || t.Source.DisplayName().Contains(q, StringComparison.OrdinalIgnoreCase)
                        || DisplayHostName(t.HostAlias).Contains(q, StringComparison.OrdinalIgnoreCase)
                        || t.Phase.DisplayName().Contains(q, StringComparison.OrdinalIgnoreCase);
                    if (!hit) return false;
                }
                return true;
            })
            .OrderByDescending(t => t.Phase == AgentMonitorPhase.WaitingApproval)
            .ThenByDescending(t => t.Phase == AgentMonitorPhase.WaitingInput)
            .ThenByDescending(t => t.Group == AgentMonitorTaskGroup.Running)
            .ThenByDescending(t => t.UpdatedAt)
            .ToList();
    }

    public int CountForGroup(AgentMonitorTaskGroup group)
    {
        var prev = SelectedGroup;
        SelectedGroup = group;
        int c = VisibleTasksForCurrentSelection().Count;
        SelectedGroup = prev;
        return c;
    }

    public void SelectHost(string hostKey)
    {
        SelectedHostKey = hostKey;
        SelectedAgentSource = null;
        SelectedTaskId = null;
        NotifyChanged();
    }

    public void SelectAgent(string hostKey, AgentMonitorSource source)
    {
        SelectedHostKey = hostKey;
        SelectedAgentSource = source;
        SelectedGroup = AgentMonitorTaskGroup.All;
        var first = VisibleTasksForCurrentSelection().FirstOrDefault();
        if (first != null) SelectTask(first.Id);
        else
        {
            SelectedTaskId = null;
            NotifyChanged();
        }
    }

    public void NavigateToControlledHosts()
    {
        SelectedHostKey = null;
        SelectedAgentSource = null;
        SelectedTaskId = null;
        NotifyChanged();
    }

    public void NavigateToHostAgents()
    {
        SelectedAgentSource = null;
        SelectedTaskId = null;
        NotifyChanged();
    }

    public void SelectTask(string taskId)
    {
        SelectedTaskId = taskId;
        _unreadTaskIds.Remove(taskId);
        var task = Tasks.FirstOrDefault(t => t.Id == taskId);
        if (task != null)
        {
            foreach (var peer in Tasks.Where(p =>
                p.HostAlias == task.HostAlias &&
                p.Source == task.Source &&
                p.SessionAlias == task.SessionAlias &&
                p.Group == AgentMonitorTaskGroup.Ended))
            {
                _viewedEndedKeys.Add(EndedKey(peer));
            }
        }
        NotifyChanged();
    }

    public bool FocusTaskById(string taskId)
    {
        var task = Tasks.FirstOrDefault(t => t.Id == taskId);
        if (task == null) return false;
        SelectedSection = AgentMonitorPanelSection.Tasks;
        SelectedHostKey = task.HostAlias;
        SelectedAgentSource = task.Source;
        SelectedGroup = AgentMonitorTaskGroup.All;
        SelectTask(task.Id);
        return true;
    }

    private void ReconcileNavigation()
    {
        if (SelectedTaskId != null && !Tasks.Any(t => t.Id == SelectedTaskId))
            SelectedTaskId = VisibleTasksForCurrentSelection().FirstOrDefault()?.Id;
    }

    // MARK: - Notepad (Optional Coding Agent / Project / Session + Target Host Sync)

    public void EnableNotePersistence(string? customConfigDir = null)
    {
        _customConfigDir = customConfigDir;
        _noteStoragePath = AgentMonitorNoteStore.GetNotesFilePath(customConfigDir);
        Notes = AgentMonitorNoteStore.Load(_noteStoragePath);
        NotifyChanged();
    }

    public List<AgentMonitorNoteSyncTargetHost> ConnectedNoteSyncTargetHosts
    {
        get
        {
            var result = new List<AgentMonitorNoteSyncTargetHost>();
            var seenDeviceIds = new HashSet<string>(StringComparer.Ordinal);
            var seenHostKeys = new HashSet<string>(StringComparer.Ordinal);

            foreach (var devId in _connectedRemoteDeviceIds)
            {
                string hk = AgentMonitorRuntimeAlias.Host(devId);
                if (seenDeviceIds.Add(devId))
                {
                    seenHostKeys.Add(hk);
                    result.Add(new AgentMonitorNoteSyncTargetHost
                    {
                        HostKey = hk,
                        HostDeviceId = devId,
                        DisplayName = DisplayHostName(hk),
                        IsConnected = true
                    });
                }
            }

            if (ObserverRuntimeStatus?.Connected == true && !string.IsNullOrWhiteSpace(ObserverRuntimeStatus.PeerDeviceId))
            {
                string pid = ObserverRuntimeStatus.PeerDeviceId!.Trim();
                string hk = AgentMonitorRuntimeAlias.Host(pid);
                if (seenDeviceIds.Add(pid) && seenHostKeys.Add(hk))
                {
                    result.Add(new AgentMonitorNoteSyncTargetHost
                    {
                        HostKey = hk,
                        HostDeviceId = pid,
                        DisplayName = DisplayHostName(hk),
                        IsConnected = true
                    });
                }
            }

            return result.OrderBy(h => h.DisplayName, StringComparer.OrdinalIgnoreCase).ToList();
        }
    }

    public List<AgentMonitorNoteSyncTargetHost> AvailableNoteSyncTargetHosts
    {
        get
        {
            var result = ConnectedNoteSyncTargetHosts;
            var seenKeys = new HashSet<string>(result.Select(h => h.HostKey), StringComparer.Ordinal);
            var seenDevs = new HashSet<string>(result.Where(h => !string.IsNullOrEmpty(h.HostDeviceId)).Select(h => h.HostDeviceId!), StringComparer.Ordinal);

            foreach (var host in ControlledHostSummaries)
            {
                if (!string.IsNullOrEmpty(host.HostDeviceId) && seenDevs.Contains(host.HostDeviceId!)) continue;
                if (seenKeys.Contains(host.HostKey)) continue;
                seenKeys.Add(host.HostKey);
                if (!string.IsNullOrEmpty(host.HostDeviceId)) seenDevs.Add(host.HostDeviceId!);
                result.Add(new AgentMonitorNoteSyncTargetHost
                {
                    HostKey = host.HostKey,
                    HostDeviceId = host.HostDeviceId,
                    DisplayName = host.DisplayName,
                    IsConnected = false
                });
            }
            return result;
        }
    }

    public List<AgentMonitorNote> FilteredNotes
    {
        get
        {
            string q = (NoteSearchText ?? "").Trim().ToLowerInvariant();
            return Notes
                .Where(n =>
                {
                    if (NoteFilter == AgentMonitorNoteFilter.Active && n.IsCompleted) return false;
                    if (NoteFilter == AgentMonitorNoteFilter.Completed && !n.IsCompleted) return false;
                    if (NoteScopeFilter is { } sc && n.Scope != sc) return false;
                    if (NoteSourceFilter is { } src && n.Source != src) return false;
                    if (!string.IsNullOrEmpty(q))
                    {
                        return (n.Title ?? "").Contains(q, StringComparison.OrdinalIgnoreCase)
                            || (n.Content ?? "").Contains(q, StringComparison.OrdinalIgnoreCase)
                            || (n.ProjectName ?? "").Contains(q, StringComparison.OrdinalIgnoreCase)
                            || (n.SessionName ?? "").Contains(q, StringComparison.OrdinalIgnoreCase)
                            || (n.HostDisplayName ?? "").Contains(q, StringComparison.OrdinalIgnoreCase)
                            || (n.Source?.DisplayName() ?? "").Contains(q, StringComparison.OrdinalIgnoreCase);
                    }
                    return true;
                })
                .OrderBy(n => n.IsCompleted)
                .ThenByDescending(n => n.UpdatedAt)
                .ToList();
        }
    }

    public List<AgentMonitorNote> NotesForTask(AgentMonitorTask task)
    {
        return Notes.Where(n =>
        {
            if (!string.IsNullOrEmpty(n.TaskId) && n.TaskId == task.Id) return true;
            if (n.Source != null && n.Source != task.Source) return false;
            string proj = (n.ProjectName ?? "").Trim();
            if (string.IsNullOrEmpty(proj) || !string.Equals(proj, task.DisplayProjectName, StringComparison.OrdinalIgnoreCase))
                return false;
            string sess = (n.SessionName ?? "").Trim();
            if (!string.IsNullOrEmpty(sess))
                return string.Equals(sess, task.DisplayTaskName, StringComparison.OrdinalIgnoreCase);
            return true;
        }).ToList();
    }

    public void OpenNoteComposer(
        AgentMonitorNoteScope scope = AgentMonitorNoteScope.General,
        string? hostKey = null,
        string? hostDeviceId = null,
        string? hostDisplayName = null,
        AgentMonitorSource? source = null,
        string? projectName = null,
        string? sessionName = null,
        string? taskId = null,
        AgentMonitorNote? editing = null
    )
    {
        if (editing != null)
        {
            NoteDraft = new AgentMonitorNoteDraft
            {
                EditingNoteId = editing.Id,
                Scope = editing.Scope,
                HostKey = editing.HostKey,
                HostDeviceId = editing.HostDeviceId,
                HostDisplayName = editing.HostDisplayName,
                RequiresHostSelection = false,
                Source = editing.Source,
                ProjectName = editing.ProjectName,
                SessionName = editing.SessionName ?? "",
                TaskId = editing.TaskId,
                Title = editing.Title,
                Content = editing.Content
            };
        }
        else
        {
            string? expKey = NullIfWhiteSpace(hostKey);
            string? expDev = NullIfWhiteSpace(hostDeviceId);
            string? expName = NullIfWhiteSpace(hostDisplayName);
            var connected = ConnectedNoteSyncTargetHosts;

            string resolvedKey = "";
            string? resolvedDev = null;
            string resolvedName = "";
            bool requiresSelection = false;

            if (expKey != null || expDev != null)
            {
                var matched = AvailableNoteSyncTargetHosts.FirstOrDefault(h =>
                    (expDev != null && h.HostDeviceId == expDev) || (expKey != null && h.HostKey == expKey));
                resolvedKey = expKey ?? matched?.HostKey ?? (expDev != null ? AgentMonitorRuntimeAlias.Host(expDev) : "");
                resolvedDev = expDev ?? matched?.HostDeviceId;
                resolvedName = expName ?? matched?.DisplayName ?? (string.IsNullOrEmpty(resolvedKey) ? "" : DisplayHostName(resolvedKey));
            }
            else if (connected.Count == 1)
            {
                var only = connected[0];
                resolvedKey = only.HostKey;
                resolvedDev = only.HostDeviceId;
                resolvedName = only.DisplayName;
            }
            else if (connected.Count > 1)
            {
                requiresSelection = true;
            }

            string cleanProj = (projectName ?? "").Trim();
            string cleanSess = (sessionName ?? "").Trim();
            var resolvedScope = !string.IsNullOrEmpty(cleanSess)
                ? AgentMonitorNoteScope.Session
                : (!string.IsNullOrEmpty(cleanProj) ? AgentMonitorNoteScope.Project : scope);

            NoteDraft = new AgentMonitorNoteDraft
            {
                Scope = resolvedScope,
                HostKey = resolvedKey,
                HostDeviceId = resolvedDev,
                HostDisplayName = resolvedName,
                RequiresHostSelection = requiresSelection,
                Source = source,
                ProjectName = cleanProj,
                SessionName = cleanSess,
                TaskId = string.IsNullOrEmpty(cleanSess) ? null : NullIfWhiteSpace(taskId)
            };
        }

        SelectedSection = AgentMonitorPanelSection.Notes;
        NotifyChanged();
    }

    public void CancelNoteComposer()
    {
        NoteDraft = null;
        NotifyChanged();
    }

    public AgentMonitorNote? SaveNote(
        string? editingNoteId,
        string hostKey,
        string? hostDeviceId,
        string hostDisplayName,
        AgentMonitorSource? source,
        string projectName,
        string? sessionName,
        string? taskId,
        string title,
        string content
    )
    {
        string cleanContent = (content ?? "").Trim();
        string cleanTitle = (title ?? "").Trim();
        if (string.IsNullOrEmpty(cleanContent) && string.IsNullOrEmpty(cleanTitle))
            return null;

        var now = DateTimeOffset.UtcNow;
        string cleanProject = (projectName ?? "").Trim();
        string? cleanSession = NullIfWhiteSpace(sessionName);
        var resolvedScope = cleanSession != null
            ? AgentMonitorNoteScope.Session
            : (!string.IsNullOrEmpty(cleanProject) ? AgentMonitorNoteScope.Project : AgentMonitorNoteScope.General);

        string cleanHostKey = (hostKey ?? "").Trim();
        string? cleanHostDev = NullIfWhiteSpace(hostDeviceId);
        string resolvedHostKey = !string.IsNullOrEmpty(cleanHostKey)
            ? cleanHostKey
            : (cleanHostDev != null ? AgentMonitorRuntimeAlias.Host(cleanHostDev) : "");
        string resolvedHostName = !string.IsNullOrEmpty(resolvedHostKey)
            ? (NullIfWhiteSpace(hostDisplayName) ?? DisplayHostName(resolvedHostKey))
            : "";

        string firstLine = cleanContent.Split('\n', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault()?.Trim() ?? "";
        string fallbackTitle = !string.IsNullOrEmpty(firstLine)
            ? firstLine
            : (!string.IsNullOrEmpty(cleanProject) ? cleanProject : (source?.DisplayName() ?? "未命名记事本"));
        string finalTitle = string.IsNullOrEmpty(cleanTitle)
            ? (fallbackTitle.Length > 36 ? fallbackTitle[..36] : fallbackTitle)
            : cleanTitle;

        AgentMonitorNote saved;
        int idx = editingNoteId != null ? Notes.FindIndex(n => n.Id == editingNoteId) : -1;
        if (idx >= 0)
        {
            var ex = Notes[idx];
            saved = new AgentMonitorNote
            {
                Id = ex.Id,
                HostKey = resolvedHostKey,
                HostDeviceId = cleanHostDev,
                HostDisplayName = resolvedHostName,
                Scope = resolvedScope,
                Source = source,
                ProjectName = cleanProject,
                SessionName = cleanSession,
                TaskId = cleanSession != null ? NullIfWhiteSpace(taskId) : null,
                Title = finalTitle,
                Content = cleanContent,
                IsCompleted = ex.IsCompleted,
                CompletedAt = ex.CompletedAt,
                CreatedAt = ex.CreatedAt,
                UpdatedAt = now,
                SyncedToHostAt = null
            };
            Notes[idx] = saved;
        }
        else
        {
            saved = new AgentMonitorNote
            {
                HostKey = resolvedHostKey,
                HostDeviceId = cleanHostDev,
                HostDisplayName = resolvedHostName,
                Scope = resolvedScope,
                Source = source,
                ProjectName = cleanProject,
                SessionName = cleanSession,
                TaskId = cleanSession != null ? NullIfWhiteSpace(taskId) : null,
                Title = finalTitle,
                Content = cleanContent,
                IsCompleted = false,
                CreatedAt = now,
                UpdatedAt = now,
                SyncedToHostAt = null
            };
            Notes.Insert(0, saved);
        }

        PersistNotes();
        NoteDraft = null;

        if (saved.HasSyncTargetHost)
        {
            var env = new AgentMonitorNoteSyncEnvelope
            {
                Action = "upsert",
                Note = saved,
                NoteId = saved.Id,
                SentAtMs = (ulong)Math.Max(1, now.ToUnixTimeMilliseconds())
            };
            if (OnNoteSyncRequested?.Invoke(env, saved.HostKey, saved.HostDeviceId) == true)
                MarkNoteSyncedToHost(saved.Id, now);
        }

        NotifyChanged();
        return saved;
    }

    public bool ToggleNoteCompleted(string noteId)
    {
        int idx = Notes.FindIndex(n => n.Id == noteId);
        if (idx < 0) return false;
        var now = DateTimeOffset.UtcNow;
        var n = Notes[idx];
        n.IsCompleted = !n.IsCompleted;
        n.CompletedAt = n.IsCompleted ? now : null;
        n.UpdatedAt = now;
        n.SyncedToHostAt = null;
        PersistNotes();

        if (n.HasSyncTargetHost)
        {
            var env = new AgentMonitorNoteSyncEnvelope
            {
                Action = "upsert",
                Note = n,
                NoteId = n.Id,
                SentAtMs = (ulong)Math.Max(1, now.ToUnixTimeMilliseconds())
            };
            if (OnNoteSyncRequested?.Invoke(env, n.HostKey, n.HostDeviceId) == true)
                MarkNoteSyncedToHost(n.Id, now);
        }
        NotifyChanged();
        return true;
    }

    public bool DeleteNote(string noteId)
    {
        int idx = Notes.FindIndex(n => n.Id == noteId);
        if (idx < 0) return false;
        var removed = Notes[idx];
        Notes.RemoveAt(idx);
        PersistNotes();
        if (removed.HasSyncTargetHost)
        {
            var env = new AgentMonitorNoteSyncEnvelope
            {
                Action = "delete",
                Note = null,
                NoteId = removed.Id,
                SentAtMs = (ulong)Math.Max(1, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds())
            };
            OnNoteSyncRequested?.Invoke(env, removed.HostKey, removed.HostDeviceId);
        }
        NotifyChanged();
        return true;
    }

    public void MarkNoteSyncedToHost(string noteId, DateTimeOffset? at = null)
    {
        int idx = Notes.FindIndex(n => n.Id == noteId);
        if (idx < 0) return;
        Notes[idx].SyncedToHostAt = at ?? DateTimeOffset.UtcNow;
        PersistNotes();
        NotifyChanged();
    }

    public bool ApplyIncomingSyncedNote(AgentMonitorNoteSyncEnvelope envelope, bool writeHostMirror)
    {
        var now = DateTimeOffset.UtcNow;
        if (string.Equals(envelope.Action, "upsert", StringComparison.OrdinalIgnoreCase))
        {
            var incoming = envelope.Note;
            if (incoming is null) return false;
            incoming.SyncedToHostAt = now;
            int idx = Notes.FindIndex(n => n.Id == incoming.Id);
            if (idx >= 0)
            {
                if (incoming.UpdatedAt >= Notes[idx].UpdatedAt)
                    Notes[idx] = incoming;
            }
            else
            {
                Notes.Insert(0, incoming);
            }
            PersistNotes();
            if (writeHostMirror)
                AgentMonitorNoteStore.WriteHostMarkdownMirror(incoming, _customConfigDir);
            NotifyChanged();
            return true;
        }
        if (string.Equals(envelope.Action, "delete", StringComparison.OrdinalIgnoreCase))
        {
            int idx = Notes.FindIndex(n => n.Id == envelope.NoteId);
            if (idx < 0) return false;
            var removed = Notes[idx];
            Notes.RemoveAt(idx);
            PersistNotes();
            if (writeHostMirror)
                AgentMonitorNoteStore.RemoveHostMarkdownMirror(removed.Id, removed.ProjectName, _customConfigDir);
            NotifyChanged();
            return true;
        }
        return false;
    }

    public void SyncPendingNotesToHost(string hostKey, string? hostDeviceId)
    {
        var now = DateTimeOffset.UtcNow;
        foreach (var note in Notes.Where(n => n.SyncedToHostAt is null && n.HasSyncTargetHost).ToList())
        {
            bool matches = (!string.IsNullOrEmpty(note.HostKey) && note.HostKey == hostKey)
                || (!string.IsNullOrEmpty(hostDeviceId) && note.HostDeviceId == hostDeviceId);
            if (!matches) continue;
            var env = new AgentMonitorNoteSyncEnvelope
            {
                Action = "upsert",
                Note = note,
                NoteId = note.Id,
                SentAtMs = (ulong)Math.Max(1, now.ToUnixTimeMilliseconds())
            };
            if (OnNoteSyncRequested?.Invoke(env, hostKey, hostDeviceId) == true)
                MarkNoteSyncedToHost(note.Id, now);
        }
    }

    private void PersistNotes()
    {
        if (!string.IsNullOrEmpty(_noteStoragePath))
            AgentMonitorNoteStore.Save(Notes, _noteStoragePath!);
    }

    private static string SessionKey(AgentMonitorTask t) => $"{t.HostAlias}|{t.Source.WireValue()}|{t.SessionAlias}";
    private static string EndedKey(AgentMonitorTask t) => $"{t.Id}|{t.UpdatedAt.ToUnixTimeMilliseconds()}";
    private static string? NullIfWhiteSpace(string? s) => string.IsNullOrWhiteSpace(s) ? null : s.Trim();

    private static List<AgentMonitorSourceHealth> BuildDefaultSources(DateTimeOffset at) =>
        AgentMonitorSourceExtensions.AllSources.Select(s => new AgentMonitorSourceHealth
        {
            Source = s,
            Status = AgentMonitorSourceHealthStatus.Unknown,
            ObservedAt = at
        }).ToList();

    private static List<AgentMonitorSourceHealth> NormalizeSources(
        List<AgentMonitorSourceHealth> reported,
        DateTimeOffset generatedAt
    )
    {
        var map = reported.ToDictionary(s => s.Source);
        return AgentMonitorSourceExtensions.AllSources.Select(s =>
            map.TryGetValue(s, out var existing)
                ? existing
                : new AgentMonitorSourceHealth
                {
                    Source = s,
                    Status = AgentMonitorSourceHealthStatus.Unknown,
                    ObservedAt = generatedAt
                }
        ).ToList();
    }
}
