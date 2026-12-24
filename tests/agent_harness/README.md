# Agent Harness

This standalone test crate exercises the reusable, offline Agent Monitor harness in
`crates/agent-monitor/src/harness.rs`. It never opens an external socket, reads a real
session, touches the clipboard, or calls a native write action.

## Coverage

- `contracts.rs::replay_run_wait_done_is_ordered_and_deduplicated` drives a scripted
  Host from running to waiting to completed, duplicates one frame, and checks one
  waiting plus one completed notification.
- `contracts.rs::relay_only_direct_blocks_then_direct_restore_reconciles` verifies that
  the Agent-only direct policy pauses on relay, resumes only after verified direct
  path observation, and reconnects through reconcile mode.
- `contracts.rs::reorder_gap_requests_snapshot_and_crash_reopen_keeps_cursor` reorders
  two deltas to force a gap, verifies the snapshot request, and reopens the separate
  SQLite WAL store while preserving cursor and grant state.
- `contracts.rs::harness_types_do_not_need_network_or_private_session_data` checks that
  harness frames contain only validated safe projection fields.

## Command

```sh
cargo test -p agent-harness-tests --offline --locked
```

The harness models logic only. Real OpenUU path observation, relay byte accounting,
glass material, and two-Mac acceptance remain separate evidence items.
