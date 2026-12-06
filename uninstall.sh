#!/bin/zsh
set -euo pipefail

UID_NUM="$(id -u)"
LAUNCH_PLIST="${HOME}/Library/LaunchAgents/io.machound.app.plist"
APP_DIR="${HOME}/Applications/MacHound.app"

echo "==> 停止并卸载 Mac-hound..."
launchctl bootout "gui/${UID_NUM}" "${LAUNCH_PLIST}" 2>/dev/null || true
rm -f "${LAUNCH_PLIST}"
rm -rf "${APP_DIR}"

echo "✅ 已卸载 Mac-hound（个人配置 ~/.local/share/mac-hound 与日志 ~/Library/Logs/mac-hound*.log 默认保留，可按需手动删除）"
