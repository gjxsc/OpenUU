using System.IO;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace OpenUU.AgentMonitor;

using OpenUU.AgentMonitor.Collectors;
using OpenUU.Client;
using OpenUU.Shared;

/// <summary>
/// Singleton entry controller for Windows Agent Monitor (mirroring macOS <c>AgentMonitorEntryController</c>).
/// Coordinates monitoring enable/disable, tray badge updates, Coding Mode start, note sync routing,
/// remote desktop/app launch, desktop notifications, and the floating Acrylic flyout window.
/// </summary>
public sealed class AgentMonitorEntryController : IDisposable
{
    public static AgentMonitorEntryController Shared { get; } = new();

    public event Action? EntryStateChanged;

    private AgentMonitorEntryPreferences _preferences = new();
    private string? _customConfigDir;
    private OpenUUBridge? _hostBridge;
    private Func<WanConfigModel>? _wanConfigProvider;
    private Action? _onOpenMainWindow;
    private Func<string, string?, AgentMonitorRuntimeActionResult>? _openRemoteDesktopAction;
    private Func<string, string?, AgentMonitorSource, string, string, AgentMonitorRuntimeActionResult>? _openRemoteAppAction;
    private Func<string, string, string, string?, bool>? _syncAgentNoteAction;
    private ClientNotificationManager? _notificationManager;

    private AgentMonitorPanelModel? _panelModel;
    private AgentMonitorRuntimeCoordinator? _runtimeCoordinator;
    private AgentMonitorFlyoutWindow? _flyoutWindow;
    private DispatcherTimer? _clockTimer;

    private readonly Dictionary<string, string> _remoteDeviceIdBySessionId = new(StringComparer.Ordinal);
    private readonly Dictionary<string, List<AgentMonitorRunningApp>> _runningAppsByRemoteDeviceId = new(StringComparer.Ordinal);
    private readonly HashSet<string> _codingModeStartedDeviceIds = new(StringComparer.Ordinal);

    private AgentMonitorEntryController() { }

    public bool IsMonitoringEnabled => _preferences.MonitoringEnabled;
    public bool LeftClickOpensMenu => _preferences.LeftClickOpensMenu;
    public bool EnableGlobalHotkey => _preferences.EnableGlobalHotkey;
    public int ActionableCount => IsMonitoringEnabled && _panelModel != null ? _panelModel.ActionableCount : 0;
    public bool IsPanelVisible => _flyoutWindow?.IsVisible == true;

    public AgentMonitorPanelModel PanelModel
    {
        get
        {
            if (_panelModel != null) return _panelModel;
            _panelModel = CreatePanelModel();
            return _panelModel;
        }
    }

    public void Configure(
        OpenUUBridge hostBridge,
        Func<WanConfigModel> wanConfigProvider,
        ClientNotificationManager notificationManager,
        Action onOpenMainWindow,
        Func<string, string?, AgentMonitorRuntimeActionResult> openRemoteDesktop,
        Func<string, string?, AgentMonitorSource, string, string, AgentMonitorRuntimeActionResult> openRemoteApp,
        Func<string, string, string, string?, bool> syncAgentNote,
        string? customConfigDir = null
    )
    {
        _customConfigDir = customConfigDir;
        _preferences = AgentMonitorEntryPreferences.Load(customConfigDir);
        _hostBridge = hostBridge;
        _wanConfigProvider = wanConfigProvider;
        _notificationManager = notificationManager;
        _onOpenMainWindow = onOpenMainWindow;
        _openRemoteDesktopAction = openRemoteDesktop;
        _openRemoteAppAction = openRemoteApp;
        _syncAgentNoteAction = syncAgentNote;

        notificationManager.OnAgentMonitorNotificationClicked = HandleNotificationClicked;

        if (_preferences.MonitoringEnabled)
            ActivateMonitoringIfNeeded();
        else
            EntryStateChanged?.Invoke();
    }

    public void SetMonitoringEnabled(bool enabled)
    {
        if (_preferences.MonitoringEnabled == enabled) return;
        _preferences.MonitoringEnabled = enabled;
        _preferences.Save(_customConfigDir);

        if (enabled)
        {
            ActivateMonitoringIfNeeded();
        }
        else
        {
            _clockTimer?.Stop();
            _clockTimer = null;
            _flyoutWindow?.HidePanel();
            _runtimeCoordinator?.Stop();
            _runtimeCoordinator = null;
            _codingModeStartedDeviceIds.Clear();
            EntryStateChanged?.Invoke();
        }
    }

