#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="${HOME}/Applications/MacHound.app"
LAUNCH_DIR="${HOME}/Library/LaunchAgents"
LOG_DIR="${HOME}/Library/Logs"
UID_NUM="$(id -u)"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "错误：未检测到 swiftc 编译器，请先执行 xcode-select --install 安装 Xcode Command Line Tools。"
  exit 1
fi

echo "==> 创建必要目录..."
mkdir -p "${APP_DIR}/Contents/MacOS" "${APP_DIR}/Contents/Resources" "$LAUNCH_DIR" "$LOG_DIR"

echo "==> 生成应用图标 AppIcon.icns（盾牌脉冲）..."
ICON_TMP="$(mktemp -d)"
trap 'rm -rf "${ICON_TMP}"' EXIT
cat > "${ICON_TMP}/gen_icon.swift" <<'SWIFT'
import Cocoa

let outPath = CommandLine.arguments[1]
let size: CGFloat = 1024
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(size),
    pixelsHigh: Int(size),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
let ctx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = ctx
let cg = ctx.cgContext

// macOS 标准安全边距圆角背景（约 824x824 居中，圆角 ~185）
let bgRect = CGRect(x: 100, y: 100, width: 824, height: 824)
let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: 185, yRadius: 185)
let gradient = NSGradient(
    starting: NSColor(calibratedRed: 0.16, green: 0.48, blue: 0.98, alpha: 1.0),
    ending: NSColor(calibratedRed: 0.06, green: 0.25, blue: 0.72, alpha: 1.0)
)!
gradient.draw(in: bgPath, angle: -90)

// 微弱顶部高光边框
NSColor(white: 1.0, alpha: 0.18).setStroke()
bgPath.lineWidth = 6
bgPath.stroke()

// 翻转坐标系绘制面板同款 24x24 盾牌 + 心电脉冲矢量图标
cg.saveGState()
cg.translateBy(x: 176, y: 848)
cg.scaleBy(x: 1.0, y: -1.0)
let iconSize: CGFloat = 672
let s = iconSize / 24.0

let shield = NSBezierPath()
shield.move(to: NSPoint(x: 12 * s, y: 2.6 * s))
shield.line(to: NSPoint(x: 4.2 * s, y: 5.8 * s))
shield.line(to: NSPoint(x: 4.2 * s, y: 11.5 * s))
shield.curve(to: NSPoint(x: 12 * s, y: 20.9 * s), controlPoint1: NSPoint(x: 4.2 * s, y: 16.1 * s), controlPoint2: NSPoint(x: 7.4 * s, y: 19.7 * s))
shield.curve(to: NSPoint(x: 19.8 * s, y: 11.5 * s), controlPoint1: NSPoint(x: 16.6 * s, y: 19.7 * s), controlPoint2: NSPoint(x: 19.8 * s, y: 16.1 * s))
shield.line(to: NSPoint(x: 19.8 * s, y: 5.8 * s))
shield.close()

NSColor(white: 1.0, alpha: 0.14).setFill()
shield.fill()
NSColor.white.setStroke()
shield.lineWidth = 1.65 * s
shield.lineCapStyle = .round
shield.lineJoinStyle = .round
shield.stroke()

let pulse = NSBezierPath()
pulse.move(to: NSPoint(x: 7 * s, y: 12.4 * s))
pulse.line(to: NSPoint(x: 9.3 * s, y: 12.4 * s))
pulse.line(to: NSPoint(x: 10.7 * s, y: 9.2 * s))
pulse.line(to: NSPoint(x: 12.8 * s, y: 14.8 * s))
pulse.line(to: NSPoint(x: 14.2 * s, y: 12.4 * s))
pulse.line(to: NSPoint(x: 17 * s, y: 12.4 * s))
NSColor.white.setStroke()
pulse.lineWidth = 1.65 * s
pulse.lineCapStyle = .round
pulse.lineJoinStyle = .round
pulse.stroke()
cg.restoreGState()

NSGraphicsContext.restoreGraphicsState()

let png = rep.representation(using: .png, properties: [:])!
try! png.write(to: URL(fileURLWithPath: outPath))
SWIFT

swift "${ICON_TMP}/gen_icon.swift" "${ICON_TMP}/icon_1024.png"
ICONSET="${ICON_TMP}/AppIcon.iconset"
mkdir -p "${ICONSET}"
for sz in 16 32 128 256 512; do
  sips -z "${sz}" "${sz}" "${ICON_TMP}/icon_1024.png" --out "${ICONSET}/icon_${sz}x${sz}.png" >/dev/null
  dbl=$((sz * 2))
  sips -z "${dbl}" "${dbl}" "${ICON_TMP}/icon_1024.png" --out "${ICONSET}/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "${ICONSET}" -o "${APP_DIR}/Contents/Resources/AppIcon.icns"

echo "==> 编译 Mac-hound (哮天犬) v0.1.0 Beta..."
SWIFT_SOURCES=()
while IFS= read -r file; do
  [ -n "$file" ] && SWIFT_SOURCES+=("$file")
done <<EOF
$(find "${SCRIPT_DIR}/Sources" -type f -name '*.swift' | sort)
EOF
swiftc -O -framework Cocoa -framework SwiftUI \
  "${SWIFT_SOURCES[@]}" \
  -o "${APP_DIR}/Contents/MacOS/MacHound"

cat > "${APP_DIR}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>MacHound</string>
  <key>CFBundleIdentifier</key>
  <string>io.machound.app</string>
  <key>CFBundleName</key>
  <string>MacHound</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>LSUIElement</key>
  <true/>
</dict>
</plist>
EOF

touch "${APP_DIR}"

echo "==> 生成 LaunchAgent 自启配置..."
cat > "${LAUNCH_DIR}/io.machound.app.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>io.machound.app</string>
  <key>ProgramArguments</key>
  <array>
    <string>${APP_DIR}/Contents/MacOS/MacHound</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ProcessType</key>
  <string>Interactive</string>
  <key>StandardOutPath</key>
  <string>${LOG_DIR}/mac-hound.out.log</string>
  <key>StandardErrorPath</key>
  <string>${LOG_DIR}/mac-hound.err.log</string>
</dict>
</plist>
EOF

plutil -lint "${APP_DIR}/Contents/Info.plist" "${LAUNCH_DIR}/io.machound.app.plist"

echo "==> 启动 Mac-hound..."
launchctl bootout "gui/${UID_NUM}" "${LAUNCH_DIR}/io.machound.app.plist" 2>/dev/null || true
launchctl bootstrap "gui/${UID_NUM}" "${LAUNCH_DIR}/io.machound.app.plist"

sleep 2
launchctl list | grep io.machound.app || true
echo "✅ Mac-hound v0.1.0 Beta 编译部署并启动完成！"
