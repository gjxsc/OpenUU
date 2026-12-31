#ifndef OPENUU_CORE_H
#define OPENUU_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct OpenUURuntime OpenUURuntime;

/// Callback invoked when a control message arrives (serialized as UTF-8 JSON for easy Swift Codable decoding).
typedef void (*OpenUUControlCallback)(void *user_ctx, const char *event_json);

/// Callback invoked with an Agent Monitor frame envelope as UTF-8 JSON:
/// {"protocol_version":1,"frame_id":"...","sequence":1,"subscription_id":"...",
///  "frame_tag":10,"frame_protobuf_b64":"..."}.
/// `frame_tag` matches the protobuf `AgentMonitorEnvelope.frame` oneof tags 10..20.
/// `frame_json` is only valid during the callback; copy it immediately if needed.
/// Callbacks may run on Tokio worker threads, not the thread that called the FFI.
/// For observer sessions, `user_ctx` must stay valid until `openuu_runtime_destroy`
/// returns; destroy waits for Agent callbacks already in flight before returning.
/// For host callbacks, it must stay valid until
/// `openuu_agent_configure_host(rt, false, NULL, NULL)` returns (or runtime destroy).
/// Callbacks must not block waiting on the thread that is calling
/// `openuu_agent_disconnect`, `openuu_agent_configure_host`,
/// `openuu_agent_connect_client`, or `openuu_runtime_destroy`, because those
/// calls may wait for in-flight callbacks to drain. Do not call
/// `openuu_runtime_destroy` from inside a callback.
typedef void (*OpenUUAgentFrameCallback)(void *user_ctx, const char *frame_json);

/// Callback invoked when a hardware-encoded video frame arrives.
/// Pointer `data` is only valid during the callback; copy or wrap immediately.
typedef void (*OpenUUVideoCallback)(
    void *user_ctx,
    uint8_t codec,
    uint8_t flags,
    uint32_t window_id,
    uint64_t timestamp_us,
    uint16_t width,
    uint16_t height,
    const uint8_t *data,
    size_t data_len
);

/// Callback invoked on connection state changes (UTF-8 status message).
typedef void (*OpenUUStatusCallback)(void *user_ctx, const char *status);

/// Callback invoked when an encoded audio frame arrives (`StreamType::Audio` = 0x02).
/// `codec`: 1 = PCM S16LE, 2 = Opus, 3 = AAC-LC.
/// Pointer `data` is only valid during the callback; copy immediately.
typedef void (*OpenUUAudioCallback)(
    void *user_ctx,
    uint8_t codec,
    uint8_t flags,
    uint8_t channels,
    uint32_t sample_rate,
    uint64_t timestamp_us,
    const uint8_t *data,
    size_t data_len
);

/// Initialize Android TLS certificate verification (`rustls-platform-verifier`) with JNIEnv* and Android Context.
/// Must be called before any TLS / HTTPS / Iroh WAN calls on Android. No-op (returns 0) on non-Android platforms.
int32_t openuu_init_android_tls(void *jni_env, void *app_context);

/// Configure process-wide config and cache directories (recommended on iOS/Android sandboxes).
/// Passing NULL or empty string clears the respective override. Returns 0 on success.
int32_t openuu_set_app_dirs(const char *config_dir, const char *cache_dir);

OpenUURuntime *openuu_runtime_create(const char *device_name);

/// Create a OpenUURuntime using an explicit `config_dir` for `identity.json` (falls back to default if NULL/empty).
OpenUURuntime *openuu_runtime_create_with_dir(const char *device_name, const char *config_dir);

void openuu_runtime_destroy(OpenUURuntime *rt);

/// Start Host QUIC server + mDNS advertisement.
/// Returns the bound UDP port (>0) on success, or 0 on failure.
/// Writes the 6-digit pairing PIN into `out_pin_buf` (must be >= 7 bytes).
uint16_t openuu_start_host(
    OpenUURuntime *rt,
    uint16_t bind_port,
    char *out_pin_buf,
    size_t out_pin_buf_len,
    OpenUUControlCallback on_control,
    OpenUUVideoCallback on_video,
    OpenUUStatusCallback on_status,
    void *user_ctx
);

/// Start browsing for OpenUU Hosts on the LAN via mDNS.
int32_t openuu_start_discovery(OpenUURuntime *rt);

/// Toggle background UI-idle state (e.g. when all desktop user windows are closed).
/// When `is_idle == true`, active LAN mDNS query browsing stops (shutting down the user-space
/// mDNS daemon completely if Host advertisement is not active) and any unused prewarmed
/// relay `iroh::Endpoint` sleeps after a 60s grace period (#55). Active Host listeners and
/// live Client sessions are never interrupted.
int32_t openuu_set_background_idle(OpenUURuntime *rt, bool is_idle);

/// Returns a newly allocated JSON array of discovered peers. Caller must free with `openuu_free_string`.
char *openuu_list_peers_json(OpenUURuntime *rt);

/// Connect as Client to a Host at `host_ip:port` using `pin`. Returns 0 on success.
int32_t openuu_connect_client(
    OpenUURuntime *rt,
    const char *host_ip,
    uint16_t port,
    const char *pin,
    OpenUUControlCallback on_control,
    OpenUUVideoCallback on_video,
    OpenUUStatusCallback on_status,
    void *user_ctx
);

