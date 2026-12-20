#!/usr/bin/env bash
# 使用 headless Chromium 截取 Hadoop Web UI。
# 在受限沙箱中可通过 WEB_NSENTER_PID_FILE 指定进入 Docker 所在网络命名空间的进程 PID。
# 用法：bash scripts/tools/web_shot.sh <url> <out.png> [width] [height]
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/config/hosts.env"

URL="$1"; OUT="$2"; WIDTH="${3:-1600}"; HEIGHT="${4:-1100}"
OUT_ABS="$(readlink -f "$OUT" 2>/dev/null || echo "$OUT")"
mkdir -p "$(dirname "$OUT_ABS")"

CHROME="${CHROME_BIN:-}"
if [[ -z "$CHROME" ]]; then
  for c in chromium chromium-browser google-chrome google-chrome-stable; do
    if command -v "$c" >/dev/null 2>&1; then CHROME="$(command -v "$c")"; break; fi
  done
fi
[[ -n "$CHROME" ]] || { echo "未找到 Chromium/Chrome，请设置 CHROME_BIN" >&2; exit 1; }

RESOLVER="MAP ${MASTER_HOST} ${MASTER_IP}, MAP ${WORKER1_HOST} ${WORKER1_IP}, MAP ${WORKER2_HOST} ${WORKER2_IP}"
PROFILE_DIR="$(mktemp -d /tmp/web-shot-XXXXXX)"
trap 'rm -rf "$PROFILE_DIR"' EXIT

CMD=("$CHROME" --headless=new --no-sandbox --disable-gpu --hide-scrollbars
     --disable-dev-shm-usage --no-first-run --disable-extensions
     --user-data-dir="$PROFILE_DIR"
     --host-resolver-rules="$RESOLVER"
     --window-size="${WIDTH},${HEIGHT}"
     --virtual-time-budget=9000
     --screenshot="$OUT_ABS" "$URL")

if [[ -n "${WEB_NSENTER_PID_FILE:-}" && ! -f "${WEB_NSENTER_PID_FILE}" ]]; then
  WEB_NSENTER_PID_FILE=""
fi
# NS 后端：Chromium 在 holder 网络命名空间内运行，可直接访问 172.30.0.0/24
if [[ -z "${WEB_NSENTER_PID_FILE:-}" && "${NODE_RUNTIME:-docker}" == "ns" ]]; then
  HOLDER_PID_FILE="${NS_HOME:-/home/user/hadoop-ns}/holder.pid"
  [[ -f "$HOLDER_PID_FILE" ]] && WEB_NSENTER_PID_FILE="$HOLDER_PID_FILE"
fi
if [[ -n "${WEB_NSENTER_PID_FILE:-}" && -f "${WEB_NSENTER_PID_FILE}" ]]; then
  PID="$(cat "$WEB_NSENTER_PID_FILE")"
  sudo nsenter -t "$PID" -U -r -n -m \
    env HOME="$HOME" XDG_CONFIG_HOME=/tmp XDG_CACHE_HOME=/tmp "${CMD[@]}" >/dev/null 2>&1
else
  "${CMD[@]}" >/dev/null 2>&1
fi
[[ -s "$OUT_ABS" ]] || { echo "截图输出为空：$OUT_ABS" >&2; exit 1; }
echo "web screenshot saved: $OUT_ABS"