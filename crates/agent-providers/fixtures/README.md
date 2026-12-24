# Agent Providers Synthetic Replay Fixtures

All JSON files in this directory are hand-authored, synthetic replay payloads for
the read-only Agent Monitor source adapters. They contain no real host data, user
conversations, paths, credentials, or clipboard contents.

Each fixture deliberately embeds obvious placeholder sensitive fields such as
`SECRET_*` values, `/private/SECRET_*` paths, prompts, replies, commands,
transcripts, raw output, and API-key placeholders. Adapter tests assert that
parsed observations and serialized events never retain those values. Only opaque
references, sanitized aliases, lifecycle phases, coverage gaps, and confirmations
derived from the payload are emitted.

The files cover normal, approval, background, failure, cancellation, limit,
unknown-version, no-trusted-source, truncated-list, unconfirmed-completion,
confirmed-native-mapping, unmapped-same-directory, and root-conversation merge
cases for Codex, Orca, Claude Code, and Antigravity.

`orca/done_confirmed.json` deliberately maps its verified native session to the
synthetic Codex session used by `codex/normal.json`, so cross-source tests can
verify that the two observations share one correlation key and merge once.
`orca/unmapped_same_dir.json` has no verified mapping even though both entries
share a working directory, proving that directory and timestamp alone never
merge records.

Do not replace these files with captures from a real user session or host.