// Mobile / HarmonyOS system Tailscale routing: 0 off, 1 automatic, 2 Tailscale only.
#if defined(__ANDROID__) || defined(__OHOS__) || defined(__linux__) || defined(__ENVIRONMENT_IPHONE_OS_VERSION_MIN_REQUIRED__) || defined(__ENVIRONMENT_IPHONE_SIMULATOR_VERSION_MIN_REQUIRED__)
int32_t openuu_set_mobile_tailscale(uint8_t mode);
#endif
/// Smart 5-layer cascading connect: accepts a 9-digit device code ("839 201 475"), a `openuu://` ticket,
/// a TrustedPeer `device_id`/`endpoint_id`, or `host[:port]` (IPv4 / IPv6 / DDNS domain).
/// Automatically cascades: LAN mDNS -> Global IPv6 / STUN P2P -> Self-hosted HK Relay -> Public n0 Fallback.
#ifdef __APPLE__
int32_t openuu_set_tailscale_json(const char *json);
#endif
int32_t openuu_connect_smart(
    OpenUURuntime *rt,
    const char *target,
    uint16_t default_port,
    const char *pin,
    OpenUUControlCallback on_control,
    OpenUUVideoCallback on_video,
    OpenUUStatusCallback on_status,
    void *user_ctx
);

/// Notify the runtime that the OS network changed (e.g. Wi-Fi <-> Cellular / VPN switch)
/// so idle cached client iroh endpoints are invalidated and active endpoints re-probe.
void openuu_notify_network_change(OpenUURuntime *rt);

/// Returns JSON snapshot of local identity, 9-digit device code, live `openuu://` ticket, WAN config, and trusted peers.
/// Caller must free with `openuu_free_string`.
char *openuu_get_identity_json(OpenUURuntime *rt);

/// Updates and persists WAN configuration (`coord_url`, `relay_url`, `enable_public_fallback`, `allow_insecure_tls`).
int32_t openuu_set_wan_config_json(OpenUURuntime *rt, const char *wan_json);

/// Removes a trusted peer by `device_id` (revoking passwordless reconnect). Returns 0 if removed.
int32_t openuu_remove_trusted_peer(OpenUURuntime *rt, const char *device_id);

/// Enables or disables Host-side "always require access PIN" mode (disabling passwordless trusted-peer bypass).
/// Persisted in `identity.json`. Returns 0 on success.
int32_t openuu_set_require_pin_always(OpenUURuntime *rt, bool require_pin_always);

/// Updates and persists Host-side remote file manager & remote terminal policy in `identity.json`
/// and applies it immediately to any active Host session.
/// Pass NULL or empty string for `remote_files_root` to allow full user filesystem access.
int32_t openuu_set_remote_tool_policy(
    OpenUURuntime *rt,
    bool allow_remote_files,
    bool allow_remote_terminal,
    const char *remote_files_root
);

/// Revokes inbound passwordless authorization (`allow_inbound`) for all trusted peers on this Host.
/// Returns the number of revoked peers (>= 0) on success, or negative on error.
int32_t openuu_revoke_all_inbound_trust(OpenUURuntime *rt);

/// Sets whether subsequent client connects on this runtime request an ephemeral session (`no_trust = true`),
/// instructing the Host not to grant/use passwordless inbound trust and skipping client-side `trusted_peers` persistence.
int32_t openuu_set_client_no_trust(OpenUURuntime *rt, bool no_trust);

/// Generates a fresh pairing code (6-digit numeric if `strong_alphanumeric == false`, 8-char alphanumeric if `true`).
/// Caller must free with `openuu_free_string`.
char *openuu_generate_access_code(bool strong_alphanumeric);

/// Asynchronously probes online status of saved devices (`[{"id":"...","target":"..."}]`).
/// Invokes `on_result(user_ctx, results_json)` when finished.
int32_t openuu_probe_devices_online(
    OpenUURuntime *rt,
    const char *queries_json,
    OpenUUStatusCallback on_result,
    void *user_ctx
);

/// Disconnect current active session (Host client or Client connection).
void openuu_disconnect(OpenUURuntime *rt);

/// Enable or disable the opt-in Agent Monitor handshake capability on this Host
/// runtime and register the frame callback for Agent-only client connections.
/// This does not change the original viewer/remote-control session or defaults.
/// Enabling with a new callback drains the previous host callback first.
/// Disabling also closes any active Agent Monitor observer session and, after
/// returning, will not invoke the previous host frame callback again (unless
/// disable was called re-entrantly from inside that callback).
int32_t openuu_agent_configure_host(
    OpenUURuntime *rt,
    bool enabled,
    OpenUUAgentFrameCallback on_frame,
    void *user_ctx
);

/// Connect a separate Agent Monitor logical session using the existing OpenUU
/// target resolution and path selection. This never replaces or occupies the
/// original viewer `active_session`. `supported_sources_mask` uses bits 0..13
/// (bit0=Codex, bit1=Orca, bit2=Claude, bit3=Antigravity, bit4=ZCode,
/// bit5=MiniMax Code, bit6=Kimi Code, bit7=Cursor, bit8=DeepSeek Harness,
/// bit9=WorkBuddy, bit10=CodeBuddy, bit11=TRAE, bit12=T3 Code, bit13=Gemini;
/// valid mask bits 0x3FFF).
/// `on_frame`/`user_ctx` belong to this Agent session only; `user_ctx` must
/// remain valid until `openuu_runtime_destroy` returns. The same lifetime
/// applies to `on_status` and its `user_ctx` for this Agent connection.
int32_t openuu_agent_connect_client(
    OpenUURuntime *rt,
    const char *target,
    uint16_t default_port,
    const char *pin,
    const char *subscription_id,
    uint32_t host_generation,
    uint32_t supported_sources_mask,
    OpenUUAgentFrameCallback on_frame,
    OpenUUStatusCallback on_status,
    void *user_ctx
);

