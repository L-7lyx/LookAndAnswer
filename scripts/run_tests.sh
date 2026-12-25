#!/bin/bash
# 运行核心逻辑测试（Swift Testing）。
# 只装了 Command Line Tools（没有完整 Xcode）时，SwiftPM 可能忘记传 Swift Testing 的宏插件路径，
# 这里在检测到 CommandLineTools 时显式补上 -plugin-path。
set -euo pipefail

cd "$(dirname "$0")/.."

PLUGIN_DIR="/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"

if [[ "$(xcode-select -p)" == *CommandLineTools* && -d "${PLUGIN_DIR}" ]]; then
  swift test -Xswiftc -plugin-path -Xswiftc "${PLUGIN_DIR}" "$@"
else
  swift test "$@"
fi