    public void SetLeftClickOpensMenu(bool opensMenu)
    {
        if (_preferences.LeftClickOpensMenu == opensMenu) return;
        _preferences.LeftClickOpensMenu = opensMenu;
        _preferences.Save(_customConfigDir);
        if (_panelModel != null)
        {
            _panelModel.LeftClickOpensMenuPreference = opensMenu;
            _panelModel.NotifyChanged();
        }
        EntryStateChanged?.Invoke();
    }

    public void SetGlobalHotkeyEnabled(bool enabled)
    {
        if (_preferences.EnableGlobalHotkey == enabled) return;
        _preferences.EnableGlobalHotkey = enabled;
        _preferences.Save(_customConfigDir);
        if (_panelModel != null)
        {
            _panelModel.EnableGlobalHotkeyPreference = enabled;
            _panelModel.NotifyChanged();
        }
        EntryStateChanged?.Invoke();
    }

    public void SetTitlePreferences(bool allowToolTitles, bool hideTitles)
    {
        if (_preferences.AllowToolDisplayTitles == allowToolTitles &&
            _preferences.HideSessionTitles == hideTitles)
            return;
        _preferences.AllowToolDisplayTitles = allowToolTitles;
        _preferences.HideSessionTitles = hideTitles;
        _preferences.Save(_customConfigDir);
        _runtimeCoordinator?.RequestForcedHostSnapshot();
    }

    public void SetScreenLocked(bool locked)
    {
        _panelModel?.SetScreenLocked(locked);
        _flyoutWindow?.RefreshBackdropForLockState(locked);
    }

    public void TogglePanel(System.Drawing.Point? anchorScreenPx = null)
    {
        if (!IsMonitoringEnabled) return;
        var win = EnsureFlyoutWindow();
        if (win.IsVisible)
            win.HidePanel();
        else
            win.ShowNearTray(anchorScreenPx);
    }

    public void ShowPanel(System.Drawing.Point? anchorScreenPx = null)
    {
        if (!IsMonitoringEnabled) return;
        var win = EnsureFlyoutWindow();
        win.ShowNearTray(anchorScreenPx);
    }

    public void HidePanel()
    {
        _flyoutWindow?.HidePanel();
    }

    public bool IsCodingModeActiveForDevice(string deviceId)
        => !string.IsNullOrEmpty(deviceId) && _codingModeStartedDeviceIds.Contains(deviceId);

    public AgentMonitorRuntimeActionResult StartCodingMode(ManagedRemoteDevice device, RemotePeerSession? session)
    {
        if (session == null || !session.IsConnected)
            return AgentMonitorRuntimeActionResult.Fail("请先建立原远控连接后再开启 Coding 模式。");

        string remoteId = !string.IsNullOrWhiteSpace(session.Bridge.GetIdentitySnapshot()?.ActivePeerId)
            ? session.Bridge.GetIdentitySnapshot()!.ActivePeerId!.Trim()
            : device.RemoteDeviceId.Trim();
        if (string.IsNullOrEmpty(remoteId))
            return AgentMonitorRuntimeActionResult.Fail("无法获取远端设备身份 ID。");

        if (!IsMonitoringEnabled)
            SetMonitoringEnabled(true);

        PanelModel.RegisterHostDisplayAlias(remoteId, device.Alias);
        string pin = !string.IsNullOrWhiteSpace(session.LastConnectPassword)
            ? session.LastConnectPassword
            : device.SavedPassword;

        if (_runtimeCoordinator == null)
            return AgentMonitorRuntimeActionResult.Fail("Agent 运行时尚未启动。");

        var result = _runtimeCoordinator.StartCodingObserver(remoteId, session.Target, session.Port, pin);
        if (result.Succeeded)
        {
            _codingModeStartedDeviceIds.Add(device.Id);
            EntryStateChanged?.Invoke();
        }
        return result;
    }

    public void RemoteSessionDidConnect(string sessionId, string remoteDeviceId, string? alias)
    {
        string remote = (remoteDeviceId ?? "").Trim();
        if (string.IsNullOrEmpty(remote)) return;

        _remoteDeviceIdBySessionId[sessionId] = remote;
        var model = _panelModel;
        if (model != null)
        {
            model.SetConnectedRemoteDeviceIds(_remoteDeviceIdBySessionId.Values);
            if (!string.IsNullOrWhiteSpace(alias))
                model.RegisterHostDisplayAlias(remote, alias!);
            model.SyncPendingNotesToHost(AgentMonitorRuntimeAlias.Host(remote), remote);
        }
    }

