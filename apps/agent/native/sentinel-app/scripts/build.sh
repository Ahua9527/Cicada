#!/bin/bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/.build"
CONFIGURATION="${CONFIGURATION:-Release}"
APP_NAME="${CICADA_APP_NAME:-Cicada}"
LEGACY_APP_NAME="Sentry"
HELPERS_SOURCE_DIR="${CICADA_HELPERS_SOURCE_DIR:-$ROOT_DIR/../../swift/.build/release}"
REQUIRE_HELPERS=0
if [ -n "${CICADA_HELPERS_SOURCE_DIR:-}" ]; then
  REQUIRE_HELPERS=1
fi

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "❌ 未检测到 xcodebuild。请安装 Xcode。"
  exit 1
fi

cd "$ROOT_DIR"

xcodebuild \
  -project Sentry.xcodeproj \
  -scheme Sentry \
  -configuration "$CONFIGURATION" \
  -destination "platform=macOS" \
  -derivedDataPath "$BUILD_DIR/DerivedData" \
  CODE_SIGNING_ALLOWED=NO \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) CICADA_DISABLE_SIGNATURE_VALIDATION' \
  build

APP_PATH="$BUILD_DIR/DerivedData/Build/Products/$CONFIGURATION/$APP_NAME.app"
HELPERS_DIR="$APP_PATH/Contents/Helpers"
HELPERS=(cicada cicada-agent cicada-sleephold)

if [ -d "$HELPERS_SOURCE_DIR" ]; then
  mkdir -p "$HELPERS_DIR"
  for HELPER in "${HELPERS[@]}"; do
    SOURCE="$HELPERS_SOURCE_DIR/$HELPER"
    if [ ! -x "$SOURCE" ]; then
      echo "❌ missing executable helper: $SOURCE"
      exit 1
    fi
    cp -f "$SOURCE" "$HELPERS_DIR/$HELPER"
    chmod +x "$HELPERS_DIR/$HELPER"
  done
  echo "✅ Helpers embedded in $APP_PATH/Contents/Helpers"

  # 嵌入 macOS 13+ SMAppService 原生后台代理配置，使沙箱内 Cicada.app 可原生注册并启动 cicada-agent
  LAUNCH_AGENTS_DIR="$APP_PATH/Contents/Library/LaunchAgents"
  mkdir -p "$LAUNCH_AGENTS_DIR"
  cat > "$LAUNCH_AGENTS_DIR/com.cicada.agent.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.cicada.agent</string>
  <key>BundleProgram</key>
  <string>Contents/Helpers/cicada-agent</string>
  <key>AssociatedBundleIdentifiers</key>
  <array>
    <string>com.ahua.cicada</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <dict>
    <key>Crashed</key>
    <true/>
  </dict>
</dict>
</plist>
EOF
  echo "✅ SMAppService plist embedded in $LAUNCH_AGENTS_DIR/com.cicada.agent.plist"

  # 同步嵌入 SMAppService.daemon 所需的 LaunchDaemon plist，支持 App 内一键免命令行注册合盖防休眠守护。
  LAUNCH_DAEMONS_DIR="$APP_PATH/Contents/Library/LaunchDaemons"
  mkdir -p "$LAUNCH_DAEMONS_DIR"
  cat > "$LAUNCH_DAEMONS_DIR/com.cicada.sleephold.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.cicada.sleephold</string>
  <key>BundleProgram</key>
  <string>Contents/Helpers/cicada-sleephold</string>
  <key>AssociatedBundleIdentifiers</key>
  <array>
    <string>com.ahua.cicada</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <dict>
    <key>Crashed</key>
    <true/>
  </dict>
</dict>
</plist>
EOF
  echo "✅ SMAppService daemon plist embedded in $LAUNCH_DAEMONS_DIR/com.cicada.sleephold.plist"
elif [ "$REQUIRE_HELPERS" -eq 1 ]; then
  echo "❌ helper source directory not found: $HELPERS_SOURCE_DIR"
  exit 1
else
  echo "[sentinel] helper source directory not found; skipping helper embedding"
fi

echo "✅ Sentinel app artifact: $APP_PATH"
