#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/openuu-clang-cache}"
mkdir -p "$CLANG_MODULE_CACHE_PATH"

BIN="${TMPDIR:-/tmp}/openuu-menubar-golden"
swiftc -parse-as-library \
  "$ROOT_DIR/apps/macos/Sources/OpenUUApp/App/MenuBarAndDockCoordinator.swift" \
  "$ROOT_DIR/apps/macos/Tests/MenuBarAndDockTests.swift" \
  -o "$BIN"
"$BIN"
