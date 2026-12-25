#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/openuu-clang-cache}"
mkdir -p "$CLANG_MODULE_CACHE_PATH"

echo "==> Protocol golden vectors and legacy parser compatibility"
cargo test --locked -p openuu-core --test compat_golden

echo "==> Existing protocol unit tests"
cargo test --locked -p openuu-core --lib protocol::tests

echo "==> Menu bar, Dock and background presence characterization"
bash tests/compat/run_menubar_golden.sh

echo "==> Existing pure Swift baseline checks"
bash scripts/test-session-link.sh
bash scripts/test-injected-key-flags.sh
