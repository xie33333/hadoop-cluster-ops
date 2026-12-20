#!/usr/bin/env bash
# ============================================================
# 08-verify-ha.sh
# 目的：自动验证 HA：
#   1) 3 节点 ZooKeeper 选主状态、3 节点 JournalNode、nn1/nn2 初始状态；
#   2) kill -9 Active NameNode，验证 ZKFC 在超时内自动将 Standby 提升为 Active；
#   3) 故障期间/切换后 HDFS 仍可读写；
#   4) 重启旧 Active NameNode，确认其以 Standby 角色回归。
# 警告：脚本会 kill -9 当前 Active NameNode 进程（不删除数据），随后自动重启该进程。
# 用法：bash scripts/08-verify-ha.sh
# ============================================================
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

PROFILE="$(current_profile)"
[[ "$PROFILE" == "ha" ]] || die "当前阶段为 '${PROFILE}'，HA 验证仅在 HA 阶段执行"
docker_require

LOG="$ROOT/evidence/logs/verify-ha.log"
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

# 通过各节点本地 RPC 获取状态（不依赖另一台 NameNode 是否存活）
# 用法：local_state <node>  返回该节点上 NameNode 的 active / standby
local_state() {
  local node="$1" id
  [[ "$node" == "$MASTER_HOST" ]] && id=nn1 || id=nn2
  node_exec "$node" "hdfs haadmin -getServiceState $id" 2>/dev/null | tr -d '\r' || true
}

echo "===== HA 验证时间：$(date '+%F %T %Z') =====" >> "$LOG"

# ---------- 1. 基线 ----------
log "1/4 检查 ZooKeeper / JournalNode / NameNode 基线..."
for n in $NODES; do
  {
    echo "----- zkServer.sh status @ $n -----"
    node_exec "$n" 'export ZOO_LOG_DIR=/data/zookeeper/logs; /opt/zookeeper/bin/zkServer.sh status 2>&1 || true'
    echo "----- jps -l @ $n -----"
    node_exec "$n" 'jps -l'
  } >> "$LOG" 2>&1
done
ZK_MODES="$(node_exec "$MASTER_HOST" 'for h in master worker1 worker2; do echo -n "$h "; echo stat | nc -w 2 $h 2181 | grep Mode; done' 2>/dev/null || true)"
echo "----- ZooKeeper Mode 汇总 -----" >> "$LOG"
echo "$ZK_MODES" >> "$LOG"
check "ZooKeeper 3 节点中有 1 leader + 2 follower" bash -c "source '$ROOT/scripts/lib/common.sh'; out=\$(node_exec '$MASTER_HOST' 'for h in master worker1 worker2; do echo stat | nc -w 2 \$h 2181; done' 2>/dev/null); [[ \$(grep -c 'Mode: leader' <<<\"\$out\") -eq 1 && \$(grep -c 'Mode: follower' <<<\"\$out\") -eq 2 ]]"
for n in $NODES; do
  check "$n 运行 JournalNode" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$n' 'jps -l' | grep -q 'JournalNode'"
done

S1="$(local_state "$MASTER_HOST")"; S2="$(local_state "$WORKER1_HOST")"
echo "初始状态：nn1(master)=$S1  nn2(worker1)=$S2" | tee -a "$LOG"
if [[ "$S1" == "active" && "$S2" == "standby" ]]; then
  ACTIVE_NODE="$MASTER_HOST"; STANDBY_NODE="$WORKER1_HOST"; ACTIVE_ID=nn1; STANDBY_ID=nn2
elif [[ "$S2" == "active" && "$S1" == "standby" ]]; then
  ACTIVE_NODE="$WORKER1_HOST"; STANDBY_NODE="$MASTER_HOST"; ACTIVE_ID=nn2; STANDBY_ID=nn1
else
  die "HA 初始状态异常：nn1=$S1 nn2=$S2（期望一 active 一 standby）"
fi
echo "当前 Active=$ACTIVE_ID@$ACTIVE_NODE，Standby=$STANDBY_ID@$STANDBY_NODE" | tee -a "$LOG"

# ---------- 2. kill -9 Active NameNode ----------
log "2/4 kill -9 ${ACTIVE_ID}@${ACTIVE_NODE} 的 NameNode 进程..."
NN_PID="$(node_exec "$ACTIVE_NODE" "jps -l | awk '\$2==\"org.apache.hadoop.hdfs.server.namenode.NameNode\"{print \$1}'" | tr -d '\r' | head -1)"
[[ -n "$NN_PID" ]] || die "在 $ACTIVE_NODE 找不到 NameNode 进程"
BEFORE="$(date '+%F %T')"
echo "故障注入：$BEFORE 在 $ACTIVE_NODE kill -9 NameNode PID=$NN_PID" | tee -a "$LOG"
node_exec "$ACTIVE_NODE" "kill -9 $NN_PID"

failover_ok() { [[ "$(local_state "$STANDBY_NODE")" == "active" ]]; }
wait_until 90 "Standby $STANDBY_ID 自动提升为 Active" failover_ok || true
AFTER="$(date '+%F %T')"
echo "切换结果：$AFTER  ${STANDBY_ID}@${STANDBY_NODE} 状态=$(local_state "$STANDBY_NODE")" | tee -a "$LOG"
check "故障后旧 Active 节点已无 NameNode 进程" bash -c "source '$ROOT/scripts/lib/common.sh'; ! node_exec '$ACTIVE_NODE' 'jps -l' | grep -q 'NameNode'"
check "Standby 已自动切换为 Active" bash -c "source '$ROOT/scripts/lib/common.sh'; [[ \$(node_exec '$STANDBY_NODE' 'hdfs haadmin -getServiceState $STANDBY_ID' | tr -d '\r') == active ]]"