    public void RemoteSessionDidDisconnect(string sessionId)
    {
        _codingModeStartedDeviceIds.Remove(sessionId);
        if (_remoteDeviceIdBySessionId.Remove(sessionId, out var remoteId))
        {
            if (!_remoteDeviceIdBySessionId.Values.Contains(remoteId))
            {
                _runningAppsByRemoteDeviceId.Remove(remoteId);
                _panelModel?.ClearRunningApps(remoteId);
            }
        }
        _panelModel?.SetConnectedRemoteDeviceIds(_remoteDeviceIdBySessionId.Values);
        EntryStateChanged?.Invoke();
    }

    public void RemoteSessionDidUpdateApps(string sessionId, string remoteDeviceId, IEnumerable<RemoteAppSummary> apps)
    {
        string remote = (remoteDeviceId ?? "").Trim();
        if (string.IsNullOrEmpty(remote)) return;

        var list = apps.Select(a => new AgentMonitorRunningApp
        {
            BundleId = a.BundleId,
            Name = a.Name,
            IsInstalledOnly = a.IsInstalledOnly,
            IconPngB64 = a.IconPngB64
        }).ToList();

        _runningAppsByRemoteDeviceId[remote] = list;
        _panelModel?.UpdateRunningApps(remote, list);
    }

    /// <summary>
    /// Handles incoming <c>clipboard_sync</c> payloads carrying <c>openuu-agent-note-v1:</c>
    /// or <c>openuu-agent-note-ack-v1:</c>. Returns <c>true</c> if consumed (must not touch OS clipboard).
    /// </summary>
    public bool TryHandleIncomingSyncedNote(string hash, string? text, bool fromHost)
    {
        if (string.IsNullOrEmpty(hash)) return false;

        if (hash.StartsWith(AgentMonitorNoteSyncEnvelope.AckHashPrefix, StringComparison.Ordinal))
        {
            var ack = AgentMonitorNoteSyncAck.Decode(text);
            string noteId = ack?.NoteId ?? hash[AgentMonitorNoteSyncEnvelope.AckHashPrefix.Length..];
            if (!string.IsNullOrEmpty(noteId))
            {
                var at = ack != null && ack.ReceivedAtMs > 0
                    ? DateTimeOffset.FromUnixTimeMilliseconds((long)ack.ReceivedAtMs)
                    : DateTimeOffset.UtcNow;
                PanelModel.MarkNoteSyncedToHost(noteId, at);
            }
            return true;
        }

        if (!hash.StartsWith(AgentMonitorNoteSyncEnvelope.HashPrefix, StringComparison.Ordinal))
            return false;

        var env = AgentMonitorNoteSyncEnvelope.Decode(text);
        if (env == null) return true;

        bool applied = PanelModel.ApplyIncomingSyncedNote(env, writeHostMirror: !fromHost);
        if (applied && !fromHost && _hostBridge != null)
        {
            var ack = new AgentMonitorNoteSyncAck
            {
                NoteId = env.NoteId,
                ReceivedAtMs = (ulong)Math.Max(1, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds())
            };
            string? ackJson = ack.EncodeJson();
            if (!string.IsNullOrEmpty(ackJson))
                _hostBridge.SendClipboardText($"{AgentMonitorNoteSyncEnvelope.AckHashPrefix}{env.NoteId}", ackJson);
        }
        return true;
    }

    private void ActivateMonitoringIfNeeded()
    {
        var model = PanelModel;
        if (_runtimeCoordinator == null && _hostBridge != null && _wanConfigProvider != null)
        {
            _runtimeCoordinator = new AgentMonitorRuntimeCoordinator(
                _hostBridge,
                model,
                _wanConfigProvider,
                _customConfigDir
            );
            _runtimeCoordinator.Start();
        }
        else
        {
            _runtimeCoordinator?.RefreshRuntimeState();
        }

        StartClockTimer();
        EntryStateChanged?.Invoke();
    }

