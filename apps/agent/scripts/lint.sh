#!/bin/bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR/swift"

echo "[lint] 执行 swift build 作为语法/编译校验"
swift build

echo "[lint] 执行 sentinel app Debug 编译校验"
cd "$ROOT_DIR/native/sentinel-app"
BUILD_LOG="$(mktemp -t cicada-lint-xcodebuild.XXXXXX)"
trap 'rm -f "$BUILD_LOG"' EXIT
if ! xcodebuild \
  -project Sentry.xcodeproj \
  -scheme Sentry \
  -configuration Debug \
  -destination "platform=macOS" \
  CODE_SIGNING_ALLOWED=NO \
  build >"$BUILD_LOG" 2>&1; then
  grep -E "error:|fatal error:|\*\* BUILD FAILED \*\*" "$BUILD_LOG" | tail -n 80 >&2 || true
  tail -n 60 "$BUILD_LOG" >&2 || true
  exit 65
fi