/// Answer the pending Agent Monitor Hello on this Host runtime with a
/// HelloAck queued on the Session's single ordered Agent writer.
/// `supported_sources_mask` uses bits 0..13: 1=Codex, 2=Orca, 4=Claude,
/// 8=Antigravity, 16=ZCode, 32=MiniMax Code, 64=Kimi Code, 128=Cursor,
/// 256=DeepSeek Harness, 512=WorkBuddy, 1024=CodeBuddy, 2048=TRAE,
/// 4096=T3 Code, 8192=Gemini (valid mask bits 0x3FFF).
/// `reason_code` is required when `accepted` is false (NULL/empty defaults to
/// `user_denied`); it is ignored when accepting.
/// On acceptance, persisted local revocation records are queued after the
/// accepted HelloAck. If HelloAck was already queued but revocation replay
/// failed, retrying the same accepted answer retries replay without sending a
/// second HelloAck. Retrying with the same `accepted` boolean but a different
/// reason code or supported-sources set is a conflict, not an idempotent retry.
/// Returns 0 on success or when the identical answer was already sent, -1 for
/// a null runtime, -2 for invalid UTF-8 reason_code, -3 when no Agent Host
/// session or outbox is attached, -4 for an invalid reason_code or a
/// conflicting answer after a previous HelloAck, -5 when the bounded Agent
/// outbox is full, -6 when this is not an open Host session or no Hello has
/// been received. A non-zero replay error (-3/-5/-7) can be returned after the
/// accepted HelloAck was queued; retry the identical call to retry replay.
int32_t openuu_agent_accept_hello(
    OpenUURuntime *rt,
    bool accepted,
    uint32_t supported_sources_mask,
    const char *reason_code
);

/// Queue a SubscriptionRequest on an authenticated Observer Agent session.
/// Rust derives `expected_revision` from persisted grants for the current
/// Host/Observer pair, fills scopes (`status.read` plus the source scopes from
/// `supported_sources_mask`, plus `metadata.read` when both sides negotiated
/// the R8 safe-metadata feature), generates the nonce, and enforces a 1..=24h
/// TTL.
/// Returns 0 on success, -1 for a null runtime, -3 when no Observer Agent
/// session is attached, -4 for an invalid TTL, -5 when the bounded Agent
/// outbox is full, -6 when the session is not an open authenticated Observer
/// session, the existing grant is revoked, or its host generation is stale,
/// or -7 for grant store errors.
int32_t openuu_agent_request_subscription(
    OpenUURuntime *rt,
    uint32_t supported_sources_mask,
    uint64_t ttl_ms
);

/// Returns a redacted JSON description of the Host's pending subscription
/// request: `{ "pending": bool, "subject_device_id": string,
/// "supported_sources_mask": number, "scopes": [string], "expected_revision":
/// number, "expires_at_ms": number|null, "direction": string, "purpose":
/// string, "coding_mode": bool }`. `coding_mode` is true only when the pending
/// request belongs to a Host Agent logical session whose bound subscription id
/// starts with `coding-mode:`; it is never a substitute for grant validation.
/// The request nonce is never included. Caller must free the
/// result with `openuu_free_string`. Returns NULL for a null runtime.
char *openuu_agent_pending_subscription_json(OpenUURuntime *rt);

/// Approve the pending authenticated Observer subscription request on this
/// Host runtime. The grant is validated, persisted in the runtime's
/// `agent-monitor.sqlite3`, installed in the Agent-only logical session, and
/// sent as an accepted SubscriptionGrant in queue order.
/// Returns 0 on success, -1 for a null runtime, -3 when no pending request is
/// attached or internal state is unavailable, -4 when the grant cannot be
/// installed/enqueued, -5 when the bounded Agent outbox is full, -6 for
/// authorization/revision/lifetime failures, or -7 when the grant store cannot
/// be opened or updated.
int32_t openuu_agent_approve_grant(OpenUURuntime *rt);

/// Approve the pending authenticated Observer subscription request on this
/// Host runtime ONLY when it is a Coding-mode request bound to the currently
/// connected original Viewer (remote-control) session:
///   - this runtime is the Host of an open Agent logical session with a
///     pending SubscriptionRequest;
///   - the logical session's bound subscription id starts with `coding-mode:`;
///   - the pending request's subject device id equals the authenticated Agent
///     observer peer device id;
///   - the runtime has an active INBOUND Host Viewer session whose
///     authenticated `peer_device_id` equals that same observer device id
///     (an outbound Client connection never qualifies).
/// It runs the exact same GrantEngine validation, persistence, logical grant
/// installation, and ordered outbox queueing as `openuu_agent_approve_grant`.
/// Any precondition mismatch returns -6 without clearing the pending request
/// or sending a grant, so manual approval/denial remains available. Other
/// return codes match `openuu_agent_approve_grant` (0 on success, -1 for a
/// null runtime, -3 when internal state/session/pending state is unavailable,
/// -4/-5/-6/-7 as documented on `openuu_agent_approve_grant`).
int32_t openuu_agent_approve_coding_grant(OpenUURuntime *rt);

/// Reject the pending Observer subscription request with a bounded reason
/// code (NULL or empty defaults to `user_denied`). Returns 0 on success,
/// -1 for invalid arguments, -3 when no pending request is attached, -4 for an
/// invalid reason code, or -6 when this runtime is not the Host.
int32_t openuu_agent_reject_grant(OpenUURuntime *rt, const char *reason_code);

/// Returns a redacted JSON description of the Host's pending native-action
/// approval subscription request:
/// `{ "pending": bool, "subject_device_id": string, "scopes": [string],
/// "expected_revision": number, "expires_at_ms": number|null,
/// "direction": string, "purpose": string, "host_generation": number }`.
/// The request nonce is never included. Caller must free the result with
/// `openuu_free_string`. Returns NULL for a null runtime.
char *openuu_agent_pending_approval_grant_json(OpenUURuntime *rt);

