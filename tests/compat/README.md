# Compatibility and characterization tests

These checks run against the unmodified `v0.12.5` baseline and remain meaningful
when Agent Monitor adds new, default-omitted protocol fields and isolated UI.
They are intentionally limited to stable wire contracts and existing behavior;
network, real remote-control, clipboard, permission and dual-Mac checks remain
separate acceptance work.

Run on macOS:

```bash
bash tests/compat/run_golden.sh
```

Individual checks:

- `cargo test --locked -p openuu-core --test compat_golden` — exact bytes for
  `Hello`, `HelloAck`, `TextCommit`, text `ClipboardSync`, `Ping`, video and
  audio headers; old parser handling of future optional handshake fields and a
  high-numbered envelope field 80 carrying the additive Agent namespace plus an
  unknown field 81; fixed default identity/update endpoints and link-mode JSON
  names.
- `bash tests/compat/run_menubar_golden.sh` — compiles the production
  `MenuBarAndDockCoordinator.swift` with the upstream
  `MenuBarAndDockTests.swift` and checks background-presence preferences,
  activation-policy resolution, login-item detection and Host icon states.
- `cargo test --locked -p openuu-core --lib protocol::tests` — upstream control
  framing and media header tests.
- `bash scripts/test-session-link.sh` and
  `bash scripts/test-injected-key-flags.sh` — upstream pure Swift regressions
  for link labels and injected key flags.

The fixture vectors in `crates/openuu-core/tests/compat_golden.rs` are recorded
in hex next to each assertion. When syncing a new upstream release, update them
only after diffing the new upstream wire contract and rerunning the complete
baseline characterization.
