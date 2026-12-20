#!/usr/bin/env bash
# ============================================================
# 01-init-hdfs.sh（仅 BASE 阶段）
# 目的：首次格式化 NameNode 元数据目录；幂等：已存在 VERSION 则跳过，避免误清元数据。
# ============================================================
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

PROFILE="$(current_profile)"
[[ "$PROFILE" == "base" ]] || die "当前阶段为 '${PROFILE}'，本脚本仅用于 BASE；HA 阶段请执行 scripts/06-init-ha.sh"
docker_require

if node_exec "$MASTER_HOST" 'test -f /data/hadoop/name/current/VERSION' 2>/dev/null; then
  log "NameNode 元数据已存在（/data/hadoop/name/current/VERSION），跳过格式化（幂等）"
  exit 0
fi

log "格式化 NameNode（master）..."
node_exec "$MASTER_HOST" 'hdfs namenode -format -nonInteractive' 2>&1 | tee "$ROOT/evidence/logs/init-hdfs-format.log"
log "NameNode 格式化完成。"