    private AgentMonitorPanelModel CreatePanelModel()
    {
        var model = new AgentMonitorPanelModel
        {
            LeftClickOpensMenuPreference = _preferences.LeftClickOpensMenu,
            AllowToolDisplayTitlesPreference = _preferences.AllowToolDisplayTitles,
            HideSessionTitlesPreference = _preferences.HideSessionTitles,
            EnableGlobalHotkeyPreference = _preferences.EnableGlobalHotkey
        };
        model.EnableNotePersistence(_customConfigDir);
        model.LoadRemoteApprovalAuthorizedDeviceIds(_preferences.RemoteApprovalAuthorizedDeviceIds);
        model.SetConnectedRemoteDeviceIds(_remoteDeviceIdBySessionId.Values);
        foreach (var (devId, apps) in _runningAppsByRemoteDeviceId)
            model.UpdateRunningApps(devId, apps);

        model.OnLeftClickPreferenceChanged = SetLeftClickOpensMenu;
        model.OnGlobalHotkeyPreferenceChanged = SetGlobalHotkeyEnabled;
        model.OnTitlePreferencesChanged = SetTitlePreferences;
        model.OnDisableMonitoringRequested = () => SetMonitoringEnabled(false);
        model.OnRemoteApprovalAuthorizedDeviceIdsChanged = ids =>
        {
            _preferences.RemoteApprovalAuthorizedDeviceIds = ids.ToList();
            _preferences.Save(_customConfigDir);
        };

        model.OnNoteSyncRequested = (envelope, hostKey, hostDeviceId) =>
            PerformSyncAgentNote(envelope, hostKey, hostDeviceId);

        model.ApprovePendingSubscriptionHandler = pending =>
            _runtimeCoordinator?.ApprovePendingSubscription(pending)
            ?? AgentMonitorRuntimeActionResult.Fail("Agent 运行时尚未启动。");

        model.RejectPendingSubscriptionHandler = pending =>
            _runtimeCoordinator?.RejectPendingSubscription(pending)
            ?? AgentMonitorRuntimeActionResult.Fail("Agent 运行时尚未启动。");

        model.ApproveApprovalGrantHandler = pending =>
            _runtimeCoordinator?.ApprovePendingApprovalGrant(pending)
            ?? AgentMonitorRuntimeActionResult.Fail("Agent 运行时尚未启动。");

        model.RejectApprovalGrantHandler = pending =>
            _runtimeCoordinator?.RejectPendingApprovalGrant(pending)
            ?? AgentMonitorRuntimeActionResult.Fail("Agent 运行时尚未启动。");

        model.RequestObserverApprovalGrantHandler = ttlMs =>
            _runtimeCoordinator?.RequestObserverApprovalGrant(ttlMs)
            ?? AgentMonitorRuntimeActionResult.Fail("Agent 运行时尚未启动。");

        model.SendApprovalDecisionHandler = payload =>
            _runtimeCoordinator?.SendApprovalDecision(payload)
            ?? AgentMonitorRuntimeActionResult.Fail("Agent 运行时尚未启动。");

        model.InstallHookHandler = source =>
        {
            var res = AgentMonitorHookConfigInstaller.Install(source, _customConfigDir);
            model.SetHookFeedback(res.Message);
            _runtimeCoordinator?.RequestForcedHostSnapshot();
            return res;
        };

        model.UninstallHookHandler = source =>
        {
            var res = AgentMonitorHookConfigInstaller.Uninstall(source, _customConfigDir);
            model.SetHookFeedback(res.Message);
            _runtimeCoordinator?.RequestForcedHostSnapshot();
            return res;
        };

        model.RevokeAuthorizationHandler = auth =>
            _runtimeCoordinator?.RevokeAuthorization(auth)
            ?? AgentMonitorRuntimeActionResult.Fail("Agent 运行时尚未启动。");

        model.ConnectObserverHandler = (target, port, pin, subId) =>
            _runtimeCoordinator?.ConnectObserver(target, port, pin, subId)
            ?? AgentMonitorRuntimeActionResult.Fail("Agent 运行时尚未启动。");

        model.DisconnectObserverHandler = () =>
            _runtimeCoordinator?.DisconnectObserver()
            ?? AgentMonitorRuntimeActionResult.Fail("Agent 运行时尚未启动。");

        model.RefreshRuntimeHandler = () =>
            _runtimeCoordinator?.RefreshRuntimeState()
            ?? AgentMonitorRuntimeActionResult.Fail("Agent 运行时尚未启动。");

        model.OpenRemoteDesktopHandler = (hostKey, hostDeviceId) =>
        {
            var res = _openRemoteDesktopAction?.Invoke(hostKey, ResolveRemoteDeviceId(hostKey, hostDeviceId))
                ?? AgentMonitorRuntimeActionResult.Fail("远控动作尚未就绪。");
            if (res.Succeeded) HidePanel();
            return res;
        };

        model.OpenRemoteAppHandler = (hostKey, hostDeviceId, src, bundleId, appName) =>
        {
            var res = _openRemoteAppAction?.Invoke(hostKey, ResolveRemoteDeviceId(hostKey, hostDeviceId), src, bundleId, appName)
                ?? AgentMonitorRuntimeActionResult.Fail("远控动作尚未就绪。");
            if (res.Succeeded) HidePanel();
            return res;
        };

        model.StateChanged += () => EntryStateChanged?.Invoke();
        model.SystemNotificationEvents += DeliverSystemNotifications;
        return model;
    }

