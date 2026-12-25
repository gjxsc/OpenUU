using System.Text.Json;
using System.Threading;
using System.Windows.Threading;

namespace OpenUU.AgentMonitor;

using OpenUU.AgentMonitor.Collectors;
using OpenUU.Shared;

/// <summary>
/// Manages the Windows Agent Monitor runtime lifecycle on top of <see cref="OpenUUBridge"/>:
/// configures Host opt-in Agent handshake, connects dedicated Observer sessions (including Coding mode),
/// polls runtime status/grants every 1s, decodes projection frames (tags 15 &amp; 16), and performs
/// grant approval/revocation without touching upstream viewer sessions.
/// </summary>
public sealed class AgentMonitorRuntimeCoordinator : IDisposable
{
    private const ulong SubscriptionTtlMs = 12UL * 3_600_000UL;

    private readonly OpenUUBridge _hostBridge;
    private readonly AgentMonitorPanelModel _model;
    private readonly string? _customConfigDir;
    private readonly Func<WanConfigModel> _wanConfigProvider;

    private OpenUUBridge? _observerBridge;
    private AgentMonitorMultiSourceCollector? _hostCollector;
    private DispatcherTimer? _pollTimer;
    private bool _started;
    private bool _didSendObserverSubscription;
    private bool _didRequestObserverApprovalGrant;
    private bool _lastHostAuthorized;
    private long _lastHostPollTickMs;
    private int _hostPollInFlight;
    private string? _codingModeDeviceId;

    public AgentMonitorRuntimeCoordinator(
        OpenUUBridge hostBridge,
        AgentMonitorPanelModel model,
        Func<WanConfigModel> wanConfigProvider,
        string? customConfigDir = null
    )
    {
        _hostBridge = hostBridge;
        _model = model;
        _wanConfigProvider = wanConfigProvider;
        _customConfigDir = customConfigDir;
    }

    public void Start()
    {
        if (_started) return;
        _started = true;

        _hostCollector ??= new AgentMonitorMultiSourceCollector(
            streamId: "win-host-projection",
            hostAlias: Environment.MachineName,
            customConfigDir: _customConfigDir
        );
        _hostCollector.RequestForcedSnapshot();
        _hostBridge.AgentConfigureHost(true, HandleHostAgentFrame);
        StartPolling();
        RefreshRuntimeState();
    }

    public void RequestForcedHostSnapshot()
    {
        _hostCollector?.RequestForcedSnapshot();
    }

    public void Stop()
    {
        if (!_started) return;
        _started = false;

        _pollTimer?.Stop();
        _pollTimer = null;

        try { _hostBridge.AgentConfigureHost(false, null); } catch { }
        DisconnectObserverInternal();
    }

    public AgentMonitorRuntimeActionResult StartCodingObserver(
        string deviceId,
        string target,
        ushort port,
        string pin
    )
    {
        if (!_started) Start();
        string cleanTarget = (target ?? "").Trim();
        if (string.IsNullOrEmpty(cleanTarget))
            return AgentMonitorRuntimeActionResult.Fail("设备目标地址为空，无法启动 Coding 模式。");

        string subId = $"coding-mode:{Guid.NewGuid().ToString("N")[..16]}";
        _codingModeDeviceId = deviceId;
        return ConnectObserver(cleanTarget, port, pin, subId);
    }

