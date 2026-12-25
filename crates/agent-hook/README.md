# agent-hook

Read-only observation hook support for Agent Monitor M1. The crate provides:

- strict, body-free observation events with opaque references;
- a default-disabled local delivery path with bounded Unix socket attempts and a
  crash-recoverable JSONL fallback spool;
- unified-diff installation previews, hash-bound apply operations, full-file
  backups, conflict refusal, and third-party-preserving uninstall.

It never resolves a user home directory, opens a network socket, spawns another
program, or writes a host approval/answer response. Every filesystem operation is
rooted in an explicit `ControlledRoot`.

## Safety Boundaries

- `HookRuntimeConfig::default()` is `DeliveryMode::Disabled` and touches no files.
- Observation input is a closed allowlist. Fields such as `prompt`, `reply`,
  `command`, `path`, `decision`, `answer`, `response`, `tool_input`, and their
  common naming variants are rejected before an event is stored or delivered.
- `session_ref`, `turn_ref`, and `request_ref` must use the provider-compatible
  opaque form `session:<32hex>`, `turn:<32hex>`, or `request:<32hex>`. Use
  `derive_opaque_ref` to create them without retaining raw identifiers.
- `DeliveryBudget` accounts only for the outbound observation attempt. It has no
  field for host approval responses, and `run_hook_io` never writes to its output
  writer.
- Local socket receipts acknowledge observer storage only. A receipt with extra
  fields (including an approval or decision field) is treated as a protocol
  failure and falls back to the spool.
- `preview_install` and `preview_uninstall` are read-only. Call `apply_install` or
  `apply_uninstall` only after the user explicitly approves the displayed diff and
  backup plan.

## Public Entry Points

| Area | API |
| --- | --- |
| Paths | `ControlledRoot`, `RelativePath` |
| Event model | `ObservationEvent`, `HookSource`, `HookEventName`, `ObservedPhase`, `WaitKind`, `derive_opaque_ref`, `derive_event_id` |
| Delivery | `HookRuntimeConfig`, `invoke_host_event`, `invoke_host_bytes`, `run_hook_io`, `HookRunReport`, `DeliveryBudget`, `SocketReceipt` |
| Install | `preview_install`, `apply_install`, `HookInstallSpec`, `InstallPreview`, `ApplyResult` |
| Uninstall | `preview_uninstall`, `apply_uninstall`, `UninstallPreview` |
| Spool | `append_spool_event`, `encode_spool_record`, `decode_spool_record`, `recover_spool`, `RecoveryReport` |

The socket receipt protocol is one compact JSON line in each direction. The
request line is the encoded spool record. The reply line must be exactly:

```json
{"stored":true,"dedup_key":"event:<32hex>"}
```

Connection, write, read, and outer wait deadlines are bounded by
`timeout_ms` (default `50`, maximum `250`). Offline, timeout, malformed-receipt,
and write failures fall back to the spool when configured and still report exit
code `0`.

## Controlled Configuration Model

`HookInstallSpec` declares a managed hook id, event set, command, matcher, and
bounded timeout. Two JSON layouts are supported and selected from an existing
file:

- `hooks` array: one entry per event, default for Codex/Orca/Antigravity.
- `hooks` object keyed by host event name: one matcher group per event, default
  for Claude.

Each hook object created by OpenUU carries the exclusive marker at
`__openuu_agent_monitor`, including product name, schema version, owner id,
source, layout, `read_only: true`, and `observe_only: true`. Array layouts mark
the managed entry; event-map layouts mark the managed inner hook leaf so
third-party hooks added to the same matcher group survive uninstall. Unrelated
top-level keys, original hook entries, and third-party matcher groups are
preserved.

`preview_install` returns:

- the canonical target path and original/result SHA-256 values;
- a single-hunk unified diff using `--- a/...` and `+++ b/...` headers;
- a deterministic backup path plan for existing changed files;
- a stable plan id.

`apply_install` and `apply_uninstall` re-read and compare the target against the
previewed bytes before writing, so concurrent changes fail with `StalePreview`.
An existing target is copied byte-for-byte and verified under
`.openuu-agent-hook/backups/` before an atomic rename. Reapplying a completed
plan or previewing an already installed/uninstalled state is a no-op.

Malformed JSON, duplicate object keys, invalid hook shapes, corrupt or foreign
markers under the reserved key, managed-owner mismatches, and third-party
id/command collisions fail closed without modifying the target or creating a
backup.

## Spool and Snapshot Recovery

Each spool line is a strict envelope:

```json
{
  "kind": "openuu.agent_hook.observation",
  "schema_version": 1,
  "dedup_key": "event:<32hex>",
  "event": {"schema_version": 1}
}
```

Fields shown above are illustrative; `event` uses the closed
`ObservationEvent` schema. `append_spool_event` locks the file, deduplicates by
the complete event key, terminates a truncated tail before appending, flushes,
and syncs data. Its bounded lock wait fails safely instead of blocking a host.
Dedup state lives beside the spool in hidden `.outbox.jsonl.index.json` and
`.outbox.jsonl.dedup/` entries; a missing, stale, or damaged index is rebuilt by
scanning the spool, so correctness does not depend on cache durability.
`recover_spool` streams the file without a total-size cap and skips malformed,
oversized, non-UTF-8, forbidden, unterminated, and mismatched lines, records
line-number diagnostics without echoing contents, deduplicates valid records,
and returns replayable events in original order.

## Verification

```sh
cargo test --manifest-path crates/agent-hook/Cargo.toml --offline
```

The suite uses only tempdir fixtures and fictional values. It covers preview
immutability, backup/integrity/idempotency, stale previews, conflicts, both
config layouts, uninstall preservation, offline and hung-socket behavior, socket
receipt strictness, index rebuilds, concurrent appends, truncated/corrupt spool
recovery, forbidden fields, explicit root boundaries, and operations under a
poisoned synthetic home environment.

## Unverified Integration Scope

- Real Codex, Claude, Orca, and Antigravity host settings schemas and versions
  have not been read or validated; this crate defines the controlled JSON adapter
  boundary only.
- No live observer daemon or real host asynchronous hook execution was tested.
- Connected socket protocol tests use `UnixStream::pair`; the sandbox forbids
  binding filesystem Unix sockets. Real pathname bind/connect and permissions
  remain host integration checks.
- Windows socket delivery is intentionally unsupported and falls back to the
  spool; Windows live behavior was not executed.
- Power-loss durability, real filesystem quotas, and host-service lifecycle
  behavior remain integration checks.
