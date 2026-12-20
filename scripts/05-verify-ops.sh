#!/usr/bin/env bash
# ============================================================
# 05-verify-ops.sh
# 目的：自动完成运维验收：
#       1) 副本 3 的 fsck 基线；
#       2) 停止 worker2 DataNode → 观察 Under-replicated → 重启 → 副本恢复 3；
#       3) edits 滚动与 fsimage 检查点（rollEdits + saveNamespace），检查 NameNode/SNN 元数据文件。
# 说明：脚本会短暂停止 worker2 的 DataNode，但不删除任何数据；重启后自动恢复。
# 用法：bash scripts/05-verify-ops.sh
# ============================================================
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

PROFILE="$(current_profile)"
[[ "$PROFILE" == "base" || "$PROFILE" == "ha" ]] || die "集群尚未准备"
docker_require

LOG="$ROOT/evidence/logs/verify-ops-${PROFILE}.log"
: > "$LOG"
PASS=0; FAIL=0
check() {
  local desc="$1"; shift
  if "$@" >>"$LOG" 2>&1; then
    printf '[PASS] %s\n' "$desc" | tee -a "$LOG"; PASS=$((PASS + 1))
  else
    printf '[FAIL] %s\n' "$desc" | tee -a "$LOG"; FAIL=$((FAIL + 1))
  fi
}

active_nn_node() {
  if [[ "$PROFILE" == "base" ]]; then echo "$MASTER_HOST"; return; fi
  if [[ "$(node_exec "$MASTER_HOST" 'hdfs haadmin -getServiceState nn1' 2>/dev/null | tr -d '\r')" == "active" ]]; then
    echo "$MASTER_HOST"
  else
    echo "$WORKER1_HOST"
  fi
}

echo "===== 运维验证时间：$(date '+%F %T %Z')  阶段：${PROFILE} =====" >> "$LOG"

# ---------- 1. 副本 3 基线 ----------
log "1/3 副本 3 的 fsck 基线..."
{
  echo "----- hdfs dfs -stat %r input/sample.txt -----"
  node_exec "$MASTER_HOST" 'hdfs dfs -stat "%n replication=%r blocksize=%b" /exam/wordcount/input/sample.txt'
  echo "----- hdfs fsck input/sample.txt -files -blocks -locations -replicaDetails -----"
  node_exec "$MASTER_HOST" 'hdfs fsck /exam/wordcount/input/sample.txt -files -blocks -locations -replicaDetails'
} >> "$LOG" 2>&1
check "副本因子为 3" bash -c "source '$ROOT/scripts/lib/common.sh'; [[ \$(node_exec '$MASTER_HOST' 'hdfs dfs -stat %r /exam/wordcount/input/sample.txt') == 3 ]]"
check "基线 fsck 健康" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'hdfs fsck /exam/wordcount/input/sample.txt -files -blocks -locations' | grep -q 'HEALTHY'"
check "基线平均副本数 3.0" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'hdfs fsck /exam/wordcount/input/sample.txt -files -blocks -locations' | grep -q 'Average block replication:.*3\.0'"

# ---------- 2. DataNode 宕机与恢复 ----------
log "2/3 停止 worker2 的 DataNode（SIGTERM，数据目录保留，可恢复）..."
DN_PID="$(node_exec "$WORKER2_HOST" "jps -l | awk '\$2==\"org.apache.hadoop.hdfs.server.datanode.DataNode\"{print \$1}'" | tr -d '\r' | head -1)"
[[ -n "$DN_PID" ]] || die "找不到 worker2 的 DataNode 进程"
node_exec "$WORKER2_HOST" "kill $DN_PID" | tee -a "$LOG" || true

dead_ok() { node_exec "$MASTER_HOST" 'hdfs dfsadmin -report' 2>/dev/null | grep -q 'Dead datanodes (1)'; }
wait_until 90 "NameNode 将 worker2 标记为 Dead（Live=2, Dead=1）" dead_ok || true
{
  echo "----- 宕机后 jps -l @ worker2 -----"
  node_exec "$WORKER2_HOST" 'jps -l'
  echo "----- 宕机后 dfsadmin -report 摘要 -----"
  node_exec "$MASTER_HOST" "hdfs dfsadmin -report | grep -E 'Live datanodes|Dead datanodes'"
  echo "----- 宕机后 fsck -----"
  node_exec "$MASTER_HOST" 'hdfs fsck /exam/wordcount/input/sample.txt -files -blocks -locations -replicaDetails'
} >> "$LOG" 2>&1
check "宕机后 Live datanodes = 2" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'hdfs dfsadmin -report' | grep -q 'Live datanodes (2)'"
check "宕机后 Dead datanodes = 1" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'hdfs dfsadmin -report' | grep -q 'Dead datanodes (1)'"
check "宕机后 fsck 报告 Under-replicated blocks" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'hdfs fsck /exam/wordcount/input/sample.txt -files -blocks -locations' | grep -qE 'Under-replicated blocks:[[:space:]]+[1-9]'"