    public AgentMonitorRuntimeActionResult ConnectObserver(
        string target,
        ushort port,
        string pin,
        string? subscriptionId = null
    )
    {
        if (!_started) Start();
        string cleanTarget = (target ?? "").Trim();
        if (string.IsNullOrEmpty(cleanTarget))
            return AgentMonitorRuntimeActionResult.Fail("请输入目标主机地址或设备码。");

        DisconnectObserverInternal();

        try
        {
            var bridge = new OpenUUBridge(configDir: _customConfigDir);
            bridge.SetWanConfig(_wanConfigProvider());
            _observerBridge = bridge;
            _didSendObserverSubscription = false;
            _didRequestObserverApprovalGrant = false;

            string subId = string.IsNullOrWhiteSpace(subscriptionId)
                ? $"win-obs-{Guid.NewGuid().ToString("N")[..12]}"
                : subscriptionId.Trim();

            int rc = bridge.AgentConnectClient(
                cleanTarget,
                port == 0 ? (ushort)39481 : port,
                (pin ?? "").Trim(),
                subId,
                hostGeneration: 1,
                supportedSourcesMask: AgentMonitorSourceExtensions.AllSourcesMask,
                onFrame: HandleObserverAgentFrame,
                onStatus: HandleObserverStatus
            );

            if (rc != 0)
            {
                DisconnectObserverInternal();
                string msg = $"发起观察端连接失败（错误码 {rc}）。";
                _model.SetConnectionFeedback(msg);
                return AgentMonitorRuntimeActionResult.Fail(msg);
            }

            _model.SetConnectionFeedback($"正在连接观察端：{cleanTarget}…");
            RefreshRuntimeState();
            return AgentMonitorRuntimeActionResult.Ok("已发起 Agent 观察端连接。");
        }
        catch (Exception ex)
        {
            DisconnectObserverInternal();
            string msg = $"观察端连接异常：{ex.Message}";
            _model.SetConnectionFeedback(msg);
            return AgentMonitorRuntimeActionResult.Fail(msg);
        }
    }

    public AgentMonitorRuntimeActionResult DisconnectObserver()
    {
        DisconnectObserverInternal();
        _model.SetConnectionFeedback("已断开观察端连接。");
        RefreshRuntimeState();
        return AgentMonitorRuntimeActionResult.Ok("已断开观察端。");
    }

    public AgentMonitorRuntimeActionResult RefreshRuntimeState()
    {
        var hostStatus = DecodeStatus(_hostBridge.AgentStatusJson());
        var obsStatus = _observerBridge != null ? DecodeStatus(_observerBridge.AgentStatusJson()) : null;
        var pendingSub = DecodePendingSubscription(_hostBridge.AgentPendingSubscriptionJson());
        if (pendingSub != null && !pendingSub.Pending)
            pendingSub = null;

        var pendingApproval = DecodePendingApprovalGrant(_hostBridge.AgentPendingApprovalGrantJson());
        if (pendingApproval != null && !pendingApproval.Pending)
            pendingApproval = null;

        // Auto-approve Coding-mode subscription on Host if bound to active viewer session
        if (pendingSub is { Pending: true, CodingMode: true })
        {
            int rc = _hostBridge.AgentApproveCodingGrant();
            if (rc == 0)
            {
                OpenUULogger.Shared.Info("AGENT", "host_coding_grant_auto_approved");
                pendingSub = null;
            }
        }

        // Auto-approve Coding-mode approval grant on Host when bound to active viewer session
        if (pendingApproval is { Pending: true })
        {
            int rc = _hostBridge.AgentApproveCodingApprovalGrant();
            if (rc == 0)
            {
                OpenUULogger.Shared.Info("AGENT", "host_coding_approval_grant_auto_approved");
                pendingApproval = null;
            }
        }

        // Auto-send Observer subscription request once HelloAck is accepted
        if (_observerBridge != null &&
            obsStatus is { Connected: true, HelloAckAccepted: true, Authorized: false } &&
            !_didSendObserverSubscription)
        {
            int rc = _observerBridge.AgentRequestSubscription(
                AgentMonitorSourceExtensions.AllSourcesMask,
                SubscriptionTtlMs
            );
            if (rc == 0)
                _didSendObserverSubscription = true;
        }

        // Auto-accept Host Hello when received from an authenticated peer
        if (hostStatus is { Connected: true, HelloReceived: true, HelloAckAccepted: false })
        {
            _hostBridge.AgentAcceptHello(true, AgentMonitorSourceExtensions.AllSourcesMask, null);
        }

        var grants = new List<AgentMonitorAuthorization>();
        grants.AddRange(DecodeGrants(_hostBridge.AgentGrantsJson(), isObserver: false));
        if (_observerBridge != null)
            grants.AddRange(DecodeGrants(_observerBridge.AgentGrantsJson(), isObserver: true));

        _model.UpdateRuntimeStatus(hostStatus, obsStatus, pendingSub, grants, pendingApproval);
        RequestOrRenewApprovalGrantIfNeeded(obsStatus);
        MaybeTriggerHostSnapshotPublish(hostStatus);
        return AgentMonitorRuntimeActionResult.Ok("已刷新运行时状态。");
    }

