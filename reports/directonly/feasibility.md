# DIRECTONLY Minimal Path-Isolation Feasibility

- Task: `DIRECTONLY`
- Baseline: OpenUU `v0.12.5` (`7826422d14865a272b969886cd465189e5b8aa1e`)
- Candidate: local `feat/agent-monitor-v0.6` working tree
- Environment: macOS 27.3 ARM64, Rust/Cargo 1.96.0, no second Mac, no tagged relay probe
- Decision: `BLOCKED` for a safe product switch; do not expose a `direct_only` toggle

## Upstream Evidence

1. `PeerSession::send_control` and `try_send_control` enqueue every control
   envelope except `WebRtcSignal` into the same `control_in_tx` queue
   (`crates/openuu-core/src/transport.rs`, current lines around 1041-1066).
2. The single control-stream writer tries an active WebRTC bridge and, when that
   returns false, immediately writes the same frame to `control_tx`, which is the
   shared QUIC/Iroh backend (`transport.rs`, current lines around 2350-2378).
   The writer does not report which path accepted the frame and does not expose
   an atomic "only if this write is direct" operation.
3. `LinkMode` / `LinkTelemetry` only report sampled path tier and transport
   (`crates/openuu-core/src/wan.rs`, lines 58-97), not the path of an individual
   future control write. `is_webrtc_p2p_active()` is likewise a snapshot, not a
   send-time proof.
4. Agent Monitor control frames are explicitly negotiated and gated in
   `PeerSession`. They are forced onto the QUIC/Iroh control queue rather than
   the WebRTC control DataChannel (`transport.rs`, `webrtc_p2p.rs`), so an
   already-upgraded WebRTC viewer path does not imply the Agent frame is direct;
   `follow_openuu` Agent traffic can still use the Iroh relay. The queue and
   shared QUIC/Iroh backend still expose no atomic send-time direct-only proof.
   Routing them through a new selector, forcing original traffic direct, or
   reimplementing QUIC/Iroh selection would violate the additive-only and
   original-behavior boundaries.

## Implemented Offline Logic (Not a Product Transport Claim)

`crates/agent-monitor/src/sync.rs` contains a tested `SendPolicy::DirectOnly`
state machine and `FakeNetwork` harness coverage for:

- default `FollowOpenuu` permitting relay;
- immediate pause on relay or unknown path;
- no heartbeat or business frame while paused;
- reconcile snapshot after verified-direct recovery;
- suppression of historical terminal notifications.

Those tests prove policy logic only. They do not prove which network path the
real OpenUU transport would use for an Agent frame.

## Product Boundary Applied

- `follow_openuu` remains the only active send mode and continues to reuse the
  upstream transport stack, including relay.
- The macOS panel displays strict direct mode as unavailable/disabled with a
  reason and offers only retry and return to `follow_openuu`.
- No fake UI switch, no relay byte claim, and no change to original Viewer,
  clipboard, file transfer, WebRTC upgrade, fallback, or network settings.

## Required Unblock Evidence

A safe implementation would need an additive upstream-compatible primitive that
atomically sends an Agent control frame over a connection proven direct at that
write and returns/records the actual path, without changing original control,
video, or clipboard routing. It then needs tagged relay in/out packet metering
on two real Macs across LAN direct, public direct, relay-only, direct-to-relay
downgrade, restore, and original remote-control concurrency.

`COST01` through `COST05` remain `UNVERIFIED` / `BLOCKED` for real transport
evidence. No statement claims zero relay business forwarding.