    private bool PerformSyncAgentNote(AgentMonitorNoteSyncEnvelope envelope, string hostKey, string? hostDeviceId)
    {
        if (string.IsNullOrWhiteSpace(hostKey) && string.IsNullOrWhiteSpace(hostDeviceId))
            return false;
        string? json = envelope.EncodeJson();
        if (string.IsNullOrEmpty(json)) return false;

        string hash = $"{AgentMonitorNoteSyncEnvelope.HashPrefix}{envelope.NoteId}:{envelope.SentAtMs}";
        string? resolvedDev = ResolveRemoteDeviceId(hostKey, hostDeviceId);
        if (_syncAgentNoteAction != null && _syncAgentNoteAction(hash, json, hostKey, resolvedDev))
            return true;
        return false;
    }

    private string? ResolveRemoteDeviceId(string hostKey, string? hostDeviceId)
    {
        if (!string.IsNullOrWhiteSpace(hostDeviceId)) return hostDeviceId.Trim();
        foreach (var id in _remoteDeviceIdBySessionId.Values)
        {
            if (AgentMonitorRuntimeAlias.Host(id) == hostKey) return id;
        }
        return null;
    }

    private void DeliverSystemNotifications(List<AgentMonitorSystemNotificationEvent> events)
    {
        if (!IsMonitoringEnabled || _notificationManager == null) return;
        foreach (var ev in events)
        {
            var app = _panelModel?.GetRunningApp(ev.Source, ev.HostKey);
            BitmapImage? icon = DecodeIcon(app?.IconPngB64);
            _notificationManager.PresentAgentMonitorNotification(
                ev.TaskId,
                ev.Title,
                ev.Subtitle,
                ev.Body,
                icon
            );
        }
    }

    private void HandleNotificationClicked(string taskId)
    {
        if (!IsMonitoringEnabled) return;
        ShowPanel();
        if (PanelModel.FocusTaskById(taskId)) return;
        var approval = PanelModel.ApprovalItems.FirstOrDefault(a =>
            a.Request.ApprovalId == taskId || a.Request.TaskId == taskId);
        if (approval != null && !string.IsNullOrEmpty(approval.Request.TaskId))
        {
            if (PanelModel.FocusTaskById(approval.Request.TaskId)) return;
        }
        PanelModel.SelectedSection = AgentMonitorPanelSection.Tasks;
        PanelModel.NotifyChanged();
    }

    private AgentMonitorFlyoutWindow EnsureFlyoutWindow()
    {
        if (_flyoutWindow != null) return _flyoutWindow;
        _flyoutWindow = new AgentMonitorFlyoutWindow(
            PanelModel,
            onOpenMainWindow: () =>
            {
                HidePanel();
                _onOpenMainWindow?.Invoke();
            }
        );
        return _flyoutWindow;
    }

    private void StartClockTimer()
    {
        if (_clockTimer != null) return;
        var dispatcher = System.Windows.Application.Current?.Dispatcher;
        if (dispatcher == null) return;
        _clockTimer = new DispatcherTimer(DispatcherPriority.Background, dispatcher)
        {
            Interval = TimeSpan.FromSeconds(15)
        };
        _clockTimer.Tick += (_, _) => _panelModel?.Tick();
        _clockTimer.Start();
    }

    private static BitmapImage? DecodeIcon(string? b64)
    {
        if (string.IsNullOrWhiteSpace(b64)) return null;
        try
        {
            byte[] bytes = Convert.FromBase64String(b64);
            var img = new BitmapImage();
            using var ms = new MemoryStream(bytes);
            img.BeginInit();
            img.CacheOption = BitmapCacheOption.OnLoad;
            img.StreamSource = ms;
            img.EndInit();
            img.Freeze();
            return img;
        }
        catch
        {
            return null;
        }
    }

    public void Dispose()
    {
        _clockTimer?.Stop();
        _clockTimer = null;
        _runtimeCoordinator?.Dispose();
        _runtimeCoordinator = null;
        if (_flyoutWindow != null)
        {
            try { _flyoutWindow.AllowClose = true; _flyoutWindow.Close(); } catch { }
            _flyoutWindow = null;
        }
    }
}
