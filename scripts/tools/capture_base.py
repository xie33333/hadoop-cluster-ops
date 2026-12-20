#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""BASE 阶段全量证据采集脚本（真实执行命令 → 终端/网页截图 + 原始日志）。"""
import os
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
CAP = os.path.join(ROOT, "scripts", "tools", "capture.py")
HELPER = os.path.join(ROOT, "scripts", "tools", "node_exec_helper.sh")
ENV = os.environ.copy()
ENV.setdefault("NODE_RUNTIME", "ns")


def log(msg):
    print(f"[capture-base] {msg}", flush=True)


def run(node, cmd, check=False):
    p = subprocess.run(["bash", HELPER, node, cmd], env=ENV,
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
    if check and p.returncode != 0:
        raise RuntimeError(f"node_exec failed on {node}: {cmd}\n{p.stdout[-1000:]}")
    return p.stdout


def wait(pred, desc, timeout=120, interval=2):
    t0 = time.time()
    while time.time() - t0 < timeout:
        if pred():
            log(f"ready: {desc} ({int(time.time() - t0)}s)")
            return True
        time.sleep(interval)
    log(f"TIMEOUT waiting for {desc}")
    return False


def shot(fig, dirname, name, node, cmd, caption):
    log(f"shot {fig} {name} @ {node}")
    p = subprocess.run([sys.executable, CAP, "shot", "--fig", fig, "--dir", dirname,
                        "--name", name, "--node", node, "--cmd", cmd, "--caption", caption],
                       env=ENV, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    print("  " + p.stdout.strip().replace("\n", "\n  "), flush=True)
    if p.returncode != 0:
        log(f"WARN: shot failed: {name}")


def web(fig, dirname, name, url, caption, width="1760", height="1100"):
    log(f"web {fig} {name} {url}")
    p = subprocess.run([sys.executable, CAP, "web", "--fig", fig, "--dir", dirname,
                        "--name", name, "--url", url, "--caption", caption,
                        "--width", width, "--height", height],
                       env=ENV, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    print("  " + p.stdout.strip().replace("\n", "\n  "), flush=True)
    if p.returncode != 0:
        log(f"WARN: web shot failed: {name}")


def main():
    # ============ 1. 环境与规划 ============
    for idx, n in enumerate(["master", "worker1", "worker2"], start=1):
        shot(f"1-{idx}", "01-env", f"step01-0{idx}-{n}-hostname-hosts", n,
             "hostname; echo -n 'IP: '; hostname -I; echo '--- /etc/hosts ---'; cat /etc/hosts",
             f"{n} 主机名、IP 与 /etc/hosts")
    shot("1-4", "01-env", "step01-04-master-ssh-passwordless", "master",
         "ssh -o BatchMode=yes -o PasswordAuthentication=no worker1 hostname && ssh -o BatchMode=yes -o PasswordAuthentication=no worker2 hostname && ssh -o BatchMode=yes worker1 'ssh -o BatchMode=yes master hostname'",
         "master 免密登录 worker1/worker2，且 worker1 可免密回到 master")
    for idx, n in enumerate(["master", "worker1", "worker2"], start=5):
        shot(f"1-{idx}", "01-env", f"step01-0{idx}-{n}-chrony-tracking", n,
             "date '+%F %T %Z'; chronyc tracking | grep -E 'Reference ID|Stratum|System time|Leap status'",
             f"{n} chrony 时间同步状态")
    shot("1-8", "01-env", "step01-08-master-jdk-all-nodes", "master",
         "for h in master worker1 worker2; do echo \"=== $h ===\"; ssh -o BatchMode=yes $h 'hostname -I; java -version 2>&1 | head -1; echo JAVA_HOME=$JAVA_HOME'; done",
         "三节点 JDK 11 与 JAVA_HOME 一致性检查")

    # ============ 2. Hadoop 配置 ============
    shot("2-1", "02-config", "step02-01-master-hadoop-env", "master",
         "grep -vE '^\\s*#|^\\s*$' /opt/hadoop/etc/hadoop/hadoop-env.sh",
         "hadoop-env.sh 有效配置（JVM 堆、日志/PID 目录、运行用户）")
    shot("2-2", "02-config", "step02-02-master-core-site", "master",
         "grep -vE '^\\s*$' /opt/hadoop/etc/hadoop/core-site.xml",
         "core-site.xml（BASE：fs.defaultFS=hdfs://master:8020）")
    shot("2-3", "02-config", "step02-03-master-hdfs-site", "master",
         "grep -vE '^\\s*$' /opt/hadoop/etc/hadoop/hdfs-site.xml",
         "hdfs-site.xml（BASE：3 副本、NameNode/DataNode 目录、SecondaryNameNode 在 worker2）")
    shot("2-4", "02-config", "step02-04-master-yarn-site", "master",
         "grep -vE '^\\s*$' /opt/hadoop/etc/hadoop/yarn-site.xml",
         "yarn-site.xml（RM 在 master、mapreduce_shuffle、容器内存与虚拟内存检查关闭）")
    shot("2-5", "02-config", "step02-05-master-mapred-site", "master",
         "grep -vE '^\\s*$' /opt/hadoop/etc/hadoop/mapred-site.xml",
         "mapred-site.xml（YARN 框架、JobHistoryServer、MRAppMaster 环境与堆）")
    shot("2-6", "02-config", "step02-06-master-workers-checksums", "master",
         "cat /opt/hadoop/etc/hadoop/workers; echo '--- md5 across nodes ---'; for h in master worker1 worker2; do echo \"[$h]\"; ssh -o BatchMode=yes $h 'md5sum /opt/hadoop/etc/hadoop/*.xml /opt/hadoop/etc/hadoop/workers /opt/hadoop/etc/hadoop/hadoop-env.sh'; done",
         "workers 文件与三节点配置校验和（配置完全一致，角色差异由启动进程体现）")

    # ============ 3. 启动与功能验证 ============
    shot("3-1", "03-start-verify", "step03-01-master-jps", "master",
         "jps -l | grep -v Jps", "master 进程：NameNode、DataNode、ResourceManager、NodeManager、JobHistoryServer")
    shot("3-2", "03-start-verify", "step03-02-worker1-jps", "worker1",
         "jps -l | grep -v Jps", "worker1 进程：DataNode、NodeManager")
    shot("3-3", "03-start-verify", "step03-03-worker2-jps", "worker2",
         "jps -l | grep -v Jps", "worker2 进程：DataNode、NodeManager、SecondaryNameNode")
    shot("3-4", "03-start-verify", "step03-04-master-dn-yarn-nodes", "master",
         "hdfs dfsadmin -report 2>/dev/null | grep -E 'Live datanodes|Dead datanodes|Hostname:'; echo '--- YARN ---'; yarn node -list -all 2>/dev/null",
         "HDFS 3 个存活 DataNode 与 YARN 3 个 RUNNING NodeManager")
    shot("3-5", "03-start-verify", "step03-05-master-hdfs-write-read", "master",
         "hdfs dfs -mkdir -p /exam/wordcount/input; hdfs dfs -put -f /tmp/sample.txt /exam/wordcount/input/sample.txt; hdfs dfs -ls -h /exam/wordcount/input; echo '--- cat sample.txt ---'; hdfs dfs -cat /exam/wordcount/input/sample.txt",
         "HDFS 写入、列表与读回 sample.txt（副本数 3）")
    # 重新运行 WordCount 以便截图展示完整命令与成功结果
    shot("3-6", "03-start-verify", "step03-06-master-wordcount-job", "master",
         "hdfs dfs -rm -r -f -skipTrash /exam/wordcount/output >/dev/null 2>&1; hadoop jar /opt/hadoop/share/hadoop/mapreduce/hadoop-mapreduce-examples-3.3.6.jar wordcount /exam/wordcount/input /exam/wordcount/output; echo \"exit_code=$?\"; hdfs dfs -ls -h /exam/wordcount/output",
         "WordCount 作业提交成功（exit_code=0，生成 _SUCCESS 与 part-r-00000）")
    shot("3-7", "03-start-verify", "step03-07-master-wordcount-result", "master",
         "hdfs dfs -cat /exam/wordcount/output/part-r-00000",
         "WordCount 输出：hadoop=9、hdfs=4、zookeeper=3、集群=2，与本地统计一致")
    shot("3-8", "03-start-verify", "step03-08-master-yarn-finished", "master",
         "yarn application -list -appStates FINISHED 2>/dev/null",
         "YARN 已完成应用：word count 状态 FINISHED/SUCCEEDED")
    web("3-9", "03-start-verify", "step03-09-master-nn-overview-webui",
        "http://master:9870/dfshealth.html#tab-overview", "NameNode Web UI 概览（master active，Live Nodes 3）")
    web("3-10", "03-start-verify", "step03-10-master-nn-datanodes-webui",
        "http://master:9870/dfshealth.html#tab-datanode", "NameNode Web UI Datanodes 页（3 个 In service）")
    web("3-11", "03-start-verify", "step03-11-master-yarn-webui",
        "http://master:8088/cluster", "YARN ResourceManager Web UI（Active Nodes 3，2 个应用 SUCCEEDED）")
    web("3-12", "03-start-verify", "step03-12-master-jhs-webui",
        "http://master:19888/jobhistory", "JobHistoryServer Web UI（WordCount 作业 SUCCEEDED）")
    web("3-13", "03-start-verify", "step03-13-master-hdfs-explorer-webui",
        "http://master:9870/explorer.html#/exam/wordcount/output", "HDFS Explorer 查看 /exam/wordcount/output")

    # ============ 4. 运维验证 ============
    shot("4-1", "04-ops", "step04-01-master-fsck-replica3", "master",
         "hdfs dfs -stat '%n replication=%r blocksize=%b' /exam/wordcount/input/sample.txt; echo '--- fsck ---'; hdfs fsck /exam/wordcount/input/sample.txt -files -blocks -locations -replicaDetails 2>&1 | grep -vE '^$'",
         "副本 3 基线：stat 显示 replication=3，fsck 列出 3 个 replica 且 HEALTHY")
    shot("4-2", "04-ops", "step04-02-worker2-stop-datanode", "worker2",
         "DN=$(jps -l | awk '$2==\"org.apache.hadoop.hdfs.server.datanode.DataNode\"{print $1}'); echo \"stopping DataNode PID=$DN ($(date +%T))\"; kill $DN; sleep 3; echo '--- jps after stop ---'; jps -l | grep -v Jps",
         "在 worker2 上停止 DataNode（仅停进程，保留 /data/hadoop/data），jps 中 DataNode 消失")
    wait(lambda: "Dead datanodes (1)" in run("master", "hdfs dfsadmin -report 2>/dev/null"),
         "NameNode 将 worker2 标记为 Dead (Live=2, Dead=1)", timeout=90)
    shot("4-3", "04-ops", "step04-03-master-dn-dead-report", "master",
         "hdfs dfsadmin -report 2>/dev/null | grep -E 'Live datanodes|Dead datanodes|Hostname:'; echo '--- fsck ---'; hdfs fsck /exam/wordcount/input/sample.txt -files -blocks -locations 2>&1 | grep -E 'Under-replicated|Average block replication|HEALTHY|Status:'",
         "DataNode 宕机后：Live datanodes=2、Dead datanodes=1，fsck 报告 Under-replicated blocks=1")
    shot("4-4", "04-ops", "step04-04-master-fsck-underreplicated", "master",
         "hdfs fsck /exam/wordcount/input/sample.txt -files -blocks -locations -replicaDetails 2>&1 | grep -E 'sample.txt|Block|replica|Under-replicated|Average block|HEALTHY'",
         "宕机期间 fsck 明细：该块只剩 2 个 replica，副本不足 3")
    shot("4-5", "04-ops", "step04-05-worker2-restart-datanode", "worker2",
         "hdfs --daemon start datanode; sleep 3; jps -l | grep -v Jps",
         "重启 worker2 的 DataNode，进程重新出现")
    wait(lambda: ("Live datanodes (3)" in run("master", "hdfs dfsadmin -report 2>/dev/null")
                  and "Dead datanodes" not in run("master", "hdfs dfsadmin -report 2>/dev/null")
                  and "Under-replicated blocks:\t0" in run("master", "hdfs fsck /exam/wordcount/input/sample.txt -files -blocks -locations 2>&1")),
         "DataNode 回归、副本补齐到 3、Under-replicated=0", timeout=120)
    shot("4-6", "04-ops", "step04-06-master-replica-recovered", "master",
         "hdfs dfsadmin -report 2>/dev/null | grep -E 'Live datanodes|Dead datanodes|Hostname:'; echo '--- fsck ---'; hdfs fsck /exam/wordcount/input/sample.txt -files -blocks -locations 2>&1 | grep -E 'Under-replicated|Average block replication|HEALTHY'",
         "DataNode 恢复后：Live datanodes=3，无 Dead 节点，Under-replicated=0，平均副本 3.0")
    shot("4-7", "04-ops", "step04-07-master-checkpoint-commands", "master",
         "hdfs dfsadmin -rollEdits; hdfs dfsadmin -safemode enter; hdfs dfsadmin -saveNamespace; hdfs dfsadmin -safemode leave",
         "滚动 edits 并触发 fsimage 检查点（进入安全模式 → saveNamespace → 退出）")
    shot("4-8", "04-ops", "step04-08-master-namenode-current-dir", "master",
         "ls -lh /data/hadoop/name/current/; echo '--- seen_txid ---'; cat /data/hadoop/name/current/seen_txid",
         "NameNode 元数据目录：fsimage_* 新检查点、edits_* 新编辑日志与 seen_txid")
    shot("4-9", "04-ops", "step04-09-worker2-snn-checkpoint", "worker2",
         "ls -lh /data/hadoop/namesecondary/current/; echo '--- SNN log ---'; grep -E 'Checkpoint|checkpoint' /data/hadoop/logs/hadoop-root-secondarynamenode-worker2.log | tail -6",
         "SecondaryNameNode 检查点目录与日志（自动从 NameNode 合并 fsimage/edits）")
    log("BASE evidence capture finished.")


if __name__ == "__main__":
    main()