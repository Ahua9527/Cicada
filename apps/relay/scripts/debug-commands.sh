#!/usr/bin/env bash
# 通过 Relay 的 /v1/control/command 逐条冒烟测试设备命令。
# 用法：RELAY_URL=https://relay.example.com DEVICE_ID=MAC_... CICADA_TOKEN=cicada_tk_... bash apps/relay/scripts/debug-commands.sh [命令白名单(逗号分隔)]
set -euo pipefail

RELAY_URL="${RELAY_URL:?需要 RELAY_URL（例如 https://relay.example.com 或 http://localhost:8787）}"
RELAY_URL="${RELAY_URL%/}"
DEVICE_ID="${DEVICE_ID:?需要 DEVICE_ID（MAC_<32位十六进制>）}"
TOKEN="${CICADA_TOKEN:?需要 CICADA_TOKEN（cicada grant create 输出）}"

ONLY="${1:-}"
COMMANDS=(ping status wake sleep_displays sentry_status work_session_start work_session_stop)

for cmd in "${COMMANDS[@]}"; do
  if [[ -n "$ONLY" && ",$ONLY," != *",$cmd,"* ]]; then
    continue
  fi
  echo "==> $cmd"
  PAYLOAD="$(bun -e 'console.log(JSON.stringify({ device_id: process.argv[1], command: process.argv[2] }))' "$DEVICE_ID" "$cmd")"
  curl -sS -X POST "$RELAY_URL/v1/control/command" \
    -H "Authorization: Bearer $TOKEN" \
    -H "Content-Type: application/json" \
    -d "$PAYLOAD"
  echo ""
done
