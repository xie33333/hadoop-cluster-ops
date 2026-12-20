#!/usr/bin/env bash
# ============================================================
# 03-run-wordcount.sh
# 目的：把 data/sample.txt 上传到 HDFS，运行 MapReduce WordCount 并输出结果。
# 幂等：输入覆盖上传，输出目录先 -rm -r -f -skipTrash 再生成。
# ============================================================
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

PROFILE="$(current_profile)"
[[ "$PROFILE" == "base" || "$PROFILE" == "ha" ]] || die "集群尚未准备"
docker_require

SAMPLE="$ROOT/data/sample.txt"
[[ -f "$SAMPLE" ]] || die "缺少输入样例：$SAMPLE"

log "上传输入文件到 HDFS..."
node_exec "$MASTER_HOST" 'hdfs dfs -mkdir -p /exam/wordcount/input'
node_put_file "$SAMPLE" "$MASTER_HOST" /tmp/sample.txt
node_exec "$MASTER_HOST" 'hdfs dfs -put -f /tmp/sample.txt /exam/wordcount/input/sample.txt'
node_exec "$MASTER_HOST" 'hdfs dfs -ls -h /exam/wordcount/input'

log "清理旧输出并提交 WordCount 作业..."
node_exec "$MASTER_HOST" 'hdfs dfs -rm -r -f -skipTrash /exam/wordcount/output || true'
node_exec "$MASTER_HOST" 'hadoop jar /opt/hadoop/share/hadoop/mapreduce/hadoop-mapreduce-examples-3.3.6.jar wordcount /exam/wordcount/input /exam/wordcount/output' \
  2>&1 | tee "$ROOT/evidence/logs/wordcount-${PROFILE}.log"

log "校验 _SUCCESS 并读取结果："
node_exec "$MASTER_HOST" 'hdfs dfs -test -e /exam/wordcount/output/_SUCCESS' || die "作业失败：未生成 _SUCCESS"
node_exec "$MASTER_HOST" 'hdfs dfs -ls -h /exam/wordcount/output'
node_exec "$MASTER_HOST" 'hdfs dfs -cat /exam/wordcount/output/part-r-00000' | tee "$ROOT/evidence/logs/wordcount-result-${PROFILE}.txt"

# 关键计数断言
result="$(node_exec "$MASTER_HOST" 'hdfs dfs -cat /exam/wordcount/output/part-r-00000')"
for expect in $'hadoop\t9' $'hdfs\t4' $'zookeeper\t3' $'集群\t2'; do
  echo "$result" | grep -qxF "$expect" || die "WordCount 结果与预期不符，缺少：$expect"
done
log "WordCount 结果校验通过（hadoop=9, hdfs=4, zookeeper=3, 集群=2）。"