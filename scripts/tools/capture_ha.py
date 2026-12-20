#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""HA 阶段全量证据采集脚本：配置 → 基线 → kill -9 Active NN → 自动切换 → HDFS 读写 → 旧 NN 以 Standby 回归。"""
import os
import subprocess
import sys
import time
import datetime

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
CAP = os.path.join(ROOT, "scripts", "tools", "capture.py")
HELPER = os.path.join(ROOT, "scripts", "tools", "node_exec_helper.sh")
ENV = os.environ.copy()
ENV.setdefault("NODE_RUNTIME", "ns")


def log(msg):
    print(f"[capture-ha] {msg}", flush=True)


def run(node, cmd):
    p = subprocess.run(["bash", HELPER, node, cmd], env=ENV,
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
    return p.stdout


def wait(pred, desc, timeout=90, interval=1):
    t0 = time.time()
    while time.time() - t0 < timeout:
        if pred():
            el = time.time() - t0
            log(f"ready: {desc} ({el:.1f}s)")
            return el
        time.sleep(interval)
    log(f"TIMEOUT waiting for {desc}")
    return None


def shot(fig, dirname, name, node, cmd, caption, allow_fail=False):
    log(f"shot {fig} {name} @ {node}")
    args = [sys.executable, CAP, "shot", "--fig", fig, "--dir", dirname,
            "--name", name, "--node", node, "--cmd", cmd, "--caption", caption]
    if allow_fail:
        args.append("--allow-fail")
    p = subprocess.run(args, env=ENV, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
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
    s1 = run("master", "hdfs haadmin -getServiceState nn1").strip().splitlines()[-1]
    s2 = run("worker1", "hdfs haadmin -getServiceState nn2").strip().splitlines()[-1]
    log(f"initial states: nn1={s1!r}, nn2={s2!r}")
    if s1 != "active" or s2 != "standby":
        raise SystemExit(f"HA 初始状态不是 nn1=active/nn2=standby，请先恢复正常状态（当前 nn1={s1}, nn2={s2}）")

    # ============ 5.1 HA 配置 ============
    shot("5-1", "05-ha", "step05-01-master-core-site-ha", "master",
         "grep -vE '^\\s*$' /opt/hadoop/etc/hadoop/core-site.xml",
         "HA 版 core-site.xml：fs.defaultFS=hdfs://mycluster 与 ha.zookeeper.quorum")
    shot("5-2", "05-ha", "step05-02-master-hdfs-site-ha-part1", "master",
         "grep -vE '^\\s*$' /opt/hadoop/etc/hadoop/hdfs-site.xml | sed -n '1,60p'",
         "HA 版 hdfs-site.xml（上）：副本 3、nameservices=mycluster、nn1/nn2 RPC 与 HTTP 地址")
    shot("5-3", "05-ha", "step05-03-master-hdfs-site-ha-part2", "master",
         "grep -vE '^\\s*$' /opt/hadoop/etc/hadoop/hdfs-site.xml | sed -n '61,130p'",
         "HA 版 hdfs-site.xml（下）：QJM 共享编辑、fencing=sshfence、自动切换与检查点")
    shot("5-4", "05-ha", "step05-04-master-zookeeper-config-myid", "master",
         "cat /opt/zookeeper/conf/zoo.cfg; echo '--- myid ---'; for h in master worker1 worker2; do echo -n \"$h: \"; ssh -o BatchMode=yes $h 'cat /data/zookeeper/myid'; done",
         "ZooKeeper zoo.cfg 与三节点 myid（1/2/3）")
    shot("5-5", "05-ha", "step05-05-master-zk-status-all-nodes", "master",
         "for h in master worker1 worker2; do echo \"=== $h ===\"; ssh -o BatchMode=yes $h 'export ZOO_LOG_DIR=/data/zookeeper/logs; /opt/zookeeper/bin/zkServer.sh status 2>&1 | grep -E \"Mode:|Client port\"'; done",
         "三节点 ZooKeeper 状态：1 leader（worker1）+ 2 follower（master、worker2）")
    shot("5-6", "05-ha", "step05-06-master-jps-ha", "master",
         "jps -l | grep -v Jps | sort -k2",
         "HA 下 master 进程：NameNode(nn1)、ZKFC、JournalNode、QuorumPeerMain、DataNode、RM、NM、JHS")
    shot("5-7", "05-ha", "step05-07-worker1-jps-ha", "worker1",
         "jps -l | grep -v Jps | sort -k2",
         "HA 下 worker1 进程：NameNode(nn2)、ZKFC、JournalNode、QuorumPeerMain、DataNode、NodeManager")
    shot("5-8", "05-ha", "step05-08-worker2-jps-ha", "worker2",
         "jps -l | grep -v Jps | sort -k2",
         "HA 下 worker2 进程：JournalNode、QuorumPeerMain、DataNode、NodeManager")
    shot("5-9", "05-ha", "step05-09-master-ha-baseline", "master",
         "hdfs haadmin -getAllServiceState; echo '--- safemode / datanodes ---'; hdfs dfsadmin -safemode get 2>&1 | tail -1; hdfs dfsadmin -report 2>/dev/null | grep -E 'Live datanodes|Dead datanodes'",
         "切换前基线：nn1(master) active，nn2(worker1) standby，安全模式关闭，3 个 DataNode 存活")
    web("5-10", "05-ha", "step05-10-master-nn-webui-active-before",
        "http://master:9870/dfshealth.html#tab-overview", "切换前：master NameNode Web UI（Overview 'master:8020' active）")
    web("5-11", "05-ha", "step05-11-worker1-nn-webui-standby-before",
        "http://worker1:9870/dfshealth.html#tab-overview", "切换前：worker1 NameNode Web UI（Standby）")

    # ============ 5.2 故障注入：kill -9 Active NameNode ============
    t_kill = time.time()
    shot("5-12", "05-ha", "step05-12-master-kill-active-namenode", "master",
         "PID=$(jps -l | awk '$2==\"org.apache.hadoop.hdfs.server.namenode.NameNode\"{print $1}'); echo \"kill -9 Active NameNode PID=$PID at $(date '+%T')\"; kill -9 $PID; sleep 2; echo '--- jps after kill ---'; jps -l | grep -v Jps | sort -k2",
         "在 master 上 kill -9 Active NameNode（仅杀进程，不删数据），jps 中 NameNode 消失、ZKFC 等仍在")
    t_failover_detect = None
    def nn2_active():
        return run("worker1", "hdfs haadmin -getServiceState nn2 2>/dev/null | tail -1").strip() == "active"
    el = wait(nn2_active, "worker1 nn2 自动切换为 Active", timeout=90, interval=1)
    t_failover_detect = time.time()
    log(f"failover wall time since kill cmd start: {t_failover_detect - t_kill:.1f}s (poll returned {el}s)")

    shot("5-13", "05-ha", "step05-13-worker1-active-state-and-nn-log", "worker1",
         "date '+%F %T'; echo -n 'nn2 state: '; hdfs haadmin -getServiceState nn2; echo '--- NameNode transition log ---'; grep -E 'Stopping services started for standby state|Starting services required for active state|Catching up to latest edits' /data/hadoop/logs/hadoop-root-namenode-worker1.log | tail -5",
         "自动切换结果：worker1 的 nn2 已成为 active，NameNode 日志记录 standby→active 切换")
    shot("5-14", "05-ha", "step05-14-worker1-zkfc-fencing-log", "worker1",
         "grep -E 'Verified that the service is down|Fencing successful|Writing znode|Trying to make NameNode|Successfully transitioned NameNode' /data/hadoop/logs/hadoop-root-zkfc-worker1.log | tail -8",
         "worker1 ZKFC 日志：SSH fencing 确认旧 Active 已停止 → 写 ActiveBreadCrumb → 将 nn2 提升为 active")

    # ============ 5.3 切换后 HDFS 仍可读写 ============
    shot("5-15", "05-ha", "step05-15-master-hdfs-rw-after-failover", "master",
         "echo \"write after failover at $(date '+%F %T')\" > /tmp/ha-proof.txt; hdfs dfs -put -f /tmp/ha-proof.txt /exam/ha-failover-proof.txt; hdfs dfs -ls /exam; echo '--- read WordCount result ---'; hdfs dfs -cat /exam/wordcount/output/part-r-00000 | grep -E 'hadoop|hdfs|zookeeper|集群'",
         "Active 切换后客户端无感：通过 hdfs://mycluster 仍可写入 /exam/ha-failover-proof.txt 并读取 WordCount 结果")
    web("5-16", "05-ha", "step05-16-worker1-nn-webui-active-after",
        "http://worker1:9870/dfshealth.html#tab-overview", "切换后：worker1 NameNode Web UI（Overview 'worker1:8020' active，Live Nodes 3）")

    # ============ 5.4 旧 Active 以 Standby 回归 ============
    shot("5-17", "05-ha", "step05-17-master-restart-namenode", "master",
         "hdfs --daemon start namenode; sleep 4; jps -l | grep -v Jps | sort -k2",
         "重启 master 的 NameNode 进程，NameNode 与原有 ZKFC 重新并存")
    def nn1_standby():
        return run("master", "hdfs haadmin -getServiceState nn1 2>/dev/null | tail -1").strip() == "standby"
    wait(nn1_standby, "master nn1 以 Standby 回归", timeout=90, interval=2)
    shot("5-18", "05-ha", "step05-18-master-ha-state-after-recovery", "master",
         "hdfs haadmin -getAllServiceState; echo '--- single check ---'; echo \"nn1(master)=$(hdfs haadmin -getServiceState nn1)\"; echo \"nn2(worker1)=$(hdfs haadmin -getServiceState nn2)\"",
         "旧 Active（master/nn1）回归后为 standby，worker1/nn2 保持 active（无脑裂、无手工切回）")
    web("5-19", "05-ha", "step05-19-master-nn-webui-standby-after",
        "http://master:9870/dfshealth.html#tab-overview", "恢复后：master NameNode Web UI（Standby）")

    # ============ 5.5 HA 下检查点与共享编辑日志 ============
    shot("5-20", "05-ha", "step05-20-master-ha-checkpoint", "master",
         "hdfs dfsadmin -rollEdits; hdfs dfsadmin -safemode enter; hdfs dfsadmin -saveNamespace; hdfs dfsadmin -safemode leave",
         "HA 下对 Active（worker1）滚动 edits 并触发 fsimage 检查点（客户端经 mycluster 自动路由）")
    shot("5-21", "05-ha", "step05-21-worker1-active-nn-current", "worker1",
         "echo \"active=$(hdfs haadmin -getServiceState nn2)\"; ls -lh /data/hadoop/name/current/ | tail -12",
         "当前 Active（worker1/nn2）元数据目录：新的 fsimage、edits 与 seen_txid")
    shot("5-22", "05-ha", "step05-22-master-standby-nn-current", "master",
         "echo \"state=$(hdfs haadmin -getServiceState nn1)\"; ls -lh /data/hadoop/name/current/ | tail -10",
         "Standby（master/nn1）元数据目录：bootstrapStandby 同步的 fsimage/edits 与 VERSION")
    shot("5-23", "05-ha", "step05-23-worker2-journal-current", "worker2",
         "ls -lh /data/hadoop/journal/mycluster/current/ | tail -10",
         "worker2 上 JournalNode 的共享编辑日志目录（QJM 三副本持久化 edits）")
    shot("5-24", "05-ha", "step05-24-master-fsck-after-failover", "master",
         "hdfs fsck /exam/wordcount/input/sample.txt -files -blocks -locations 2>&1 | grep -E 'replicated:|Under-replicated|Average block replication|Status:|HEALTHY'; echo '--- HA state ---'; hdfs haadmin -getAllServiceState",
         "切换与恢复后 fsck：副本 3、HEALTHY、Under-replicated=0；最终 HA 状态 nn1=standby、nn2=active")
    log("HA evidence capture finished.")


if __name__ == "__main__":
    main()