/// Queue a reverse `observer_to_host` `native_action` SubscriptionRequest on
/// an authenticated Observer Agent session. The request asks for exactly
/// `approval.decide` and `approval.read`, derives `expected_revision` from
/// persisted native-action grants for the current Host/Observer pair,
/// generates the nonce, and enforces a 1..=5min TTL. The native-action grant
/// is separate from the status-projection grant.
/// Returns 0 on success, -1 for a null runtime, -3 when no Observer Agent
/// session is attached, -4 for an invalid TTL or queue validation failure,
/// -5 when the bounded Agent outbox is full, -6 when the session is not an
/// open authenticated Observer session, the approval bridge feature was not
/// negotiated, the status projection grant is not active, or the existing
/// native-action grant is revoked/stale, or -7 for grant store errors.
int32_t openuu_agent_request_approval_grant(
    OpenUURuntime *rt,
    uint64_t ttl_ms
);

/// Approve the pending `observer_to_host` `native_action` SubscriptionRequest
/// on this Host runtime. The grant is validated, persisted, installed in the
/// Host logical session, and sent as an accepted SubscriptionGrant.
/// Returns 0 on success, -1 for a null runtime, -3 when no pending approval
/// request or session is available, -4 when the grant cannot be installed or
/// queued, -5 when the bounded Agent outbox is full, -6 for a wrong role,
/// missing approval bridge feature, or malformed/mismatched request, or -7 for
/// grant store errors.
int32_t openuu_agent_approve_approval_grant(OpenUURuntime *rt);

/// Auto-approve the pending `observer_to_host` `native_action`
/// SubscriptionRequest on this Host runtime when the controller already holds
/// an active Coding-mode OpenUU remote-control Viewer session matching the
/// exact same peer device identity.
int32_t openuu_agent_approve_coding_approval_grant(OpenUURuntime *rt);

/// Reject the pending `observer_to_host` `native_action` SubscriptionRequest
/// with a bounded reason code (NULL or empty defaults to `user_denied`).
/// Returns 0 on success, -1 for a null runtime, -2 for invalid UTF-8, -3 when
/// no pending approval request is attached, -4 for an invalid reason code or
/// queue validation failure, -5 when the outbox is full, or -6 when this
/// runtime is not the Host or the pending request is not a native-action
/// request.
int32_t openuu_agent_reject_approval_grant(
    OpenUURuntime *rt,
    const char *reason_code
);

/// Revoke a persisted Agent subscription by exact `grant_id` and
/// `expected_revision`. Persistence completes before the active Agent-only
/// session is closed, queued Agent frames are discarded, and an optional
/// best-effort SubscriptionRevoke is sent directly on the control path. The
/// outbox and active session are touched only when the revoked grant belongs
/// to the currently attached Agent logical session; the original viewer
/// session, clipboard, file transfer, trust, and Host service are never
/// touched. Returns 0 on success, -1 for null arguments or a zero revision,
/// -2 for invalid UTF-8, -3 when internal state is unavailable, -4 for invalid
/// grant id or reason code, -6 for missing/revision/expired/revoked grant
/// errors, or -7 for store errors.
int32_t openuu_agent_revoke_grant(
    OpenUURuntime *rt,
    const char *grant_id,
    uint32_t expected_revision,
    const char *reason_code
);

/// Returns JSON `{ "host_generation": N, "grants": [...] }` for all persisted
/// Agent grants. Caller must free with `openuu_free_string`.
char *openuu_agent_grants_json(OpenUURuntime *rt);

/// Send an approval request (frame tag 21) from the Host to the current
/// authenticated Observer from a strict JSON object with exactly:
///   `approval_id`, `task_id`, `turn_id`, `item_id` (protocol tokens),
///   `kind` (`command`, `file_change`, `permissions`, `other`),
///   `title` (1..=80 UTF-8 bytes without control characters),
///   `detail` (0..=2048 UTF-8 bytes; only `\n`/`\t` controls allowed), and
///   `ttl_ms` (1..=300000).
/// Rust supplies `revision=1`, `created_at_ms=now`, and `expires_at_ms`, then
/// records the pending request and queues it in session order. Requires an
/// open Host session, negotiated approval bridge feature, and an active
/// native-action grant containing `approval.read`. Approval payloads carry
/// only the explicit approval fields above, never conversation bodies, paths,
/// prompts, or tool output.
/// Returns 0 on success, -1 for a null runtime or JSON pointer, -2 for invalid
/// UTF-8, -3 when no Agent session is attached, -4 for malformed/oversized/
/// unsafe JSON or TTL/field validation failure, -5 when the bounded outbox is
/// full, -6 for role/feature/grant failures or a duplicate pending id, or -7
/// when the approval store is unavailable.
int32_t openuu_agent_send_approval_request_json(
    OpenUURuntime *rt,
    const char *request_json
);

/// Withdraw a pending Host approval request by exact `approval_id`.
/// `reason_code` is validated as a bounded reason code; NULL or empty defaults
/// to `user_withdrawn`. Requires an open Host session, negotiated approval
/// bridge feature, and an active native-action grant containing
/// `approval.read`. The request is marked withdrawn before the
/// ApprovalWithdraw frame (tag 24) is queued. A reserve or queue failure
/// restores the pending state and never auto-replays, while a successful
/// withdrawal is single-use and rejects later attempts.
/// Returns 0 on success, -1 for a null runtime or approval id, -2 for invalid
/// UTF-8, -3 when no matching approval exists, -4 for an invalid id, reason
/// code, or frame, -5 when the outbox is full, -6 for role/feature/grant,
/// expired, or already-resolved requests, or -7 when the approval store is
/// unavailable.
int32_t openuu_agent_withdraw_approval_json(
    OpenUURuntime *rt,
    const char *approval_id,
    const char *reason_code
);