{
  echo "----- 故障节点 jps -l @ $ACTIVE_NODE -----"
  node_exec "$ACTIVE_NODE" 'jps -l'
  echo "----- 新 Active NameNode 日志（状态切换） @ $STANDBY_NODE -----"
  node_exec "$STANDBY_NODE" "grep -E 'HA State Transition|Transitioned to active|Becoming active|ACTIVE' /data/hadoop/logs/hadoop-root-namenode-${STANDBY_NODE}.log | tail -12"
  echo "----- 新 Active ZKFC 日志 @ $STANDBY_NODE -----"
  node_exec "$STANDBY_NODE" "grep -E 'Fencing successful|Successfully transitioned NameNode|Trying to make NameNode|Verified that the service is down' /data/hadoop/logs/hadoop-root-zkfc-${STANDBY_NODE}.log | tail -12"
  echo "----- ZooKeeper 中 ActiveStandbyElectorLock 内容 -----"
  node_exec "$MASTER_HOST" "echo get /hadoop-ha/mycluster/ActiveStandbyElectorLock | /opt/zookeeper/bin/zkCli.sh -server localhost:2181 2>/dev/null | tail -4"
} >> "$LOG" 2>&1
check "新 Active NameNode 日志出现状态切换记录" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$STANDBY_NODE' \"grep -qE 'Starting services required for active state|HA State Transition|Transitioned to active|Becoming active' /data/hadoop/logs/hadoop-root-namenode-${STANDBY_NODE}.log\""
check "新 Active ZKFC 日志出现 ACTIVE 记录" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$STANDBY_NODE' \"grep -qE 'Successfully transitioned NameNode.*to active state|Fencing successful|Trying to make NameNode' /data/hadoop/logs/hadoop-root-zkfc-${STANDBY_NODE}.log\""

# ---------- 3. 故障切换后 HDFS 可读写 ----------
log "3/4 验证切换后 HDFS 读写..."
{
  echo "----- hdfs dfs -touchz /exam/ha-failover-proof.txt -----"
  node_exec "$MASTER_HOST" 'hdfs dfs -rm -f -skipTrash /exam/ha-failover-proof.txt >/dev/null 2>&1 || true; hdfs dfs -touchz /exam/ha-failover-proof.txt; echo "write ok: $(date +%s)" > /tmp/ha-proof.txt; hdfs dfs -put -f /tmp/ha-proof.txt /exam/ha-failover-proof.txt'
  echo "----- hdfs dfs -ls /exam -----"
  node_exec "$MASTER_HOST" 'hdfs dfs -ls /exam'
  echo "----- hdfs dfs -cat /exam/wordcount/output/part-r-00000 | head -----"
  node_exec "$MASTER_HOST" 'hdfs dfs -cat /exam/wordcount/output/part-r-00000 | head -6'
} >> "$LOG" 2>&1
check "切换后仍可写 HDFS（/exam/ha-failover-proof.txt）" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'hdfs dfs -test -e /exam/ha-failover-proof.txt'"
check "切换后仍可读 WordCount 结果（hadoop=9）" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'hdfs dfs -cat /exam/wordcount/output/part-r-00000' | grep -qxF \$'hadoop\t9'"

# ---------- 4. 旧 Active 以 Standby 回归 ----------
log "4/4 重启旧 Active NameNode，使其以 Standby 回归..."
node_exec "$ACTIVE_NODE" 'hdfs --daemon start namenode'
old_standby_ok() { [[ "$(local_state "$ACTIVE_NODE")" == "standby" ]]; }
wait_until 90 "旧 Active $ACTIVE_ID 以 Standby 回归" old_standby_ok || true
{
  echo "----- 回归后 jps -l @ $ACTIVE_NODE -----"
  node_exec "$ACTIVE_NODE" 'jps -l'
  echo "----- 回归后状态：$ACTIVE_ID=$(local_state "$ACTIVE_NODE")  $STANDBY_ID=$(local_state "$STANDBY_NODE") -----"
  echo "$ACTIVE_ID=$(local_state "$ACTIVE_NODE")"
  echo "$STANDBY_ID=$(local_state "$STANDBY_NODE")"
} >> "$LOG" 2>&1
check "旧 Active 已以 Standby 回归" bash -c "source '$ROOT/scripts/lib/common.sh'; [[ \$(node_exec '$ACTIVE_NODE' 'hdfs haadmin -getServiceState $ACTIVE_ID' | tr -d '\r') == standby ]]"
check "新 Active 保持 Active" bash -c "source '$ROOT/scripts/lib/common.sh'; [[ \$(node_exec '$STANDBY_NODE' 'hdfs haadmin -getServiceState $STANDBY_ID' | tr -d '\r') == active ]]"

echo "===== 结果：PASS=${PASS} FAIL=${FAIL} =====" | tee -a "$LOG"
(( FAIL == 0 )) || exit 1