    public AgentMonitorRuntimeActionResult ApprovePendingSubscription(AgentMonitorPendingSubscription pending)
    {
        int rc = _hostBridge.AgentApproveGrant();
        RefreshRuntimeState();
        return rc == 0
            ? AgentMonitorRuntimeActionResult.Ok($"已批准 {pending.SubjectAlias} 的监控订阅。")
            : AgentMonitorRuntimeActionResult.Fail($"批准订阅失败（错误码 {rc}）。");
    }

    public AgentMonitorRuntimeActionResult RejectPendingSubscription(AgentMonitorPendingSubscription pending)
    {
        int rc = _hostBridge.AgentRejectGrant("user_denied");
        RefreshRuntimeState();
        return rc == 0
            ? AgentMonitorRuntimeActionResult.Ok($"已拒绝 {pending.SubjectAlias} 的监控订阅。")
            : AgentMonitorRuntimeActionResult.Fail($"拒绝订阅失败（错误码 {rc}）。");
    }

    public AgentMonitorRuntimeActionResult ApprovePendingApprovalGrant(AgentMonitorPendingApprovalGrant pending)
    {
        int rc = _hostBridge.AgentApproveApprovalGrant();
        RefreshRuntimeState();
        return rc == 0
            ? AgentMonitorRuntimeActionResult.Ok($"已批准 {pending.SubjectAlias} 的远程审批授权。")
            : AgentMonitorRuntimeActionResult.Fail($"批准远程审批授权失败（错误码 {rc}）。");
    }

    public AgentMonitorRuntimeActionResult RejectPendingApprovalGrant(AgentMonitorPendingApprovalGrant pending)
    {
        int rc = _hostBridge.AgentRejectApprovalGrant("user_denied");
        RefreshRuntimeState();
        return rc == 0
            ? AgentMonitorRuntimeActionResult.Ok($"已拒绝 {pending.SubjectAlias} 的远程审批授权。")
            : AgentMonitorRuntimeActionResult.Fail($"拒绝远程审批授权失败（错误码 {rc}）。");
    }

    public AgentMonitorRuntimeActionResult RequestObserverApprovalGrant(ulong ttlMs = SubscriptionTtlMs)
    {
        if (_observerBridge == null)
            return AgentMonitorRuntimeActionResult.Fail("观察端尚未连接，无法申请远程审批权限。");
        int rc = _observerBridge.AgentRequestApprovalGrant(ttlMs == 0 ? SubscriptionTtlMs : ttlMs);
        if (rc == 0)
            _didRequestObserverApprovalGrant = true;
        RefreshRuntimeState();
        return rc == 0
            ? AgentMonitorRuntimeActionResult.Ok("已向被控端发起远程审批授权请求。")
            : AgentMonitorRuntimeActionResult.Fail($"申请远程审批权限失败（错误码 {rc}）。");
    }

    public AgentMonitorRuntimeActionResult SendApprovalDecision(AgentMonitorApprovalDecisionPayload payload)
    {
        if (_observerBridge == null)
            return AgentMonitorRuntimeActionResult.Fail("观察端未连接，无法发送审批决定。");
        int rc = _observerBridge.AgentSendApprovalDecisionJson(payload.EncodeJson());
        return rc == 0
            ? AgentMonitorRuntimeActionResult.Ok("已提交审批决定，等待被控端确认。")
            : AgentMonitorRuntimeActionResult.Fail($"发送审批决定失败（错误码 {rc}）。");
    }