/// Send an approval decision (frame tag 22) from the current authenticated
/// Observer for a received approval request. `decision_json` is a strict JSON
/// object with exactly `approval_id`, `expected_revision` (must be 1),
/// `choice` (`approve` or `deny`), and `idempotency_key` (16..=80 protocol
/// token characters). Rust supplies `decided_at_ms=now`, atomically checks the
/// received request state (pending, unexpired, matching revision, no previous
/// or conflicting decision), and queues the decision only once. Duplicate or
/// conflicting calls fail without retransmission. Queueing failure restores
/// the request to pending so an explicit retry remains possible. Requires an
/// open authenticated Observer session, negotiated approval bridge feature,
/// and an active native-action grant containing `approval.decide`.
/// Returns 0 on success, -1 for a null runtime or JSON pointer, -2 for invalid
/// UTF-8, -3 when no Agent session is attached, -4 for malformed or invalid
/// input, -5 when the outbox is full, -6 for role/feature/grant, stale,
/// expired, duplicate, or conflict failures, or -7 when the approval store is
/// unavailable.
int32_t openuu_agent_send_approval_decision_json(
    OpenUURuntime *rt,
    const char *decision_json
);

/// Decode a serialized ApprovalRequest, ApprovalDecision, ApprovalResult, or
/// ApprovalWithdraw protobuf frame (tags 21..24) into a newly allocated strict
/// JSON object:
///   `{ "frame_tag": 21, "approval_request": { "approval_id", "task_id",
///   "turn_id", "item_id", "kind", "title", "detail", "revision",
///   "created_at_ms", "expires_at_ms" } }`
///   `{ "frame_tag": 22, "approval_decision": { "approval_id",
///   "expected_revision", "choice", "idempotency_key", "decided_at_ms" } }`
///   `{ "frame_tag": 23, "approval_result": { "approval_id", "revision",
///   "choice", "status", "resolved_at_ms" } }`
///   `{ "frame_tag": 24, "approval_withdraw": { "approval_id", "revision",
///   "reason_code" } }`
/// Enum values are lowercase: kind `command`, `file_change`, `permissions`,
/// `other`; choice `approve`, `deny`; status `applied`,
/// `rejected_unauthorized`, `rejected_expired`, `rejected_stale`,
/// `rejected_duplicate`, `rejected_conflict`, `rejected_unavailable`,
/// `withdrawn`, `delivery_failed`.
/// Returns NULL for a tag other than 21..24, null payload with non-zero
/// length, payload larger than 64 KiB, protobuf or protocol validation
/// failure, or an unknown/unspecified enum. Performs no authorization. Caller
/// must free a non-NULL result with `openuu_free_string`.
char *openuu_agent_decode_approval_frame_json(
    uint32_t frame_tag,
    const uint8_t *frame_bytes,
    size_t frame_bytes_len
);

/// Resolve a decoded Observer ApprovalDecision on the Host and map it to a
/// definitive approval outcome. `decoded_decision_json` may be either the
/// decoded wrapper returned by `openuu_agent_decode_approval_frame_json` for
/// frame tag 22 or the bare `approval_decision` object, containing exactly
/// `approval_id`, `expected_revision`, `choice`, `idempotency_key`, and
/// `decided_at_ms`. The decision is checked against the pending Host approval
/// (peer identity, host generation, revision, expiry, single-use, and
/// conflict state) and the active native-action grant containing
/// `approval.read`. Only after the applied ApprovalResult frame (tag 23) is
/// successfully queued does the Host commit the request as `applied` and
/// return `{ "approval_id", "choice", "status": "applied", "resolved_at_ms" }`.
/// Queue failure returns `delivery_failed` and leaves the request pending for
/// an explicit retry. Rejections return the same four-field JSON with
/// `rejected_unauthorized`, `rejected_expired`, `rejected_stale`,
/// `rejected_duplicate`, or `rejected_conflict` without replaying or
/// overwriting an existing result. Returns NULL for invalid JSON/input, a
/// non-22 wrapper tag, missing Host session/role/feature, or unknown
/// `approval_id`. Caller must free a non-NULL result with
/// `openuu_free_string`.
char *openuu_agent_resolve_approval_decision_json(
    OpenUURuntime *rt,
    const char *decoded_decision_json
);

/// Send an Agent Monitor inner frame (serialized protobuf for the oneof member
/// selected by `frame_tag`, tags 10..24). Frames are queued in invocation order
/// on a single per-session writer. Returns 0 when accepted by that ordered queue,
/// or negative when no negotiated Agent logical session is attached, the session
/// is closed, validation fails, or the bounded in-memory queue (1024 pending
/// frames) is full. Authorization failures return -6; callers cannot bypass
/// one-time HelloAck semantics or persisted grants by sending frames through
/// this entry point: a repeated HelloAck returns 0 only for an identical
/// accepted/reason/sources payload, -4 for any conflicting payload, and
/// accepted HelloAck retries revocation replay on retry; accepted
/// SubscriptionGrant, SubscriptionRevoke, and ApprovalRequest/Decision/Result/
/// Withdraw (tags 21..24) are rejected; use the dedicated approval functions.
/// The queue is not persisted and is discarded when the Agent session is closed.
int32_t openuu_agent_send_frame(
    OpenUURuntime *rt,
    uint32_t frame_tag,
    const uint8_t *frame_bytes,
    size_t frame_bytes_len
);

