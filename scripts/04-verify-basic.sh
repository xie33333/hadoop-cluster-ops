#!/usr/bin/env bash
# ============================================================
# 04-verify-basic.sh
# 目的：自动执行基础验收断言（进程、DataNode 数量、HDFS 副本、WordCount、YARN 节点），
#       结果写入 evidence/logs/verify-basic.log，返回码非 0 表示有断言失败。
# 用法：bash scripts/04-verify-basic.sh
# ============================================================
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

PROFILE="$(current_profile)"
[[ "$PROFILE" == "base" || "$PROFILE" == "ha" ]] || die "集群尚未准备"
docker_require

LOG="$ROOT/evidence/logs/verify-basic-${PROFILE}.log"
: > "$LOG"
PASS=0; FAIL=0
check() {
  local desc="$1"; shift
  if "$@" >>"$LOG" 2>&1; then
    printf '[PASS] %s\n' "$desc" | tee -a "$LOG"
    PASS=$((PASS + 1))
  else
    printf '[FAIL] %s\n' "$desc" | tee -a "$LOG"
    FAIL=$((FAIL + 1))
  fi
}

echo "===== 验证时间：$(date '+%F %T %Z')  阶段：${PROFILE} =====" >> "$LOG"

# 1. 进程角色（每节点至少包含关键守护进程）
for n in $NODES; do
  echo "----- jps -l @ $n -----" >> "$LOG"
  node_exec "$n" 'jps -l' >> "$LOG" 2>&1 || true
done
check "master 运行 NameNode" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'jps -l' | grep -q 'NameNode'"
check "master 运行 ResourceManager" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'jps -l' | grep -q 'ResourceManager'"
check "master 运行 JobHistoryServer" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'jps -l' | grep -q 'JobHistoryServer'"
for n in $NODES; do
  check "$n 运行 DataNode" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$n' 'jps -l' | grep -q 'DataNode'"
  check "$n 运行 NodeManager" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$n' 'jps -l' | grep -q 'NodeManager'"
done
if [[ "$PROFILE" == "base" ]]; then
  check "worker2 运行 SecondaryNameNode" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$WORKER2_HOST' 'jps -l' | grep -q 'SecondaryNameNode'"
else
  check "worker1 运行 NameNode(nn2)" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$WORKER1_HOST' 'jps -l' | grep -q 'NameNode'"
  check "master 运行 ZKFC" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'jps -l' | grep -qE 'DFSZKFailoverController|ZKFailoverController'"
  check "worker1 运行 ZKFC" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$WORKER1_HOST' 'jps -l' | grep -qE 'DFSZKFailoverController|ZKFailoverController'"
  for n in $NODES; do
    check "$n 运行 JournalNode" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$n' 'jps -l' | grep -q 'JournalNode'"
    check "$n 运行 QuorumPeerMain" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$n' 'jps -l' | grep -q 'QuorumPeerMain'"
  done
fi

# 2. HDFS 3 个存活 DataNode 且退出安全模式
echo "----- hdfs dfsadmin -report -----" >> "$LOG"
node_exec "$MASTER_HOST" 'hdfs dfsadmin -report' >> "$LOG" 2>&1 || true
check "HDFS 存活 DataNode 数为 3" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'hdfs dfsadmin -report' | grep -q 'Live datanodes (3)'"
check "HDFS 已退出安全模式" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'hdfs dfsadmin -safemode get' | grep -q 'Safe mode is OFF'"

# 3. HDFS 读回输入文件
echo "----- hdfs dfs -cat input -----" >> "$LOG"
node_exec "$MASTER_HOST" 'hdfs dfs -cat /exam/wordcount/input/sample.txt' >> "$LOG" 2>&1 || true
check "HDFS 输入文件内容与本地一致" bash -c "source '$ROOT/scripts/lib/common.sh'; diff <(node_exec '$MASTER_HOST' 'hdfs dfs -cat /exam/wordcount/input/sample.txt') '$ROOT/data/sample.txt'"

# 4. WordCount 输出与副本
echo "----- WordCount output -----" >> "$LOG"
node_exec "$MASTER_HOST" 'hdfs dfs -ls /exam/wordcount/output' >> "$LOG" 2>&1 || true
node_exec "$MASTER_HOST" 'hdfs dfs -cat /exam/wordcount/output/part-r-00000' >> "$LOG" 2>&1 || true
check "WordCount 生成 _SUCCESS" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'hdfs dfs -test -e /exam/wordcount/output/_SUCCESS'"
check "part-r-00000 含 hadoop=9" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'hdfs dfs -cat /exam/wordcount/output/part-r-00000' | grep -qxF \$'hadoop\t9'"
check "part-r-00000 含 集群=2" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'hdfs dfs -cat /exam/wordcount/output/part-r-00000' | grep -qxF \$'集群\t2'"
check "HDFS 文件副本因子为 3" bash -c "source '$ROOT/scripts/lib/common.sh'; [[ \$(node_exec '$MASTER_HOST' 'hdfs dfs -stat %r /exam/wordcount/input/sample.txt') == 3 ]]"

# 5. fsck 健康且副本完整
echo "----- fsck -----" >> "$LOG"
node_exec "$MASTER_HOST" 'hdfs fsck /exam/wordcount/output -files -blocks -locations' >> "$LOG" 2>&1 || true
check "fsck 报告 HEALTHY" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'hdfs fsck /exam/wordcount/output -files -blocks -locations' | grep -q 'HEALTHY'"
check "fsck 平均副本数 3.0" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'hdfs fsck /exam/wordcount/output -files -blocks -locations' | grep -q 'Average block replication:.*3\.0'"

# 6. YARN 节点与作业历史
echo "----- yarn node -list -all -----" >> "$LOG"
node_exec "$MASTER_HOST" 'yarn node -list -all' >> "$LOG" 2>&1 || true
check "YARN 3 个 RUNNING 节点" bash -c "source '$ROOT/scripts/lib/common.sh'; node_exec '$MASTER_HOST' 'yarn node -list -all' | grep -q 'Total Nodes:3'"

echo "===== 结果：PASS=${PASS} FAIL=${FAIL} =====" | tee -a "$LOG"
(( FAIL == 0 )) || exit 1