    private void RequestOrRenewApprovalGrantIfNeeded(AgentMonitorRuntimeStatus? obsStatus)
    {
        if (_observerBridge == null || _codingModeDeviceId == null || obsStatus == null) return;
        if (!obsStatus.Connected || !obsStatus.LogicalOpen || !obsStatus.Authorized) return;

        string peerId = !string.IsNullOrWhiteSpace(obsStatus.PeerDeviceId)
            ? obsStatus.PeerDeviceId!.Trim()
            : _codingModeDeviceId;
        if (!_model.IsRemoteApprovalEnabled(peerId)) return;

        if (_model.ActiveApprovalGrant is { } active)
        {
            double remainingSec = (active.ExpiresAt - _model.ReferenceTime).TotalSeconds;
            if (remainingSec <= 7200)
            {
                int rc = _observerBridge.AgentRequestApprovalGrant(SubscriptionTtlMs);
                if (rc == 0)
                    OpenUULogger.Shared.Info("AGENT", "win_observer_approval_grant_renewed");
            }
            return;
        }

        if (!_didRequestObserverApprovalGrant && _model.CanRequestObserverApprovalGrant)
        {
            _didRequestObserverApprovalGrant = true;
            int rc = _observerBridge.AgentRequestApprovalGrant(SubscriptionTtlMs);
            if (rc == 0)
            {
                OpenUULogger.Shared.Info("AGENT", "win_observer_approval_grant_requested");
            }
            else
            {
                _didRequestObserverApprovalGrant = false;
            }
        }
    }

    public AgentMonitorRuntimeActionResult RevokeAuthorization(AgentMonitorAuthorization auth)
    {
        var bridge = auth.IsObserverRole ? _observerBridge : _hostBridge;
        if (bridge == null)
            return AgentMonitorRuntimeActionResult.Fail("对应运行时未连接，无法撤销。");

        int rc = bridge.AgentRevokeGrant(auth.Id, (uint)Math.Max(1, auth.Revision), "user_revoked");
        RefreshRuntimeState();
        return rc == 0
            ? AgentMonitorRuntimeActionResult.Ok("已撤销该设备授权。")
            : AgentMonitorRuntimeActionResult.Fail($"撤销授权失败（错误码 {rc}）。");
    }

    private void StartPolling()
    {
        _pollTimer?.Stop();
        var dispatcher = System.Windows.Application.Current?.Dispatcher;
        if (dispatcher == null) return;
        _pollTimer = new DispatcherTimer(DispatcherPriority.Background, dispatcher)
        {
            Interval = TimeSpan.FromSeconds(1)
        };
        _pollTimer.Tick += (_, _) =>
        {
            if (!_started) return;
            RefreshRuntimeState();
        };
        _pollTimer.Start();
    }

    private void DisconnectObserverInternal()
    {
        _didSendObserverSubscription = false;
        _didRequestObserverApprovalGrant = false;
        _codingModeDeviceId = null;
        if (_observerBridge != null)
        {
            try { _observerBridge.AgentDisconnect(); } catch { }
            try { _observerBridge.Dispose(); } catch { }
            _observerBridge = null;
        }
    }

    private void MaybeTriggerHostSnapshotPublish(AgentMonitorRuntimeStatus? hostStatus)
    {
        bool hostReady = _started
            && hostStatus is { HostAgentEnabled: true, Connected: true, LogicalOpen: true, Authorized: true };
        if (!hostReady)
        {
            _lastHostAuthorized = false;
            return;
        }

        if (!_lastHostAuthorized)
        {
            _lastHostAuthorized = true;
            _hostCollector?.RequestForcedSnapshot();
        }

        long nowTick = Environment.TickCount64;
        if (nowTick - _lastHostPollTickMs < 2000) return;
        if (Interlocked.CompareExchange(ref _hostPollInFlight, 1, 0) != 0) return;
        _lastHostPollTickMs = nowTick;

        bool allowTitles = _model.AllowToolDisplayTitlesPreference;
        bool hideTitles = _model.HideSessionTitlesPreference;
        var collector = _hostCollector;
        if (collector == null)
        {
            Interlocked.Exchange(ref _hostPollInFlight, 0);
            return;
        }

        _ = Task.Run(() =>
        {
            try
            {
                string? json = collector.PollSnapshotJson(
                    includeMetadata: true,
                    allowToolDisplayTitles: allowTitles,
                    hideSessionTitles: hideTitles
                );
                if (!string.IsNullOrEmpty(json))
                {
                    int rc = _hostBridge.AgentSendProjectionSnapshotJson(json);
                    if (rc != 0)
                        OpenUULogger.Shared.Warn("AGENT", $"win_host_publish_snapshot_rc={rc}");
                }
            }
            catch (Exception ex)
            {
                OpenUULogger.Shared.Warn("AGENT", $"win_host_collect_error: {ex.Message}");
            }
            finally
            {
                Interlocked.Exchange(ref _hostPollInFlight, 0);
            }
        });
    }