log "重启 worker2 的 DataNode，等待副本恢复到 3..."
node_exec "$WORKER2_HOST" 'hdfs --daemon start datanode' | tee -a "$LOG"
recovered_ok() {
  node_exec "$MASTER_HOST" 'hdfs dfsadmin -report' 2>/dev/null | grep -q 'Live datanodes (3)' \
    && ! node_exec "$MASTER_HOST" 'hdfs dfsadmin -report' 2>/dev/null | grep -q 'Dead datanodes' \
    && node_exec "$MASTER_HOST" 'hdfs fsck /exam/wordcount/input/sample.txt -files -blocks -locations' 2>/dev/null | grep -qE 'Under-replicated blocks:[[:space:]]+0'
}
wait_until 120 "DataNode 恢复、副本补齐至 3、Under-replicated=0" recovered_ok || true
{
  echo "----- 恢复后 jps -l @ worker2 -----"
  node_exec "$WORKER2_HOST" 'jps -l'
  echo "----- 恢复后 dfsadmin -report 摘要 -----"
  node_exec "$MASTER_HOST" "hdfs dfsadmin -report | grep -E 'Live datanodes|Dead datanodes'"
  echo "----- 恢复后 fsck -----"
  node_exec "$MASTER_HOST" 'hdfs fsck /exam/wordcount/input/sample.txt -files -blocks -locations'
} >> "$LOG" 2>&1
check "恢复后 Live datanodes = 3" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'hdfs dfsadmin -report' | grep -q 'Live datanodes (3)'"
check "恢复后 fsck 健康" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'hdfs fsck /exam/wordcount/input/sample.txt -files -blocks -locations' | grep -q 'HEALTHY'"
check "恢复后平均副本数 3.0" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'hdfs fsck /exam/wordcount/input/sample.txt -files -blocks -locations' | grep -q 'Average block replication:.*3\.0'"

# ---------- 3. edits / fsimage 检查点 ----------
log "3/3 edits 滚动与 fsimage 检查点..."
{
  echo "----- rollEdits -----"
  node_exec "$MASTER_HOST" 'hdfs dfsadmin -rollEdits'
  echo "----- saveNamespace（先进入安全模式） -----"
  node_exec "$MASTER_HOST" 'hdfs dfsadmin -safemode enter'
  node_exec "$MASTER_HOST" 'hdfs dfsadmin -saveNamespace'
  node_exec "$MASTER_HOST" 'hdfs dfsadmin -safemode leave'
  echo "----- active NameNode 元数据目录 -----"
  ACTIVE="$(active_nn_node)"
  echo "active_nn=$ACTIVE"
  node_exec "$ACTIVE" 'ls -lh /data/hadoop/name/current/'
} >> "$LOG" 2>&1
ACTIVE="$(active_nn_node)"
check "active NameNode 生成 fsimage 文件" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$ACTIVE' 'ls /data/hadoop/name/current/fsimage_[0-9]*' | grep -q fsimage"
check "active NameNode 存在 edits 文件" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$ACTIVE' 'ls /data/hadoop/name/current/edits_[0-9]*' | grep -q edits"

if [[ "$PROFILE" == "base" ]]; then
  log "等待 SecondaryNameNode 自动检查点（checkpoint.period=60s）..."
  snn_image_ok() { node_exec "$WORKER2_HOST" 'ls /data/hadoop/namesecondary/current/fsimage_[0-9]*' >/dev/null 2>&1; }
  wait_until 150 "SecondaryNameNode 生成检查点 fsimage" snn_image_ok || true
  {
    echo "----- SecondaryNameNode 检查点目录 -----"
    node_exec "$WORKER2_HOST" 'ls -lh /data/hadoop/namesecondary/current/'
    echo "----- SecondaryNameNode 日志中的 Checkpoint 记录 -----"
    node_exec "$WORKER2_HOST" "grep -E 'Checkpoint|checkpoint' /data/hadoop/logs/hadoop-root-secondarynamenode-worker2.log | tail -8"
  } >> "$LOG" 2>&1
  check "SecondaryNameNode 生成 fsimage 检查点" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$WORKER2_HOST' 'ls /data/hadoop/namesecondary/current/fsimage_[0-9]*' | grep -q fsimage"
else
  log "HA：等待 Standby NameNode 自动检查点（checkpoint.period=60s）..."
  STANDBY="$(active_nn_node | sed "s/^${MASTER_HOST}$/${WORKER1_HOST}/; s/^${WORKER1_HOST}$/${MASTER_HOST}/")"
  standby_ok() { node_exec "$STANDBY" 'ls /data/hadoop/name/current/fsimage_[0-9]*' >/dev/null 2>&1; }
  wait_until 150 "Standby NameNode 元数据目录存在 fsimage" standby_ok || true
  {
    echo "----- Standby NameNode 元数据目录 -----"
    echo "standby_nn=$STANDBY"
    node_exec "$STANDBY" 'ls -lh /data/hadoop/name/current/'
  } >> "$LOG" 2>&1
  check "Standby NameNode 存在 fsimage 检查点" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$STANDBY' 'ls /data/hadoop/name/current/fsimage_[0-9]*' | grep -q fsimage"
fi

echo "===== 结果：PASS=${PASS} FAIL=${FAIL} =====" | tee -a "$LOG"
(( FAIL == 0 )) || exit 1