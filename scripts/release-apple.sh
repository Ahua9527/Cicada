#!/bin/bash
set -euo pipefail

if [[ $# -ne 4 || ( "$1" != --dry-run && "$1" != --publish ) ]]; then
  echo "用法：bun run release:apple --dry-run|--publish <Mac.dmg> <iOS.ipa> <更新说明.md>" >&2
  exit 1
fi

config="$(dirname "$0")/../apps/Version.xcconfig"
version="$(awk '$1 == "MARKETING_VERSION" { print $3 }' "$config")"
build="$(awk '$1 == "CURRENT_PROJECT_VERSION" { print $3 }' "$config")"

check_version() {
  local platform="$1" plist="$2" actual_version actual_build
  actual_version="$(plutil -extract CFBundleShortVersionString raw "$plist")"
  actual_build="$(plutil -extract CFBundleVersion raw "$plist")"
  if [[ "$actual_version" != "$version" || "$actual_build" != "$build" ]]; then
    echo "$platform 安装包为 $actual_version ($actual_build)，请按共享版本 $version ($build) 重新打包。" >&2
    exit 1
  fi
}

work="$(mktemp -d)"
trap 'rm -f "$work/ios.plist"; rmdir "$work"' EXIT
unzip -p "$3" Payload/Cicada.app/Info.plist > "$work/ios.plist"
check_version iOS "$work/ios.plist"
(
  hdiutil attach -readonly -nobrowse -mountpoint "$work/mac" "$2" >/dev/null
  trap 'hdiutil detach "$work/mac" >/dev/null' EXIT
  check_version macOS "$work/mac/Cicada.app/Contents/Info.plist"
)

args=(release publish --product cicada --version "$version" --build "$build"
  --artifact "macos:arm64:dmg=$2" --artifact "ios:arm64:ipa=$3" --changelog-file "$4" --json)
if [[ "$1" == --dry-run ]]; then
  args+=(--dry-run)
fi
aota "${args[@]}"
