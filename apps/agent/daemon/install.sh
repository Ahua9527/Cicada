#!/bin/bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

resolve_cicada_bin() {
  for candidate in \
    "/Applications/Cicada.app/Contents/Helpers/cicada" \
    "$ROOT_DIR/swift/.build/release/cicada" \
    "$HOME/.cicada/bin/cicada"; do
    if [ -x "$candidate" ]; then
      echo "$candidate"
      return 0
    fi
  done
  return 1
}

echo "================================"
echo "Cicada Daemon 安装（Swift Runtime）"
echo "================================"

if ! CICADA_BIN="$(resolve_cicada_bin)"; then
  echo "[1/2] 未检测到 cicada 二进制，先执行 Swift 构建"
  bash "$ROOT_DIR/scripts/build.sh"
  CICADA_BIN="$ROOT_DIR/swift/.build/release/cicada"
else
  echo "[1/2] 检测到 cicada 二进制: $CICADA_BIN"
fi

echo "[2/2] 安装 daemon LaunchAgent"
"$CICADA_BIN" advanced daemon install

echo "✅ 安装完成"
