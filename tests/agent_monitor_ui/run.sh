#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT_DIR="${1:-/private/tmp/openuu-agent-monitor-panel-ui-harness}"
WORK_DIR="/private/tmp/openuu-agent-monitor-panel-ui-harness-build"
SDK="${OPENUU_MACOS_SDK:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk}"
PANEL_DIR="$ROOT_DIR/apps/macos/Sources/OpenUUApp/Views/AgentMonitorPanel"

rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR/clang-cache" "$WORK_DIR/module-cache" "$OUT_DIR"

export CLANG_MODULE_CACHE_PATH="$WORK_DIR/clang-cache"

swiftc -O \
  -target arm64-apple-macos14.0 \
  -sdk "$SDK" \
  -module-cache-path "$WORK_DIR/module-cache" \
  -framework AppKit \
  -framework SwiftUI \
  -framework Combine \
  -framework QuartzCore \
  "$ROOT_DIR/tests/agent_monitor_ui/PanelUIHarness.swift" \
  "$PANEL_DIR"/*.swift \
  -o "$WORK_DIR/PanelUIHarness"

"$WORK_DIR/PanelUIHarness" "$OUT_DIR"
echo "snapshots: $OUT_DIR"
