# GOLDEN · v0.12.5 baseline characterization

## Evidence identity

- Task: `GOLDEN` (`depends_on`: `BUILD`, `QA`)
- Upstream tag / commit:
  `v0.12.5` / `7826422d14865a272b969886cd465189e5b8aa1e`
- Branch / baseline tree:
  `feat/agent-monitor-v0.6` / `cbbf85537fff5a5b1607ee376ea8b24cce20801e`
- Historical baseline capture: unmodified upstream working tree when the first
  golden vectors were recorded. Current candidate is the `feat/agent-monitor-v0.6`
  uncommitted working tree based on the fixed baseline (no second commit; a
  local ad-hoc arm64 test bundle now exists, but no formal distribution
  package); the baseline commit/tree above remain the fixed comparison point.
- Environment: macOS 27.3 (26C62), arm64; `rustc 1.96.0`, `cargo 1.96.0`,
  Apple Swift 6.4.4 (`swiftlang-6.4.4.3.6`), Node 22.22.3.
- No real Agent transcript, clipboard content, credential, private key or user
  session was read. All strings and bytes are synthetic fixtures.

## Executed checks

| Check | Command | Expected | Actual | Result |
| --- | --- | --- | --- | --- |
| Golden control/media bytes and old parser | `cargo test -p openuu-core --test compat_golden --locked` | Current extended suite: baseline bytes, optional handshake fields and Agent namespace/field 80 stay parse-compatible; unknown future fields do not change fields seen by the legacy parser | `7 passed; 0 failed` (baseline capture originally had 6; WIRE added Agent handshake/namespace vectors) | `PASS` |
| Existing protocol unit tests | `cargo test -p openuu-core --lib protocol::tests --locked` | Current extended suite: framing/media plus field 80 size, strict wire type, duplicate-field and group-walker boundaries pass | `5 passed; 0 failed` (baseline capture originally had 4; WIRE added field 80 precheck test) | `PASS` |
| Menu bar / Dock / launch origin | `bash tests/compat/run_menubar_golden.sh` | Upstream assertions pass against production coordinator | `MenuBarAndDockTests: all assertions passed!` | `PASS` |
| Link presentation | `bash scripts/test-session-link.sh` | Labels, colors, RTT and language switching unchanged | `Session link labels, colors, RTT and language changes passed` | `PASS` |
| Injected key flags | `bash scripts/test-injected-key-flags.sh` | `PASS InjectedKeyFlagsTests` | `PASS InjectedKeyFlagsTests` (macOS emitted virtual-keyboard XPC diagnostics; exit 0) | `PASS` |

Captured on 2026-12-23 during the baseline phase (historical baseline:
`openuu-core` `178 passed / 4 ignored`, retained at
`reports/baseline/build/openuu-core-tests.log`; golden vectors were 6 then and
protocol tests 4). The new test source is
`crates/openuu-core/tests/compat_golden.rs`; runner documentation is in
`tests/compat/README.md`.

The complete one-command runner `bash tests/compat/run_golden.sh` was executed
end-to-end after the latest changes and exited 0, repeating the current seven
golden tests, five protocol unit tests, menu bar/Dock checks, session-link
labels, and injected-key regression. Raw current evidence is kept at
`reports/agent-monitor/tests/run_golden.log`; no sensitive fixture or real user
data was present. Current deduplicated Rust evidence across the candidate is
`345 passed / 0 failed / 4 ignored` (`openuu-core` lib 199 + FFI 16 + golden 7,
plus 123 in the new workspace packages: `agent-monitor 25`, `agent-providers 65`,
`agent-hook 26`, `agent-harness-tests 5`, `agent-slice-tests 2`). Separately,
the Swift entry/runtime logic suite passes 12 assertion groups, and the full
arm64 macOS App now compiles/links with the CLT SDK 26.5 override and installs
locally (`macos-app-build.log`, `macos-app-install.log`); neither is real GUI
or visual acceptance.

## Golden vectors

The fixture strings in `crates/openuu-core/tests/compat_golden.rs` are exact
wire bytes including the four-byte control length prefix:

- `Hello` sequence 7, protocol 1, fixture identity fields;
- `HelloAck` sequence 8, accepted, fixture host fields;
- `TextCommit` sequence 9 with Chinese text;
- text `ClipboardSync` sequence 10, `kind = 0` omitted by proto3;
- `Ping` sequence 11;
- HEVC key/config `VideoFrame` and AAC-LC config `AudioFrame` binary headers.

Two forward-compatibility fixtures intentionally append fields that a baseline
parser does not know:

1. Optional handshake fields 9 and 15 inside `Hello`; the legacy schema ignores
   them, keeps known fields and does not echo them.
2. Top-level envelope field 80 carrying the additive
   `AgentMonitorEnvelope` namespace; the legacy schema ignores it and
   re-encodes exactly the canonical baseline `Hello` frame, while the current
   parser decodes the Agent envelope through
   `validate_agent_in_control_envelope`. A separate empty field 81 is unknown
   to both the legacy and current schemas and is ignored by both.

This proves the chosen additive protocol strategy can preserve old-client
behavior. It does not replace a real old-binary interop run (`NET06`), which
remains pending a controlled second Mac / unmodified official client.

## Existing behavior mapped to source

| Area | Baseline source of truth | Characterization status |
| --- | --- | --- |
| Protocol / handshake / clipboard / media bytes | `proto/openuu.proto`, `crates/openuu-core/src/protocol.rs`, new `compat_golden.rs` | Offline golden fixtures and legacy-parser simulation `PASS`; real old-binary interop `UNVERIFIED` |
| Identity defaults / update endpoints | `crates/openuu-core/src/identity.rs`, `updater.rs` | Constants frozen in `compat_golden.rs`; live update check not run |
| Link modes / tickets | `crates/openuu-core/src/wan.rs` | Mode names frozen; upstream WAN unit tests are part of `BUILD`; real relay fallback `UNVERIFIED` |
| Menu bar commands / Dock / window activation | `MenuBarAndDockCoordinator.swift`, `MenuBarAndDockTests.swift` | Preference/visual/launch assertions `PASS`; real click and multi-screen behavior `UNVERIFIED` |
| Menu close-state equivalence | `MenuBarAndDockCoordinator.swift` | Baseline captured; diff-based preserved-behavior check is planned for `ENTRY` / `COMPATQA` |
| Remote control, clipboard broadcast, permissions, actual transfer | upstream native code | Not exercised by synthetic unit tests; needs isolated paired Macs |
| npm/browser STUN tests | `deploy/cloudflare-worker/test/` | Not required for this baseline capture; run before `COMPATQA` if browser files are touched |

## Upstream baseline failures

None observed in the checks executed above. Three Swift checks were run with
`CLANG_MODULE_CACHE_PATH` directed to `/tmp/openuu-clang-cache`; the default
user cache path is not writable by the sandbox. The key-flag test emitted
system virtual-keyboard diagnostics but exited 0 with `PASS InjectedKeyFlagsTests`.

## Remaining GOLDEN / resource gaps

- `old_client`: no unmodified official binary was exercised over a socket; only
  an independently defined legacy protobuf schema was used in-process.
- `mac_pair` / `wan` / real hosts: no dual-Mac remote-control, real relay
  fallback/upgrade, clipboard broadcast, permission, sleep/lock or performance
  baseline was captured. These remain `UNVERIFIED` and must not be reported as
  passing from simulation.
- Formal Developer ID signing/notarization, universal packaging, isolated
  upgrade/rollback, and real GUI acceptance remain outside this offline
  characterization and belong to `BUILD`, `PKG`, and `COMPATQA`.
