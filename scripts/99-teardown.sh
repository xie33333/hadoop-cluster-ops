#!/usr/bin/env bash
# ============================================================
# 99-teardown.sh
# 目的：销毁 3 个节点（Docker 容器 / NS 节点 rootfs）；默认保留镜像/模板与网络，--purge 一并清理。
# 警告：节点内 /data 数据随删除丢失（实验数据，可重新初始化）。
# 用法：bash scripts/99-teardown.sh [--yes] [--purge]
# ============================================================
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

ASSUME_YES=0
PURGE=0
for a in "$@"; do
  case "$a" in
    --yes|-y) ASSUME_YES=1 ;;
    --purge) PURGE=1 ;;
    *) die "未知参数：$a" ;;
  esac
done

if (( ASSUME_YES == 0 )); then
  echo "将删除节点：$(for n in $NODES; do printf '%s(%s) ' "$n" "$(node_container "$n")"; done)"
  read -r -p "确认继续？[y/N] " ans
  [[ "$ans" == "y" || "$ans" == "y" || "$ans" == "Y" ]] || { echo "已取消"; exit 0; }
fi

docker_require
for n in $NODES; do
  runtime_remove_node "$n"
done
if (( PURGE == 1 )); then
  runtime_cleanup_network
fi
rm -f "$STATE_DIR/profile"
log "清理完成（镜像/根文件系统模板与网络默认保留，便于快速重建）。"