/// Validate and send an Agent Monitor Snapshot frame (tag 15) from a JSON
/// object with exactly these fields:
///   `stream_id` (string), `watermark` (uint64), `earliest_replayable`
///   (uint64), `generated_at_ms` (uint64),
///   `sources` (array of `{ source, status, host_version, coverage,
///   confidence, observed_at_ms }`), and
///   `records` (array of `{ task_id, canonical_session_id, turn_id, source,
///   host_alias, project_alias, session_alias, phase, wait_reason,
///   confidence, coverage, observed_at_ms, updated_at_ms,
///   last_progress_at_ms, actionable, stale, project_label?, task_label? }`).
/// `project_label` and `task_label` are optional safe display labels. When
/// either is non-empty, the frame requires the negotiated R8 safe-metadata
/// feature and an active status-projection grant containing `metadata.read`.
/// Allowed source values: `codex`, `orca`, `claude`, `antigravity`, `zcode`,
/// `minimax_code`, `kimi_code`, `cursor`, `deepseek_harness`, `workbuddy`,
/// `codebuddy`, `trae`, `t3_code`, `gemini`. Allowed status values: `ok`, `degraded`,
/// `offline`, `unsupported`, `unknown`.
/// Allowed confidence values: `confirmed`, `reported`, `inferred`, `unknown`.
/// Allowed phase values: `loaded`, `running`, `waiting_approval`,
/// `waiting_input`, `background`, `completed`, `failed`, `cancelled`,
/// `limited`, `stopped_unconfirmed`, `unknown`. Allowed wait_reason values:
/// `unspecified`, `approval`, `user_input`, `network`, `host_limitation`,
/// `unknown`.
/// Unknown JSON fields, invalid enum values, unsafe/oversized labels, more
/// than 16 sources, more than 2048 records, more than 64 KiB of encoded
/// protobuf, or a frame rejected by Agent protocol validation return -4.
/// Returns -1 for a null runtime or JSON pointer. On success the Snapshot is
/// queued in invocation order with the same negotiated-session, grant,
/// role, and bounded-outbox checks as `openuu_agent_send_frame`; those return
/// codes (including -3, -5, -6, and -7) are forwarded unchanged.
int32_t openuu_agent_send_projection_snapshot_json(
    OpenUURuntime *rt,
    const char *snapshot_json
);

/// Decode a serialized Agent Monitor Snapshot (tag 15) or Delta (tag 16)
/// protobuf frame and return a newly allocated JSON object:
///   `{ "frame_tag": 15, "snapshot": { "stream_id", "watermark",
///   "earliest_replayable", "generated_at_ms", "sources": [...],
///   "records": [...] } }`
/// or
///   `{ "frame_tag": 16, "delta": { "stream_id", "range_id", "watermark",
///   "observed_at_ms", "sources": [...], "upserted": [...],
///   "resolved_task_ids": [...], "notifications": [
///   { "dedupe_key", "kind", "task_id", "created_at_ms", "actionable" } ]
///   } }`.
/// Source, status, confidence, phase, wait_reason, and notification kind use
/// the lowercase protocol enum names. Records and sources use the same field
/// names as `openuu_agent_send_projection_snapshot_json`.
/// Returns NULL for a tag other than 15/16, null payload with non-zero length,
/// payload larger than 64 KiB, protobuf decode failure, protocol validation
/// failure, or an unknown/unspecified enum. This function performs no
/// authorization. Caller must free a non-NULL result with
/// `openuu_free_string`.
char *openuu_agent_decode_projection_frame_json(
    uint32_t frame_tag,
    const uint8_t *frame_bytes,
    size_t frame_bytes_len
);

/// Close only the Agent Monitor connection and logical session. The original
/// viewer session, clipboard, file transfer, trust, and Host service remain.
void openuu_agent_disconnect(OpenUURuntime *rt);

/// Returns JSON describing only the Agent Monitor session, negotiated path,
/// and grant authorization state (`authorized`, `grant_state`, `grant_id`,
/// `grant_revision`, `grant_expires_at_ms`, handshake flags, outbox depth, and
/// reverse approval grant state `pending_approval_grant`,
/// `approval_authorized`, `approval_grant_state`, `approval_grant_id`,
/// `approval_grant_revision`, `approval_grant_expires_at_ms`).
/// Caller must free with `openuu_free_string`.
char *openuu_agent_status_json(OpenUURuntime *rt);

/// Update Host-side diagnostic metadata (permissions, target FPS, dynamic resolution, active stream count)
/// reported to Clients during Link Health Diagnostics.
int32_t openuu_update_host_diag_state(
    OpenUURuntime *rt,
    uint32_t active_streams,
    uint32_t target_fps,
    bool dynamic_res_enabled,
    bool has_screen_permission,
    bool has_input_permission
);

/// Run non-disruptive Link Health Diagnostics on `rt`'s currently connected live `PeerSession`.
/// Emits progress step strings via `on_progress` and final `LinkDiagReport` JSON via `on_result`.
int32_t openuu_diagnose_active_session(
    OpenUURuntime *rt,
    OpenUUStatusCallback on_progress,
    OpenUUStatusCallback on_result,
    void *user_ctx
);

/// Run standalone 5-layer Link Health Diagnostics against `target` using `pin` (with `diagnostic_only = true`,
/// so neither local sessions nor any active controller on the remote Host are disconnected).
/// Emits progress step strings via `on_progress` and final `LinkDiagReport` JSON via `on_result`.
int32_t openuu_diagnose_target(
    OpenUURuntime *rt,
    const char *target,
    uint16_t default_port,
    const char *pin,
    OpenUUStatusCallback on_progress,
    OpenUUStatusCallback on_result,
    void *user_ctx
);

/// Cancel any in-flight standalone or active link diagnostic task on `rt`.
void openuu_cancel_diagnosis(OpenUURuntime *rt);

/// Stop Host QUIC server, unregister mDNS, and disconnect any connected client.
void openuu_stop_host(OpenUURuntime *rt);

/// Send a video frame (Host -> Client). Returns 0 on success.
int32_t openuu_send_video_frame(
    OpenUURuntime *rt,
    uint8_t codec,
    uint8_t flags,
    uint32_t window_id,
    uint64_t timestamp_us,
    uint16_t width,
    uint16_t height,
    const uint8_t *data,
    size_t data_len
);

/// Register (or clear with NULL) a callback for incoming audio frames (`StreamType::Audio`).
int32_t openuu_set_audio_callback(
    OpenUURuntime *rt,
    OpenUUAudioCallback on_audio,
    void *user_ctx
);

