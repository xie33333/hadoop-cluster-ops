#!/usr/bin/env bash
# ============================================================
# 06-init-ha.sh（仅 HA 阶段）
# 目的：初始化 HA 元数据：启动 ZK 与 JournalNode → 格式化 ZK 选主节点 →
#       格式化 nn1 → 启动 nn1 → 在 worker1 执行 bootstrapStandby 同步 nn2 元数据。
# 幂等：ZK 已格式化、NameNode 已有 VERSION 时自动跳过。
# 用法：bash scripts/06-init-ha.sh
# ============================================================
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

PROFILE="$(current_profile)"
[[ "$PROFILE" == "ha" ]] || die "当前阶段为 '${PROFILE}'，请先以 HA 阶段准备节点：bash scripts/00-provision-nodes.sh ha"
docker_require

NN_PATTERN='[o]rg.apache.hadoop.hdfs.server.namenode.NameNode'
JN_PATTERN='[o]rg.apache.hadoop.hdfs.qjournal.server.JournalNode'

log "1/5 启动 3 节点 ZooKeeper..."
for n in $NODES; do zk_start "$n"; done

zk_ok() {
  local n
  for n in $NODES; do
    node_exec "$n" 'echo ruok | nc -w 1 127.0.0.1 2181 2>/dev/null | grep -q imok' >/dev/null 2>&1 || return 1
  done
}
wait_until 40 "ZooKeeper 3 节点 ruok=imok" zk_ok || die "ZooKeeper 未全部就绪，检查 /data/zookeeper/logs"

log "2/5 启动 3 节点 JournalNode..."
for n in $NODES; do
  start_hadoop_daemon "$n" hdfs journalnode "$JN_PATTERN"
done
jn_ok() {
  local n
  for n in $NODES; do
    node_exec "$n" "timeout 2 bash -c '</dev/tcp/127.0.0.1/8485' >/dev/null 2>&1" >/dev/null 2>&1 || return 1
  done
}
wait_until 40 "JournalNode 3 节点 8485 端口" jn_ok || die "JournalNode 未全部就绪"

log "3/5 格式化 ZooKeeper 中的 HA 选主节点（仅首次）..."
if node_exec "$MASTER_HOST" 'test -f /data/hadoop/.zkfc-formatted' 2>/dev/null; then
  log "ZKFC 选主节点已格式化，跳过（幂等）"
else
  node_exec "$MASTER_HOST" 'hdfs zkfc -formatZK' 2>&1 | tee "$ROOT/evidence/logs/init-ha-formatzk.log"
  node_exec "$MASTER_HOST" 'touch /data/hadoop/.zkfc-formatted'
fi

log "4/5 格式化 nn1（master）并初始化 QJM 共享编辑日志..."
if node_exec "$MASTER_HOST" 'test -f /data/hadoop/name/current/VERSION' 2>/dev/null; then
  log "nn1 元数据已存在，跳过格式化（幂等）"
else
  node_exec "$MASTER_HOST" 'hdfs namenode -format -nonInteractive -clusterid cluster-hadoop-ha' 2>&1 | tee "$ROOT/evidence/logs/init-ha-format-nn1.log"
fi

# 启动 nn1（此时尚未启动 ZKFC，nn1 处于 standby，可响应 RPC 供 bootstrapStandby 拉取元数据）
start_hadoop_daemon "$MASTER_HOST" hdfs namenode "$NN_PATTERN"
nn1_ready() { node_exec "$MASTER_HOST" "timeout 2 bash -c '</dev/tcp/$MASTER_IP/8020' >/dev/null 2>&1"; }
wait_until 90 "nn1 RPC 可访问" nn1_ready || die "nn1 未启动，检查 /data/hadoop/logs/hadoop-root-namenode-master.log"

log "5/5 在 worker1 执行 bootstrapStandby 同步 nn2 元数据..."
if node_exec "$WORKER1_HOST" 'test -f /data/hadoop/name/current/VERSION' 2>/dev/null; then
  log "nn2 元数据已存在，跳过 bootstrapStandby（幂等）"
else
  node_exec "$WORKER1_HOST" 'hdfs namenode -bootstrapStandby -nonInteractive' 2>&1 | tee "$ROOT/evidence/logs/init-ha-bootstrap-standby.log"
fi

log "HA 初始化完成。下一步执行：bash scripts/02-start-cluster.sh"