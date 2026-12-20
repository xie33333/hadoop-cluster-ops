#!/usr/bin/env bash
# capture.py 与外部脚本的统一入口：在节点内执行任意命令，屏蔽 docker/ns 后端差异。
# 用法：bash scripts/tools/node_exec_helper.sh <node> '<command>'
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/scripts/lib/common.sh"
node_exec "$1" "$2"