/// Send an encoded audio frame (Host -> Client). Returns 0 on success.
int32_t openuu_send_audio_frame(
    OpenUURuntime *rt,
    uint8_t codec,
    uint8_t flags,
    uint8_t channels,
    uint32_t sample_rate,
    uint64_t timestamp_us,
    const uint8_t *data,
    size_t data_len
);

/// Send remote audio enable & host-speaker-mute preference (Client -> Host).
int32_t openuu_send_audio_control(
    OpenUURuntime *rt,
    bool enabled,
    bool mute_host
);

/// Send adaptive or manual video stream quality preference (Client -> Host).
/// `quality_mode`: 0=Auto, 1=High, 2=Balanced, 3=Smooth, 4=Low, 5=Locked Original.
/// Pass 0 for `max_long_edge` / `max_fps` / `max_bitrate_kbps` to use preset/auto defaults.
/// Set `hevc_unsupported` to true when the client cannot decode HEVC so the Host locks to H.264.
int32_t openuu_send_stream_quality(
    OpenUURuntime *rt,
    uint32_t quality_mode,
    uint32_t max_long_edge,
    uint32_t max_fps,
    uint32_t max_bitrate_kbps,
    bool prefer_hevc,
    bool hevc_unsupported
);

/// Send a mouse event (Client -> Host). event_type: 0=Move, 1=Down, 2=Up, 3=Drag.
int32_t openuu_send_mouse_event(
    OpenUURuntime *rt,
    uint32_t window_id,
    float x,
    float y,
    uint8_t event_type,
    uint32_t button,
    uint32_t click_count,
    uint32_t modifiers
);

/// Send a scroll event (Client -> Host).
int32_t openuu_send_scroll_event(
    OpenUURuntime *rt,
    uint32_t window_id,
    float x,
    float y,
    float delta_x,
    float delta_y,
    bool is_continuous,
    uint32_t modifiers
);

/// Send a continuous pixel scroll event with explicit scroll & momentum phases (Client -> Host).
/// `scroll_phase`: 0=none, 1=began, 2=changed, 4=ended.
/// `momentum_phase`: 0=none, 1=begin, 2=continue, 3=end.
int32_t openuu_send_scroll_event_phased(
    OpenUURuntime *rt,
    uint32_t window_id,
    float x,
    float y,
    float delta_x,
    float delta_y,
    bool is_continuous,
    uint32_t modifiers,
    uint32_t scroll_phase,
    uint32_t momentum_phase
);

/// Send a keyboard event (Client -> Host).
int32_t openuu_send_key_event(
    OpenUURuntime *rt,
    uint32_t window_id,
    uint32_t key_code,
    bool is_down,
    bool is_repeat,
    uint32_t modifiers
);

/// Send composed UTF-8 text from local IME (Client -> Host).
int32_t openuu_send_text_commit(
    OpenUURuntime *rt,
    uint32_t window_id,
    const char *utf8_text
);

/// Send a request for a keyframe (Client -> Host).
int32_t openuu_request_keyframe(OpenUURuntime *rt, uint32_t window_id);

/// Send cursor shape update (Host -> Client).
int32_t openuu_send_cursor_update(
    OpenUURuntime *rt,
    const char *kind,
    const uint8_t *png_data,
    size_t png_len,
    float hotspot_x,
    float hotspot_y
);

/// Send active window topology list as JSON array (Host -> Client).
/// Format: [{"window_id":123,"title":"WeChat","width":900,"height":600,"kind":0}]
int32_t openuu_send_window_topology_json(
    OpenUURuntime *rt,
    const char *windows_json
);

/// Request Host to resize a specific remote window to logical `(width, height)` (Client -> Host).
int32_t openuu_send_resize_window(
    OpenUURuntime *rt,
    uint32_t window_id,
    float width,
    float height
);

/// Send UTF-8 clipboard text to peer (bidirectional).
int32_t openuu_send_clipboard_text(
    OpenUURuntime *rt,
    const char *content_hash,
    const char *utf8_text
);

/// Send clipboard image bytes (PNG/JPEG) to peer (bidirectional).
int32_t openuu_send_clipboard_image(
    OpenUURuntime *rt,
    const char *content_hash,
    const char *mime_type,
    const uint8_t *image_data,
    size_t image_len
);

/// Forward a remote app notification banner (Host -> Client).
int32_t openuu_send_notification(
    OpenUURuntime *rt,
    const char *app_bundle_id,
    const char *title,
    const char *subtitle,
    const char *body,
    uint64_t timestamp_ms
);

/// Forward a remote app Dock unread badge update (Host -> Client).
int32_t openuu_send_badge_update(
    OpenUURuntime *rt,
    const char *app_bundle_id,
    const char *badge_text
);

/// Stream a local file over a dedicated QUIC Blob Stream (0x03) to drop into a remote window (Client -> Host).
int32_t openuu_send_file_blob(
    OpenUURuntime *rt,
    uint32_t window_id,
    float x,
    float y,
    const char *blob_id,
    const char *filename,
    const char *local_path
);

/// Cancel an in-flight incoming QUIC Blob Stream by its blob_id (aborts QUIC stream and cleans partial file).
int32_t openuu_cancel_file_blob(const char *blob_id);

/// Send a JSON-encoded Remote File Manager RPC (`get_roots`, `list_dir`, `stat`, `mkdir`, `rename`, `delete`, `preview`).
int32_t openuu_fs_request_json(OpenUURuntime *rt, const char *req_json);

/// Stream a local file upload to the remote Host (`StreamType::FileTransfer`, resumable at `offset`, relay-paced).
int32_t openuu_fs_upload_file(
    OpenUURuntime *rt,
    const char *transfer_id,
    const char *local_path,
    const char *remote_path,
    uint64_t offset
);

