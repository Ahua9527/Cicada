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

# 若为 Developer ID 签名且包内尚未嵌入描述文件，尝试自动匹配本机 Direct Distribution provisioning profile（用于保留 WeatherKit 等受限能力）。
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP_PATH/Contents/Info.plist" 2>/dev/null || echo "com.ahua.cicada")"
if [ ! -f "$APP_PATH/Contents/embedded.provisionprofile" ]; then
  if [ -n "${CICADA_PROVISIONING_PROFILE:-}" ] && [ -f "$CICADA_PROVISIONING_PROFILE" ]; then
    cp -f "$CICADA_PROVISIONING_PROFILE" "$APP_PATH/Contents/embedded.provisionprofile"
    echo "[sign] embedded provisioning profile from CICADA_PROVISIONING_PROFILE"
  elif [[ "$IDENTITY" == Developer\ ID* ]]; then
    PROFILE_TEAM="$(printf '%s' "$IDENTITY" | sed -n 's/.*(\([A-Z0-9]\{10\}\)).*/\1/p')"
    MATCHED_PROFILE="$(python3 - "$BUNDLE_ID" "$PROFILE_TEAM" "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" << 'PY'
import datetime, glob, os, plistlib, subprocess, sys

bundle_id, team_id, profiles_dir = sys.argv[1:4]
if not os.path.isdir(profiles_dir):
    sys.exit(0)

now = datetime.datetime.now(datetime.timezone.utc)
best_path = None
best_exp = None
for path in glob.glob(os.path.join(profiles_dir, "*.provisionprofile")):
    res = subprocess.run(["security", "cms", "-D", "-i", path], capture_output=True)
    if res.returncode != 0:
        continue
    try:
        plist = plistlib.loads(res.stdout)
    except Exception:
        continue
    if not plist.get("ProvisionsAllDevices"):
        continue
    exp = plist.get("ExpirationDate")
    if isinstance(exp, datetime.datetime):
        if exp.tzinfo is None:
            exp = exp.replace(tzinfo=datetime.timezone.utc)
        if exp <= now:
            continue
    ent = plist.get("Entitlements", {})
    app_id = ent.get("com.apple.application-identifier", "")
    prof_team = ent.get("com.apple.developer.team-identifier", "")
    if team_id and prof_team != team_id:
        continue
    if app_id != f"{prof_team}.{bundle_id}":
        continue
    if best_exp is None or (exp and exp > best_exp):
        best_path = path
        best_exp = exp

if best_path:
    print(best_path)
PY
)"
    if [ -n "$MATCHED_PROFILE" ] && [ -f "$MATCHED_PROFILE" ]; then
      cp -f "$MATCHED_PROFILE" "$APP_PATH/Contents/embedded.provisionprofile"
      echo "[sign] embedded Direct provisioning profile: $(basename "$MATCHED_PROFILE")"
    fi
  fi
fi

# 根据是否存在 embedded.provisionprofile 准备最终 entitlements：
# - 有 profile：补齐 application-identifier / team-identifier（与 xcodebuild -exportArchive 对齐），完整保留 WeatherKit 权限；
# - 无 profile：去除受限 entitlement（com.apple.developer.weatherkit），避免 AMFI 启动即 SIGKILL。
EFFECTIVE_ENTITLEMENTS="$APP_ENTITLEMENTS"
TEMP_ENTITLEMENTS=""
cleanup_entitlements() {
  if [ -n "$TEMP_ENTITLEMENTS" ] && [ -f "$TEMP_ENTITLEMENTS" ]; then
    rm -f "$TEMP_ENTITLEMENTS"
  fi
}
trap cleanup_entitlements EXIT

if [ -f "$APP_PATH/Contents/embedded.provisionprofile" ]; then
  TEMP_ENTITLEMENTS="$(mktemp -t cicada-entitlements.XXXXXX.plist)"
  python3 - "$APP_ENTITLEMENTS" "$APP_PATH/Contents/embedded.provisionprofile" "$TEMP_ENTITLEMENTS" << 'PY'
import plistlib, subprocess, sys

ent_path, prof_path, out_path = sys.argv[1:4]
with open(ent_path, "rb") as fh:
    ent = plistlib.load(fh)
res = subprocess.run(["security", "cms", "-D", "-i", prof_path], capture_output=True, check=True)
prof = plistlib.loads(res.stdout)
prof_ent = prof.get("Entitlements", {})
for key in ("com.apple.application-identifier", "com.apple.developer.team-identifier"):
    if key in prof_ent and key not in ent:
        ent[key] = prof_ent[key]
with open(out_path, "wb") as fh:
    plistlib.dump(ent, fh, fmt=plistlib.FMT_XML)
PY
  EFFECTIVE_ENTITLEMENTS="$TEMP_ENTITLEMENTS"
elif grep -q "com.apple.developer.weatherkit" "$APP_ENTITLEMENTS"; then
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