    private void HandleHostAgentFrame(string frameJson)
    {
        AgentMonitorFrameEnvelope? env = null;
        try { env = JsonSerializer.Deserialize<AgentMonitorFrameEnvelope>(frameJson); }
        catch { }

        if (env is { FrameTag: 22 } && !string.IsNullOrWhiteSpace(env.FrameProtobufB64))
        {
            try
            {
                byte[] bytes = Convert.FromBase64String(env.FrameProtobufB64);
                string? decoded = OpenUUBridge.AgentDecodeApprovalFrameJson(22, bytes);
                if (!string.IsNullOrWhiteSpace(decoded))
                {
                    string? resolution = _hostBridge.AgentResolveApprovalDecisionJson(decoded);
                    OpenUULogger.Shared.Info("AGENT", $"win_host_approval_decision_resolved hasRes={!string.IsNullOrEmpty(resolution)}");
                }
            }
            catch (Exception ex)
            {
                OpenUULogger.Shared.Warn("AGENT", $"win_host_approval_decision_error: {ex.Message}");
            }
        }

        System.Windows.Application.Current?.Dispatcher.BeginInvoke(() =>
        {
            if (!_started) return;
            RefreshRuntimeState();
        });
    }

    private void HandleObserverAgentFrame(string frameJson)
    {
        AgentMonitorFrameEnvelope? env;
        try { env = JsonSerializer.Deserialize<AgentMonitorFrameEnvelope>(frameJson); }
        catch { return; }
        if (env == null) return;

        System.Windows.Application.Current?.Dispatcher.BeginInvoke(() =>
        {
            if (!_started) return;
            if (env.FrameTag == 15 || env.FrameTag == 16)
            {
                var status = _model.ObserverRuntimeStatus;
                string hostAlias = !string.IsNullOrWhiteSpace(status?.PeerDeviceId)
                    ? AgentMonitorRuntimeAlias.Host(status!.PeerDeviceId)
                    : "远端主机";
                string authId = status?.GrantId ?? "";
                int authRev = status?.GrantRevision ?? 1;

                var (snap, delta) = AgentMonitorProjectionWireDecoder.DecodeFromFrame(
                    env,
                    hostAlias,
                    authId,
                    authRev
                );
                if (snap != null)
                {
                    _model.ApplySnapshot(snap);
                    OpenUULogger.Shared.Debug("AGENT", $"win_observer_snapshot tasks={snap.Tasks.Count}");
                }
                else if (delta != null)
                {
                    _model.ApplyDelta(delta);
                    OpenUULogger.Shared.Debug("AGENT", $"win_observer_delta upserted={delta.Upserted.Count}");
                }
            }
            else if (env.FrameTag == 21)
            {
                var req = AgentMonitorApprovalWireDecoder.DecodeRequestFrame(env);
                if (req != null)
                {
                    var status = _model.ObserverRuntimeStatus;
                    string? peerId = status?.PeerDeviceId?.Trim();
                    string hostKey = !string.IsNullOrWhiteSpace(peerId)
                        ? AgentMonitorRuntimeAlias.Host(peerId)
                        : "远端主机";
                    _model.ApplyApprovalRequest(req, hostKey, peerId);
                    OpenUULogger.Shared.Info("AGENT", $"win_observer_approval_request id={req.ApprovalId}");
                }
            }
            else if (env.FrameTag == 23)
            {
                var res = AgentMonitorApprovalWireDecoder.DecodeResultFrame(env);
                if (res != null)
                {
                    _model.ApplyApprovalResult(res);
                    OpenUULogger.Shared.Info("AGENT", $"win_observer_approval_result id={res.ApprovalId} status={res.Status}");
                }
            }
            else if (env.FrameTag == 24)
            {
                var wd = AgentMonitorApprovalWireDecoder.DecodeWithdrawFrame(env);
                if (wd != null)
                {
                    _model.ApplyApprovalWithdraw(wd.Value.ApprovalId, wd.Value.Revision, wd.Value.ReasonCode);
                    OpenUULogger.Shared.Info("AGENT", $"win_observer_approval_withdraw id={wd.Value.ApprovalId}");
                }
            }
            else
            {
                RefreshRuntimeState();
            }
        });
    }