/// Request a resumable file download from the remote Host into `local_dest_path` (or Downloads dir if NULL/empty).
int32_t openuu_fs_download_file(
    OpenUURuntime *rt,
    uint64_t req_id,
    const char *transfer_id,
    const char *remote_path,
    const char *local_dest_path,
    uint64_t offset
);

/// Cancel an in-flight bidirectional file transfer on both Client and Host.
int32_t openuu_fs_cancel_transfer(OpenUURuntime *rt, const char *transfer_id);

/// Open an interactive remote terminal (PTY / ConPTY) on the connected Host.
int32_t openuu_term_open(
    OpenUURuntime *rt,
    uint32_t term_id,
    uint32_t cols,
    uint32_t rows,
    const char *shell,
    const char *cwd
);

/// Write raw stdin bytes to an active remote terminal.
int32_t openuu_term_write(
    OpenUURuntime *rt,
    uint32_t term_id,
    const uint8_t *data,
    size_t data_len
);

/// Resize an active remote terminal (cols x rows).
int32_t openuu_term_resize(
    OpenUURuntime *rt,
    uint32_t term_id,
    uint32_t cols,
    uint32_t rows
);

/// Close an active remote terminal and terminate its Host shell.
int32_t openuu_term_close(OpenUURuntime *rt, uint32_t term_id);

/// Return flow-control credit bytes to the Host PTY after rendering `TermData`.
int32_t openuu_term_send_credit(
    OpenUURuntime *rt,
    uint32_t term_id,
    uint32_t credit_bytes
);

/// Request list of running apps/windows from Host (Client -> Host).
int32_t openuu_request_app_list(OpenUURuntime *rt);

/// Request list of running apps/windows and optionally installed (unopened) apps from Host (Client -> Host).
int32_t openuu_request_app_list_ex(OpenUURuntime *rt, bool include_installed);

/// Send Snug-style mobile viewport fitting & font zoom specification to Host (Client -> Host).
int32_t openuu_send_mobile_viewport(
    OpenUURuntime *rt,
    bool enabled,
    float canvas_width_pt,
    float canvas_height_pt,
    float device_pixel_ratio,
    uint32_t preferred_base_width,
    const char *device_kind,
    uint32_t target_window_id,
    int32_t font_zoom_delta,
    bool has_default_zoom_override,
    int32_t default_zoom_steps,
    uint32_t height_overflow_policy,
    bool defer_restore_until_disconnect,
    bool has_disconnect_grace_override,
    uint32_t disconnect_grace_secs,
    bool force_restore_all
);

/// Request Host to perform an app/window lifecycle action (Client -> Host).
/// `action`: 0=LAUNCH_OR_ACTIVATE, 1=NEW_WINDOW, 2=CLOSE_WINDOW, 3=QUIT_APP, 4=FORCE_QUIT_APP.
int32_t openuu_send_app_action(
    OpenUURuntime *rt,
    int32_t action,
    const char *bundle_id,
    uint32_t pid,
    uint32_t window_id
);

/// Send list of running apps/windows as JSON array (Host -> Client).
/// Format: [{"bundle_id":"com.tencent.xinWeChat","name":"WeChat","pid":123,"window_count":1}]
int32_t openuu_send_app_list_json(
    OpenUURuntime *rt,
    const char *apps_json
);

/// Request Host to start streaming a specific app/window (Client -> Host).
int32_t openuu_start_remote_session(
    OpenUURuntime *rt,
    const char *bundle_id,
    uint32_t window_id
);

/// Request Host to stop streaming a specific window (Client -> Host).
int32_t openuu_stop_remote_session(
    OpenUURuntime *rt,
    uint32_t window_id
);

/// Request Host to toggle physical display panel off/on during a verified physical LAN session (Client -> Host).
int32_t openuu_send_host_screen_power_req(
    OpenUURuntime *rt,
    bool screen_off
);

/// Report Host's physical display power capability, local authorization, LAN status, and active state (Host -> Client).
int32_t openuu_send_host_screen_power_state(
    OpenUURuntime *rt,
    bool supported,
    bool allowed_by_host,
    bool physical_lan,
    bool screen_off_active,
    const char *status_hint
);

/// Returns the compiled OpenUU Core semantic version string (e.g. "0.7.0").
/// Caller must free with `openuu_free_string`.
char *openuu_get_core_version(void);

/// Asynchronously checks for a newer OpenUU release on the default Stable channel
/// and invokes `on_result(user_ctx, update_json)` with `UpdateCheckResult` JSON.
int32_t openuu_check_update(
    OpenUURuntime *rt,
    const char *current_version,
    const char *platform,
    const char *arch,
    OpenUUStatusCallback on_result,
    void *user_ctx
);

/// Asynchronously checks for a newer OpenUU release on `channel` (`"stable"` or `"beta"`).
int32_t openuu_check_update_channel(
    OpenUURuntime *rt,
    const char *current_version,
    const char *platform,
    const char *arch,
    const char *channel,
    OpenUUStatusCallback on_result,
    void *user_ctx
);

/// Free strings returned by OpenUU FFI functions.
void openuu_free_string(char *ptr);

/// Pair with Android 11+ built-in Wireless Debugging (`adb pair`) on `host:pairing_port` using `pairing_code`.
/// Returns newly allocated JSON `{"ok":bool,"guid":"...","error":"..."}`; free with `openuu_free_string`.
char *openuu_adb_pair_json(
    const char *host,
    uint16_t pairing_port,
    const char *pairing_code
);

/// Connect to paired Wireless Debugging (`STLS` or plain TCP ADB) on `host:connect_port` and execute `shell_cmd`.
/// Returns newly allocated JSON `{"ok":bool,"output":"...","error":"..."}`; free with `openuu_free_string`.
char *openuu_adb_exec_shell_json(
    const char *host,
    uint16_t connect_port,
    const char *shell_cmd
);

#ifdef __cplusplus
}
#endif

#endif // OPENUU_CORE_H
