#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
APP_ROOT="$REPO_ROOT/apps/agent/native/sentinel-app"
SENTRY_NOTICE="$APP_ROOT/ThirdParty/Sentry/VENDOR.md"
SENTRY_COMMIT="7961a0365f39d1e72ba4e587c79f6ef147fd613e"

fail() {
  echo "vendor audit: $*" >&2
  exit 1
}

require_file() {
  [[ -f "$1" ]] || fail "missing file: ${1#$REPO_ROOT/}"
}

require_text() {
  grep -Fq -- "$2" "$1" || fail "missing '$2' in ${1#$REPO_ROOT/}"
}

check_local() {
  require_file "$SENTRY_NOTICE"
  require_file "$APP_ROOT/LICENSE"
  require_file "$APP_ROOT/Sentry.xcodeproj/project.pbxproj"
  require_file "$APP_ROOT/Sentry/Sentry.swift"

  require_text "$SENTRY_NOTICE" "Source: https://github.com/Ahua9527/Sentry"
  require_text "$SENTRY_NOTICE" "Baseline commit: $SENTRY_COMMIT"
  require_text "$SENTRY_NOTICE" 'Upstream `Sentry/` is integrated into `../../Sentry/`'
  require_text "$APP_ROOT/LICENSE" "MIT License"
  require_text "$APP_ROOT/Sentry.xcodeproj/project.pbxproj" "PBXFileSystemSynchronizedRootGroup"
  require_text "$APP_ROOT/Sentry.xcodeproj/project.pbxproj" "path = Sentry;"

  local sentry_swift_count
  sentry_swift_count="$(find "$APP_ROOT/Sentry" -maxdepth 1 -type f -name '*.swift' | wc -l | tr -d ' ')"
  [[ "$sentry_swift_count" -gt 0 ]] || fail "integrated Sentry source is empty"

  echo "vendor audit: local provenance and source mappings are valid"
  echo "vendor audit: Sentry baseline $SENTRY_COMMIT ($sentry_swift_count top-level Swift files)"
}

clone_upstream() {
  local work_dir="$1"

  git clone --quiet --filter=blob:none https://github.com/Ahua9527/Sentry.git "$work_dir/Sentry"
  git -C "$work_dir/Sentry" -c advice.detachedHead=false checkout --quiet "$SENTRY_COMMIT"
  [[ "$(git -C "$work_dir/Sentry" rev-parse HEAD)" == "$SENTRY_COMMIT" ]] || fail "Sentry checkout does not match the pinned baseline"
}

emit_diff() {
  local vendor="$1"
  local work_dir diff_status
  [[ "$vendor" == "sentry" ]] || fail "unknown vendor '$vendor' (expected sentry)"

  work_dir="$(mktemp -d "${TMPDIR:-/tmp}/cicada-vendor-audit.XXXXXX")"
  trap "rm -rf '$work_dir'" EXIT
  clone_upstream "$work_dir"

  cp -R "$APP_ROOT/Sentry" "$work_dir/CicadaSentry"
  rm -rf "$work_dir/CicadaSentry/NotchNotification"

  set +e
  (cd "$work_dir" && git diff --no-index --src-prefix=upstream/ --dst-prefix=cicada/ Sentry/Sentry CicadaSentry)
  diff_status=$?
  set -e

  [[ "$diff_status" -le 1 ]] || fail "diff failed with status $diff_status"
}

if [[ $# -eq 0 ]]; then
  check_local
  exit 0
fi

if [[ "$1" == "--diff" && $# -eq 2 ]]; then
  check_local >&2
  emit_diff "$2"
  exit 0
fi

fail "usage: $0 [--diff sentry]"
