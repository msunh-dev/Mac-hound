#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP_BIN="${ROOT_DIR}/.tmp/watchdog-tests"
mkdir -p "${ROOT_DIR}/.tmp"

echo "==> 编译 Mac-hound 离线单测..."
swiftc -O \
  "${ROOT_DIR}/Sources/Core/"*.swift \
  "${ROOT_DIR}/Sources/Actuation/SafetyGate.swift" \
  "${ROOT_DIR}/Tests/"*.swift \
  -o "${TMP_BIN}"

echo "==> 运行离线单测..."
"${TMP_BIN}"
rm -f "${TMP_BIN}"
