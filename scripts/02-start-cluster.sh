#!/usr/bin/env bash
# ============================================================
# 02-start-cluster.sh
# 目的：按当前阶段（base / ha）以正确顺序启动集群；已运行的守护进程自动跳过（幂等）。
# 用法：bash scripts/02-start-cluster.sh
# ============================================================
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

PROFILE="$(current_profile)"
[[ "$PROFILE" == "base" || "$PROFILE" == "ha" ]] || die "尚未准备节点，请先执行 scripts/00-provision-nodes.sh [base|ha]"
docker_require

NN_PATTERN='[o]rg.apache.hadoop.hdfs.server.namenode.NameNode'
DN_PATTERN='[o]rg.apache.hadoop.hdfs.server.datanode.DataNode'
SNN_PATTERN='[o]rg.apache.hadoop.hdfs.server.namenode.SecondaryNameNode'
JN_PATTERN='[o]rg.apache.hadoop.hdfs.qjournal.server.JournalNode'
ZKFC_PATTERN='[o]rg.apache.hadoop.hdfs.server.namenode.ha.ZKFailoverController|[D]FSZKFailoverController'
RM_PATTERN='[o]rg.apache.hadoop.yarn.server.resourcemanager.ResourceManager'
NM_PATTERN='[o]rg.apache.hadoop.yarn.server.nodemanager.NodeManager'
JHS_PATTERN='[o]rg.apache.hadoop.mapreduce.v2.hs.JobHistoryServer'

rpc_ready() {
  # 用 TCP 8020 端口探测代替 hdfs dfsadmin：NN 未就绪时 RPC 客户端会重试 45s，探测会拖慢启动
  local node="$1" ip; ip="$(node_ip "$node")"
  node_exec "$node" "timeout 2 bash -c '</dev/tcp/$ip/8020' >/dev/null 2>&1"
}

start_datanodes_and_yarn() {
  local n
  for n in $NODES; do
    start_hadoop_daemon "$n" hdfs datanode "$DN_PATTERN"
  done
  start_hadoop_daemon "$MASTER_HOST" yarn resourcemanager "$RM_PATTERN"
  for n in $NODES; do
    start_hadoop_daemon "$n" yarn nodemanager "$NM_PATTERN"
  done
  start_hadoop_daemon "$MASTER_HOST" mapred historyserver "$JHS_PATTERN"
}

if [[ "$PROFILE" == "base" ]]; then
  log "========== 启动 BASE 集群（单 NameNode + SecondaryNameNode） =========="
  matrix_ok=1
  node_exec "$MASTER_HOST" 'test -f /data/hadoop/name/current/VERSION' 2>/dev/null \
    || die "NameNode 尚未格式化，请先执行：bash scripts/01-init-hdfs.sh"

  start_hadoop_daemon "$MASTER_HOST" hdfs namenode "$NN_PATTERN"
  wait_until 90 "NameNode RPC" rpc_ready "$MASTER_HOST" || die "NameNode 启动失败，检查 $DATA_ROOT/logs"

  start_datanodes_and_yarn
  start_hadoop_daemon "$WORKER2_HOST" hdfs secondarynamenode "$SNN_PATTERN"

  log "等待 HDFS 退出安全模式（需 3 个 DataNode 注册）..."
  node_exec "$MASTER_HOST" 'timeout 120 hdfs dfsadmin -safemode wait' || die "HDFS 仍在安全模式"
  node_exec "$MASTER_HOST" 'hdfs dfsadmin -safemode get'
else
  log "========== 启动 HA 集群（2 NameNode + 3 JournalNode + 3 ZooKeeper + ZKFC） =========="
  node_exec "$MASTER_HOST" 'test -f /data/hadoop/name/current/VERSION' 2>/dev/null \
    || die "HA 尚未初始化，请先执行：bash scripts/06-init-ha.sh"

  log "确保 ZooKeeper 与 JournalNode 在线..."
  for n in $NODES; do zk_start "$n"; done
  for n in $NODES; do start_hadoop_daemon "$n" hdfs journalnode "$JN_PATTERN"; done
  zk_ok() {
    local n
    for n in $NODES; do
      node_exec "$n" 'echo ruok | nc -w 1 127.0.0.1 2181 2>/dev/null | grep -q imok' >/dev/null 2>&1 || return 1
    done
  }
  wait_until 40 "ZooKeeper 3 节点就绪" zk_ok || die "ZooKeeper 异常"

  # nn1
  start_hadoop_daemon "$MASTER_HOST" hdfs namenode "$NN_PATTERN"
  wait_until 90 "nn1 RPC" rpc_ready "$MASTER_HOST" || die "nn1 启动失败"

  # nn2（元数据已由 bootstrapStandby 同步）
  start_hadoop_daemon "$WORKER1_HOST" hdfs namenode "$NN_PATTERN"
  wait_until 90 "nn2 RPC" rpc_ready "$WORKER1_HOST" || die "nn2 启动失败，检查 worker1 日志"

  # 先启动 master 的 ZKFC，让 nn1 当选 Active，再启动 worker1 的 ZKFC 进入 Standby
  start_hadoop_daemon "$MASTER_HOST" hdfs zkfc "$ZKFC_PATTERN"
  nn1_active() { [[ "$(node_exec "$MASTER_HOST" 'hdfs haadmin -getServiceState nn1' 2>/dev/null | tr -d '\r')" == "active" ]]; }
  wait_until 90 "nn1 成为 Active" nn1_active || die "nn1 未当选 Active，检查 ZKFC 日志"

  start_hadoop_daemon "$WORKER1_HOST" hdfs zkfc "$ZKFC_PATTERN"
  nn2_standby() { [[ "$(node_exec "$WORKER1_HOST" 'hdfs haadmin -getServiceState nn2' 2>/dev/null | tr -d '\r')" == "standby" ]]; }
  wait_until 60 "nn2 进入 Standby" nn2_standby || warn "nn2 状态未在预期时间内变为 standby，请检查"

  start_datanodes_and_yarn
  log "等待 HDFS 退出安全模式..."
  node_exec "$MASTER_HOST" 'timeout 120 hdfs dfsadmin -safemode wait' || die "HDFS 仍在安全模式"
  node_exec "$MASTER_HOST" 'hdfs dfsadmin -safemode get'
  node_exec "$MASTER_HOST" 'hdfs haadmin -getServiceState nn1'
  node_exec "$WORKER1_HOST" 'hdfs haadmin -getServiceState nn2'
fi

log "集群启动流程完成（profile=${PROFILE}）。"