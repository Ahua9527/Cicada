#!/bin/bash
set -euo pipefail

if [[ $# -ne 4 || ( "$1" != --dry-run && "$1" != --publish ) ]]; then
  echo "用法：bun run release:apple --dry-run|--publish <Mac.dmg> <iOS.ipa> <更新说明.md>" >&2
  exit 1
fi

MODE="$1"
MAC_DMG="$2"
IOS_IPA="$3"
CHANGELOG_FILE="$4"

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
config="$ROOT_DIR/apps/Version.xcconfig"
version="$(awk '$1 == "MARKETING_VERSION" { print $3 }' "$config")"
build="$(awk '$1 == "CURRENT_PROJECT_VERSION" { print $3 }' "$config")"

abs_path() {
  python3 -c 'import os, sys; print(os.path.abspath(sys.argv[1]))' "$1"
}

MAC_DMG_ABS="$(abs_path "$MAC_DMG")"
IOS_IPA_ABS="$(abs_path "$IOS_IPA")"
CHANGELOG_ABS="$(abs_path "$CHANGELOG_FILE")"

check_version() {
  local platform="$1" plist="$2" actual_version actual_build
  actual_version="$(plutil -extract CFBundleShortVersionString raw "$plist")"
  actual_build="$(plutil -extract CFBundleVersion raw "$plist")"
  if [[ "$actual_version" != "$version" || "$actual_build" != "$build" ]]; then
    echo "$platform 安装包为 $actual_version ($actual_build)，请按共享版本 $version ($build) 重新打包。" >&2
    exit 1
  fi
}

find_sign_update() {
  if [[ -n "${SPARKLE_SIGN_UPDATE:-}" && -x "${SPARKLE_SIGN_UPDATE}" ]]; then
    echo "$SPARKLE_SIGN_UPDATE"
    return 0
  fi
  if command -v sign_update >/dev/null 2>&1; then
    command -v sign_update
    return 0
  fi
  local local_bin="$ROOT_DIR/apps/agent/native/sentinel-app/.build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update"
  if [[ -x "$local_bin" ]]; then
    echo "$local_bin"
    return 0
  fi
  local derived_bin
  derived_bin="$(find "$HOME/Library/Developer/Xcode/DerivedData" -maxdepth 6 -path '*/sparkle/Sparkle/bin/sign_update' -perm -111 2>/dev/null | head -n 1 || true)"
  if [[ -n "$derived_bin" && -x "$derived_bin" ]]; then
    echo "$derived_bin"
    return 0
  fi
  return 1
}

resolve_sparkle_signature() {
  if [[ -n "${CICADA_SPARKLE_ED_SIGNATURE:-}" ]]; then
    echo "$CICADA_SPARKLE_ED_SIGNATURE"
    return 0
  fi
  local sign_bin
  if ! sign_bin="$(find_sign_update)"; then
    return 1
  fi
  local sign_args=(-p)
  if [[ -n "${CICADA_SPARKLE_PRIVATE_KEY_FILE:-}" ]]; then
    sign_args+=(-f "$CICADA_SPARKLE_PRIVATE_KEY_FILE")
  elif [[ -n "${CICADA_SPARKLE_KEYCHAIN_ACCOUNT:-}" ]]; then
    sign_args+=(--account "$CICADA_SPARKLE_KEYCHAIN_ACCOUNT")
  fi
  "$sign_bin" "${sign_args[@]}" "$MAC_DMG_ABS"
}

validate_ed25519_signature() {
  python3 - "$1" << 'PY'
import base64, sys
sig = sys.argv[1].strip()
try:
    raw = base64.b64decode(sig, validate=True)
except Exception:
    sys.exit(1)
sys.exit(0 if len(raw) == 64 else 1)
PY
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

unzip -p "$IOS_IPA_ABS" Payload/Cicada.app/Info.plist > "$work/ios.plist"
check_version iOS "$work/ios.plist"

(
  hdiutil attach -readonly -nobrowse -mountpoint "$work/mac" "$MAC_DMG_ABS" >/dev/null
  trap 'hdiutil detach "$work/mac" >/dev/null' EXIT
  mac_plist="$work/mac/Cicada.app/Contents/Info.plist"
  check_version macOS "$mac_plist"
  feed_url="$(plutil -extract SUFeedURL raw "$mac_plist" 2>/dev/null || true)"
  pub_key="$(plutil -extract SUPublicEDKey raw "$mac_plist" 2>/dev/null || true)"
  if [[ -z "$feed_url" || -z "$pub_key" ]]; then
    echo "macOS 安装包缺少 Sparkle 配置（SUFeedURL / SUPublicEDKey），无法发布自动更新。" >&2
    exit 1
  fi
  mac_app="$work/mac/Cicada.app"
  if [[ "$MODE" == --publish ]]; then
    mac_codesign_info="$(codesign -dvv "$mac_app" 2>&1 || true)"
    if [[ "$mac_codesign_info" != *"Authority=Developer ID Application:"* ]]; then
      echo "macOS 安装包必须使用 Developer ID Application 证书正式签名，禁止发布开发证书构建。" >&2
      exit 1
    fi
    if ! xcrun stapler validate "$MAC_DMG_ABS" >/dev/null 2>&1; then
      echo "macOS DMG 尚未完成 Apple 公证并装订票据（stapler validate 失败）。" >&2
      exit 1
    fi
    mac_entitlements="$(codesign -d --entitlements :- "$mac_app" 2>/dev/null || true)"
    if [[ ! -f "$mac_app/Contents/embedded.provisionprofile" ]] || [[ "$mac_entitlements" != *"com.apple.developer.weatherkit"* ]]; then
      echo "macOS 安装包缺少 embedded.provisionprofile 或 com.apple.developer.weatherkit 权限，发布后会退回本机模拟天气。" >&2
      exit 1
    fi
  fi
)

SPARKLE_SIG=""
if SPARKLE_SIG="$(resolve_sparkle_signature 2>/dev/null)"; then
  SPARKLE_SIG="$(printf '%s' "$SPARKLE_SIG" | tr -d '[:space:]')"
fi

if [[ -n "$SPARKLE_SIG" ]]; then
  if ! validate_ed25519_signature "$SPARKLE_SIG"; then
    echo "Sparkle EdDSA 签名格式无效（须为 Base64 编码的 64 字节 Ed25519 签名）。" >&2
    exit 1
  fi
elif [[ "$MODE" == --publish ]]; then
  echo "缺少 macOS DMG 的 Sparkle EdDSA 签名。请确保已配置 Sparkle 签名密钥并安装 sign_update，或设置 CICADA_SPARKLE_ED_SIGNATURE / CICADA_SPARKLE_PRIVATE_KEY_FILE / CICADA_SPARKLE_KEYCHAIN_ACCOUNT。" >&2
  exit 1
else
  echo "⚠️  dry-run：未检测到 Sparkle EdDSA 签名（正式发布 --publish 时将强制要求提供）。" >&2
fi

python3 - "$work/manifest.json" "$version" "$build" "$CHANGELOG_ABS" "$MAC_DMG_ABS" "$IOS_IPA_ABS" "$SPARKLE_SIG" << 'PY'
import json, sys

manifest_path, version, build, changelog_file, mac_dmg, ios_ipa, sparkle_sig = sys.argv[1:]
mac_artifact = {
    "file": mac_dmg,
    "platform": "macos",
    "arch": "arm64",
    "installer_type": "dmg",
}
if sparkle_sig:
    mac_artifact["sparkle_ed_signature"] = sparkle_sig

manifest = {
    "product": "cicada",
    "version": version,
    "build": int(build),
    "changelog_file": changelog_file,
    "artifacts": [
        mac_artifact,
        {
            "file": ios_ipa,
            "platform": "ios",
            "arch": "arm64",
            "installer_type": "ipa",
        },
    ],
}
with open(manifest_path, "w", encoding="utf-8") as fh:
    json.dump(manifest, fh, ensure_ascii=False, indent=2)
PY

args=(release publish --manifest "$work/manifest.json" --json)
if [[ "$MODE" == --dry-run ]]; then
  args+=(--dry-run)
fi
aota "${args[@]}"
