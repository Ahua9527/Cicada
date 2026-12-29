#!/bin/bash
# 对 Release 构建产物 Cicada.app 整体代码签名（框架 → helpers → 主程序），并校验。
# 用法：bash apps/agent/native/sentinel-app/scripts/sign.sh
# 要求：先 bun run build:agent；钥匙串有签名身份（security find-identity -v -p codesigning）。
#   默认取第一个 "Apple Development" 身份，可用 CICADA_SIGN_IDENTITY 覆盖，
#   如 CICADA_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)"。

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SENTINEL_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_PATH="${CICADA_APP_PATH:-$SENTINEL_DIR/.build/DerivedData/Build/Products/Release/Cicada.app}"
APP_ENTITLEMENTS="$SENTINEL_DIR/Sentry/Sentry.entitlements"

# 签名身份：默认自动探测第一个 Apple Development 身份（本机开发/自测），
# 正式发布用 CICADA_SIGN_IDENTITY 显式指定 Developer ID。
IDENTITY="${CICADA_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  IDENTITY="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -1)"
fi
if [ -z "$IDENTITY" ]; then
  echo "❌ 未找到可用签名身份。用 security find-identity -v -p codesigning 检查钥匙串。"
  exit 1
fi

if [ ! -d "$APP_PATH" ]; then
  echo "❌ 未找到构建产物：$APP_PATH"
  echo "   先运行 bun run build:agent"
  exit 1
fi

echo "[sign] identity: $IDENTITY"
echo "[sign] app: $APP_PATH"

SIGN_FLAGS=(--force --options runtime --sign "$IDENTITY")
if [[ "$IDENTITY" == Developer\ ID* ]]; then
  SIGN_FLAGS+=(--timestamp)
fi

# 若未嵌入 provisioning profile，去除受限 entitlement（com.apple.developer.weatherkit），避免 AMFI 启动即 SIGKILL。
EFFECTIVE_ENTITLEMENTS="$APP_ENTITLEMENTS"
TEMP_ENTITLEMENTS=""
cleanup_entitlements() {
  if [ -n "$TEMP_ENTITLEMENTS" ] && [ -f "$TEMP_ENTITLEMENTS" ]; then
    rm -f "$TEMP_ENTITLEMENTS"
  fi
}
trap cleanup_entitlements EXIT

if [ ! -f "$APP_PATH/Contents/embedded.provisionprofile" ] && grep -q "com.apple.developer.weatherkit" "$APP_ENTITLEMENTS"; then
  echo "[sign] warning: no embedded.provisionprofile found; stripping com.apple.developer.weatherkit for launchable local signing"
  TEMP_ENTITLEMENTS="$(mktemp -t cicada-entitlements.XXXXXX.plist)"
  cp "$APP_ENTITLEMENTS" "$TEMP_ENTITLEMENTS"
  /usr/libexec/PlistBuddy -c "Delete :com.apple.developer.weatherkit" "$TEMP_ENTITLEMENTS" >/dev/null 2>&1 || true
  EFFECTIVE_ENTITLEMENTS="$TEMP_ENTITLEMENTS"
fi

# 由内到外：先签 framework 内的嵌套 XPC / App / 独立工具（如 Sparkle 的 Downloader/Installer/Updater/Autoupdate），
# 再签动态库与 .framework bundle，再签 helpers，最后签主程序（Hardened Runtime + entitlements）。
if [ -d "$APP_PATH/Contents/Frameworks" ]; then
  while IFS= read -r XPC; do
    codesign "${SIGN_FLAGS[@]}" "$XPC"
  done < <(find "$APP_PATH/Contents/Frameworks" -type d -name "*.xpc" | sort -r)

  while IFS= read -r NESTED_APP; do
    codesign "${SIGN_FLAGS[@]}" "$NESTED_APP"
  done < <(find "$APP_PATH/Contents/Frameworks" -type d -name "*.app" | sort -r)

  while IFS= read -r AUTOUPDATE; do
    codesign "${SIGN_FLAGS[@]}" "$AUTOUPDATE"
  done < <(find "$APP_PATH/Contents/Frameworks" -type f -name "Autoupdate" | sort)

  while IFS= read -r DYLIB; do
    codesign "${SIGN_FLAGS[@]}" "$DYLIB"
  done < <(find "$APP_PATH/Contents/Frameworks" -type f -name "*.dylib" | sort)

  while IFS= read -r FRAMEWORK; do
    codesign "${SIGN_FLAGS[@]}" "$FRAMEWORK"
  done < <(find "$APP_PATH/Contents/Frameworks" -type d -name "*.framework" | sort -r)
fi

if [ -d "$APP_PATH/Contents/Helpers" ]; then
  for HELPER in "$APP_PATH/Contents/Helpers"/*; do
    [ -f "$HELPER" ] || continue
    codesign "${SIGN_FLAGS[@]}" "$HELPER"
  done
fi

codesign "${SIGN_FLAGS[@]}" --entitlements "$EFFECTIVE_ENTITLEMENTS" "$APP_PATH"

codesign --verify --deep --strict "$APP_PATH"
echo "✅ 签名完成并通过 --deep --strict 校验"