    private void HandleObserverStatus(string status)
    {
        System.Windows.Application.Current?.Dispatcher.BeginInvoke(() =>
        {
            if (!_started) return;
            OpenUULogger.Shared.Info("AGENT", $"observer_status: {status}");
            _model.SetConnectionFeedback(status);
            RefreshRuntimeState();
        });
    }

    private static AgentMonitorRuntimeStatus? DecodeStatus(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return null;
        try { return JsonSerializer.Deserialize<AgentMonitorRuntimeStatus>(json); }
        catch { return null; }
    }

    private static AgentMonitorPendingSubscription? DecodePendingSubscription(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return null;
        try { return JsonSerializer.Deserialize<AgentMonitorPendingSubscription>(json); }
        catch { return null; }
    }

    private static AgentMonitorPendingApprovalGrant? DecodePendingApprovalGrant(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return null;
        try { return JsonSerializer.Deserialize<AgentMonitorPendingApprovalGrant>(json); }
        catch { return null; }
    }

    private static List<AgentMonitorAuthorization> DecodeGrants(string? json, bool isObserver)
    {
        var list = new List<AgentMonitorAuthorization>();
        if (string.IsNullOrWhiteSpace(json)) return list;
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (!doc.RootElement.TryGetProperty("grants", out var arr) || arr.ValueKind != JsonValueKind.Array)
                return list;
            foreach (var el in arr.EnumerateArray())
            {
                string grantId = el.TryGetProperty("grant_id", out var gid) ? (gid.GetString() ?? "") : "";
                string issuer = el.TryGetProperty("issuer_device_id", out var iss) ? (iss.GetString() ?? "") : "";
                string subject = el.TryGetProperty("subject_device_id", out var sub) ? (sub.GetString() ?? "") : "";
                string dir = el.TryGetProperty("direction", out var d) ? (d.GetString() ?? "host_to_observer") : "host_to_observer";
                string purpose = el.TryGetProperty("purpose", out var p) ? (p.GetString() ?? "status_projection") : "status_projection";
                int rev = el.TryGetProperty("revision", out var r) && r.TryGetInt32(out int rv) ? rv : 1;
                long issuedMs = el.TryGetProperty("issued_at_ms", out var im) && im.TryGetInt64(out long imv) ? imv : 0;
                long expiresMs = el.TryGetProperty("expires_at_ms", out var em) && em.TryGetInt64(out long emv) ? emv : 0;
                string status = el.TryGetProperty("status", out var st) ? (st.GetString() ?? "active") : "active";
                long? revokedMs = el.TryGetProperty("revoked_at_ms", out var rm) && rm.ValueKind == JsonValueKind.Number && rm.TryGetInt64(out long rmv) ? rmv : null;
                string? revokeReason = el.TryGetProperty("revoke_reason", out var rr) && rr.ValueKind == JsonValueKind.String ? rr.GetString() : null;

                var scopes = new List<string>();
                if (el.TryGetProperty("scopes", out var sc) && sc.ValueKind == JsonValueKind.Array)
                {
                    foreach (var s in sc.EnumerateArray())
                    {
                        if (s.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(s.GetString()))
                            scopes.Add(s.GetString()!);
                    }
                }

                string hostDev = isObserver ? issuer : subject;
                list.Add(new AgentMonitorAuthorization
                {
                    Id = grantId,
                    HostAlias = AgentMonitorRuntimeAlias.Host(hostDev),
                    HostDeviceId = hostDev,
                    SubjectDeviceId = subject,
                    Direction = dir,
                    Purpose = purpose,
                    Revision = rev,
                    IssuedAt = issuedMs > 0 ? DateTimeOffset.FromUnixTimeMilliseconds(issuedMs) : DateTimeOffset.UtcNow,
                    ExpiresAt = expiresMs > 0 ? DateTimeOffset.FromUnixTimeMilliseconds(expiresMs) : DateTimeOffset.UtcNow.AddHours(12),
                    Scopes = scopes,
                    Status = status,
                    RevokedAt = revokedMs.HasValue ? DateTimeOffset.FromUnixTimeMilliseconds(revokedMs.Value) : null,
                    RevokeReason = revokeReason,
                    IsObserverRole = isObserver
                });
            }
        }
        catch
        {
        }
        return list;
    }

    public void Dispose() => Stop();
}
