# Hadoop 集群搭建与运维实践（Hadoop 3.3.6 三节点 + HA）

课程期末考试综合项目：在统一的三节点集群上完成 Hadoop 部署、功能验证、运维验证与拓展提升。
**基础任务 70 分 + 拓展提升（高可用增强 12 + 容器化部署 8 + 工程化与可复现 4）**，全部脚本、配置模板、证据与报告可复现。

- 技术报告：[`report/技术报告.md`](report/技术报告.md) ｜ PDF 版：[`report/技术报告.pdf`](report/技术报告.pdf)
- 过程证据包：[`evidence/screenshots/`](evidence/screenshots/)（按任务分目录，文件名含步骤号与节点名；索引见 `evidence/screenshots/index.json`）
- 原始命令日志：[`evidence/logs/`](evidence/logs/)

---

## 1. 技术栈与环境

| 项目 | 版本 / 说明 |
| --- | --- |
| 操作系统 | Ubuntu 22.04 LTS (Jammy) × 3 节点（容器/命名空间隔离） |
| JDK | OpenJDK 11 (`openjdk-11-jdk-headless`) |
| Hadoop | Apache Hadoop 3.3.6（官方 SHA512 校验见 `docker/CHECKSUMS.sha512`） |
| ZooKeeper | Apache ZooKeeper 3.7.2（HA 选主与 JournalNode 协调） |
| 进程管理 | 容器内直接启动守护进程（`hdfs/yarn/mapred --daemon start`），不依赖 systemd |
| 时间同步 | chrony（master 为集群内时间源，worker1/worker2 向 master 同步） |
| 自动化 | Bash 脚本（hosts 参数化、幂等）+ Python 3（证据截图渲染） |
| 容器化 | `docker/Containerfile` + `docker/compose.yaml` + `docker/build.sh` |
| 版本控制 | Git（本地多次提交，提交说明见第 8 节） |

### 三节点角色规划（`config/hosts.env` 为唯一地址来源）

| 主机名 | IP | BASE 阶段进程 | HA 阶段进程 |
| --- | --- | --- | --- |
| `master` | `172.30.0.10` | NameNode、DataNode、ResourceManager、NodeManager、JobHistoryServer | NameNode(nn1)、ZKFC、JournalNode、QuorumPeerMain、DataNode、ResourceManager、NodeManager、JobHistoryServer |
| `worker1` | `172.30.0.11` | DataNode、NodeManager | NameNode(nn2)、ZKFC、JournalNode、QuorumPeerMain、DataNode、NodeManager |
| `worker2` | `172.30.0.12` | DataNode、NodeManager、SecondaryNameNode | JournalNode、QuorumPeerMain、DataNode、NodeManager |

> 四个 XML、`hadoop-env.sh`、`workers` 在三节点上内容完全一致（见 `02-config/step02-06-master-workers-checksums.png`）；
> 节点差异不靠复制不同配置，而是由 `scripts/02-start-cluster.sh` 按角色启动不同守护进程来体现，避免配置漂移。

---

## 2. 仓库结构

```text
hadoop-cluster-ops/
├── README.md
├── config/
│   ├── hosts.env                    # 节点名、IP、网段、端口、版本（hosts 参数化）
│   ├── core-site.base.xml.tpl       # 四个 XML 模板（BASE / HA 两套 core、hdfs）
│   ├── core-site.ha.xml.tpl
│   ├── hdfs-site.base.xml.tpl
│   ├── hdfs-site.ha.xml.tpl
│   ├── yarn-site.xml.tpl
│   ├── mapred-site.xml.tpl
│   ├── hadoop-env.sh.tpl
│   ├── workers.tpl
│   ├── chrony/                      # chrony 时间同步模板
│   ├── ssh/sshd_config              # 实验镜像 sshd 配置
│   └── zookeeper/zoo.cfg.tpl
├── docker/
│   ├── Containerfile                # 节点镜像定义（Ubuntu 22.04 + JDK11 + Hadoop + ZK）
│   ├── compose.yaml                 # 三节点声明式编排（等价拓扑）
│   ├── build.sh                     # 校验安装包并构建镜像
│   ├── CHECKSUMS.sha512             # Hadoop / ZooKeeper 官方 SHA512
│   └── entrypoint.sh
├── scripts/
│   ├── lib/common.sh                # 运行时抽象（docker / ns）、模板渲染、守护进程工具
│   ├── lib/ns-runtime.sh            # 受限沙箱后端（netns + chroot），普通 Docker 主机不需要
│   ├── 00-provision-nodes.sh        # 创建节点、hosts、SSH 免密、chrony、渲染配置
│   ├── 01-init-hdfs.sh              # BASE：格式化 NameNode（幂等）
│   ├── 06-init-ha.sh                # HA：ZK/JN → formatZK → format nn1 → bootstrapStandby nn2
│   ├── 02-start-cluster.sh          # 按 BASE/HA 阶段启动集群（幂等）
│   ├── 03-run-wordcount.sh          # 上传样例并运行 WordCount（结果断言）
│   ├── 04-verify-basic.sh           # 基础验收自动断言（进程/HDFS/YARN/fsck）
│   ├── 05-verify-ops.sh             # 运维验收自动断言（fsck/DataNode 宕机恢复/检查点）
│   ├── 08-verify-ha.sh              # HA 验收自动断言（kill -9 Active NN 自动切换）
│   ├── 99-teardown.sh               # 销毁节点（默认保留镜像/网络，--purge 一并清理）
│   └── tools/
│       ├── capture.py               # 真实命令回显/网页截图与日志采集
│       ├── capture_base.py          # BASE 阶段全量证据采集
│       ├── capture_ha.py            # HA 阶段全量证据采集
│       ├── node_exec_helper.sh      # 统一节点命令入口
│       ├── web_shot.sh              # headless Chromium 访问 Web UI
│       ├── export_report_pdf.py     # Markdown 报告 → A4 PDF（WeasyPrint）
│       ├── ns_proc_sync.sh          # NS 后端虚拟 /proc 同步
│       └── build_ns_rootfs.sh       # NS 后端根文件系统模板（仅受限沙箱）
├── data/sample.txt                  # WordCount 输入样例（含中文词）
├── evidence/
│   ├── screenshots/{01-env,02-config,03-start-verify,04-ops,05-ha,06-container}/
│   ├── screenshots/index.json       # 截图编号/文件/节点/命令/说明索引
│   └── logs/                        # 原始命令回显与验证日志
├── report/
│   ├── 技术报告.md
│   └── 技术报告.pdf                 # 57 页 A4，含封面、页码目录与全部截图
└── build/                           # 仅 .gitkeep 入库；大安装包不入库，由 build.sh 校验/下载
```

---

## 3. 快速开始（标准 Linux + Docker 主机）

前置：Linux x86_64、Docker 20.10+、`git`、`curl`、`python3`（含 Pillow，仅重新生成截图时需要）、4 GB 以上内存、约 10 GB 磁盘。

```bash
git clone <你的仓库地址> hadoop-cluster-ops
cd hadoop-cluster-ops

# 1) 构建节点镜像（自动下载/校验 Hadoop 3.3.6 与 ZooKeeper 3.7.2，约 1.5 GB 下载）
bash docker/build.sh

# 2) BASE 阶段：单 NameNode + SecondaryNameNode
bash scripts/00-provision-nodes.sh base
bash scripts/01-init-hdfs.sh
bash scripts/02-start-cluster.sh
bash scripts/03-run-wordcount.sh
bash scripts/04-verify-basic.sh      # 期望 PASS=20 FAIL=0
bash scripts/05-verify-ops.sh        # 期望 PASS=12 FAIL=0

# 3) 切换到 HA 阶段：2 NameNode + 3 JournalNode + 3 ZooKeeper + ZKFC
bash scripts/99-teardown.sh --yes
bash scripts/00-provision-nodes.sh ha
bash scripts/06-init-ha.sh
bash scripts/02-start-cluster.sh
bash scripts/03-run-wordcount.sh
bash scripts/04-verify-basic.sh      # 期望 PASS=28 FAIL=0
bash scripts/08-verify-ha.sh         # 期望 PASS=12 FAIL=0

# 4) （可选）重新采集证据截图与原始日志（顺序：BASE 阶段跑 capture_base.py，HA 阶段跑 capture_ha.py）
python3 scripts/tools/capture_base.py
# 切到 HA 并启动集群后：
python3 scripts/tools/capture_ha.py

# 5) （可选）重新导出 PDF 报告（需 python3-markdown、weasyprint 与 Noto CJK 字体）
python3 scripts/tools/export_report_pdf.py
```

> 证据采集顺序：BASE 阶段运行 `capture_base.py`，HA 阶段运行 `capture_ha.py`。
> `capture_ha.py` 要求 HA 基线为 `nn1(master)=active`、`nn2(worker1)=standby`，否则会退出并提示先恢复基线。

### 3.1 环境变量（均有默认值，一般无需设置）

| 变量 | 默认值 | 作用 |
| --- | --- | --- |
| `NODE_RUNTIME` | `docker` | `docker`：Docker 容器节点；`ns`：受限沙箱的 netns + chroot 节点 |
| `DOCKER_BIN` | `docker` | Docker CLI 路径（可指向包装脚本） |
| `NS_HOME` | `/home/user/hadoop-ns` | `ns` 后端运行目录（rootfs、虚拟 /proc、pid） |
| `NS_TEMPLATE` | `/home/user/hadoop-rootfs` | `ns` 后端根文件系统模板 |
| `HADOOP_MIRROR` | 清华镜像 | `docker/build.sh` 下载 Hadoop/ZooKeeper 时的镜像前缀 |

### 3.2 关于 `NODE_RUNTIME=ns`（本次实验环境的降级执行后端）

本次作业的实际运行环境是一个**无特权 Linux 沙箱**：cgroupfs 只读、无法加入宿主网络命名空间、禁止 `mknod`/挂载 procfs，因此 Docker 守护进程无法真正 `docker run` 容器（错误原文见 `evidence/logs/container-runtime-limitation.txt`）。
为此仓库实现了 `NODE_RUNTIME=ns` 后端，用 Linux 原语提供等价的三节点隔离：

- **网络**：`unshare -Urn` 用户+网络命名空间内建 `br-hadoop` 网桥 + 3 对 veth，分配 `172.30.0.10/11/12`；
- **节点隔离**：每节点独立 `mount` 根文件系统（chroot 副本）、`uts` 主机名、`ipc` 命名空间；
- **进程视图**：沙箱不能挂载 procfs，`scripts/tools/ns_proc_sync.sh` 按 netns 归属生成每节点虚拟 `/proc` 快照，使 `jps`、`kill -0` 只看到本节点进程；
- **兼容层**（仅 `ns` 模板需要，Docker 镜像不使用）：`liballow_setgroups.so`（userns `setgroups=deny` 下放行 sshd）、轻量 `ps`（Hadoop/ZooKeeper 启动脚本的 `ps -p`）、PEM 私钥格式（JSch 0.1.55 不支持 OpenSSH 新私钥格式）。

`ns` 模板构建（约 5 分钟，需 `sudo`、`debootstrap`、`gcc`）：

```bash
bash scripts/tools/build_ns_rootfs.sh
NODE_RUNTIME=ns bash scripts/00-provision-nodes.sh base
# 其余命令与 Docker 路径相同，只需在每条命令前加 NODE_RUNTIME=ns
```

> 交付的 `docker/Containerfile` 与 `docker/compose.yaml` 面向标准 Docker 主机；本次证据日志中的集群运行在 `ns` 后端上。
> 两者的 Hadoop / ZooKeeper / 配置文件与启动参数完全一致。

---

## 4. 关键设计与配置（详见报告第 2、3 节）

- **配置模板化**：`config/*.tpl` 用 `{{MASTER_HOST}}`、`{{DATA_ROOT}}` 等占位符，`00-provision-nodes.sh` 从 `config/hosts.env` 渲染后下发；改 IP/主机名只需改 `hosts.env`。
- **脚本幂等**：重复执行 `00/01/02/03/06` 不会重复格式化、不会重复写公钥、已运行守护进程跳过、WordCount 输出先清理再生成、fsck/HA 断言均自动等待。
- **状态与安全**：
  - `scripts/99-teardown.sh` 删除节点前需确认（或 `--yes`），只删节点容器/rootfs，默认保留镜像和网络；
  - `scripts/05-verify-ops.sh` 停止 `worker2` DataNode 用 SIGTERM，不删 `/data/hadoop/data`，结束后自动重启并等待副本恢复 3；
  - `scripts/08-verify-ha.sh` 仅 `kill -9` 当前 Active NameNode 进程，不删数据，随后自动重启并等待其以 Standby 回归；
  - 仓库不含任何密钥：SSH 密钥在 `00-provision-nodes.sh` 执行时于节点内生成，不入库。
- **HA 关键点**：
  - 3 个 JournalNode 允许 1 个故障；ZooKeeper 3 节点允许 1 个故障；
  - `dfs.ha.fencing.methods=sshfence`：需 PEM 格式私钥（`ssh-keygen -m PEM`）且 sshd 允许 `ssh-rsa`（兼容 Hadoop 内置 JSch 0.1.55），否则 ZKFC 选主后卡在 fencing，表现为“Active 被 kill 后 Standby 不切换”；
  - 实验中 `dfs.namenode.heartbeat.recheck-interval=2000`、`dfs.heartbeat.interval=1`，使 DataNode 判死约 14 秒（默认约 10.5 分钟），生产应恢复默认值。

---

## 5. 验证清单（与报告截图一一对应）

| # | 验证项 | 命令（摘要） | 期望结果 | 证据 |
| --- | --- | --- | --- | --- |
| 1 | 三节点 hosts/主机名 | `hostname; hostname -I; cat /etc/hosts` | master/worker1/worker2 → .10/.11/.12 | 图 1-1 ~ 1-3 |
| 2 | SSH 免密 | 各节点间 `ssh -o BatchMode=yes ... hostname` | 无需密码返回主机名 | 图 1-4 |
| 3 | 时间同步 | `chronyc tracking` | master Stratum 10，worker Stratum 11（Reference: master） | 图 1-5 ~ 1-7 |
| 4 | JDK | `java -version; echo $JAVA_HOME` | 3 节点均 OpenJDK 11 | 图 1-8 |
| 5 | 四个 XML / env / workers | `cat /opt/hadoop/etc/hadoop/...` | 配置完整、三节点 md5 一致 | 图 2-1 ~ 2-6 |
| 6 | 进程齐全 | 各节点 `jps -l` | master: NN/DN/RM/NM/JHS；worker1: DN/NM；worker2: DN/NM/SNN | 图 3-1 ~ 3-3 |
| 7 | HDFS 读写 | `hdfs dfs -put/ls/cat` | sample.txt 写入并可读回，副本 3 | 图 3-4、3-5 |
| 8 | MapReduce | `hadoop jar ... wordcount ...` | exit_code=0，`_SUCCESS`，hadoop=9、hdfs=4、zookeeper=3、集群=2 | 图 3-6 ~ 3-8 |
| 9 | Web UI | NN:9870 / RM:8088 / JHS:19888 / Explorer | 3 Live Nodes、YARN 3 节点、WordCount SUCCEEDED | 图 3-9 ~ 3-13 |
| 10 | 副本 3 fsck | `hdfs fsck ... -replicaDetails` | 3 个 replica，Average block replication=3.0，HEALTHY | 图 4-1 |
| 11 | DataNode 宕机 | kill worker2 DataNode → report/fsck → 重启 | Live=2/Dead=1、Under-replicated=1、平均副本 2.0 → 恢复 3/0/3.0 | 图 4-2 ~ 4-6 |
| 12 | edits/fsimage 检查点 | `rollEdits` + `saveNamespace` + `ls current/` + SNN 日志 | 新 fsimage/edits，SNN “Checkpoint done” | 图 4-7 ~ 4-9 |
| 13 | HA 集群基线 | 3 节点 `jps -l`、`zkServer.sh status`、`haadmin -getAllServiceState` | ZK 1 leader+2 follower；nn1 active / nn2 standby；3 DN | 图 5-4 ~ 5-11 |
| 14 | HA 自动切换 | `kill -9` master NameNode | worker1 nn2 在约 3 秒内自动 active；ZKFC 日志 Fencing successful / Successfully transitioned | 图 5-12 ~ 5-16 |
| 15 | 切换后可用 & 回归 | HDFS put/ls/cat；重启旧 NN | 读写成功；nn1 以 standby 回归，nn2 保持 active | 图 5-15、5-17 ~ 5-19 |
| 16 | HA 检查点/日志 | rollEdits/saveNamespace/ls current & journal | 新 fsimage/edits、JournalNode 3 副本、fsck HEALTHY | 图 5-20 ~ 5-24 |
| 17 | 容器化与工程化 | `docker/build.sh`、Containerfile、compose、校验和、Git 提交 | 安装包 SHA512 通过、脚本语法通过、多次 Git 提交 | 图 6-1 ~ 6-4 |

自动断言结果（原始日志在 `evidence/logs/`）：
- BASE `verify-basic-base.log`：**PASS=20 FAIL=0**
- BASE `verify-ops-base.log`：**PASS=12 FAIL=0**
- HA `verify-basic-ha.log`：**PASS=28 FAIL=0**
- HA `verify-ha.log`：**PASS=12 FAIL=0**

---

## 6. 常见问题（FAQ）

1. **`hdfs --daemon start` 返回 1，但进程已经起来**
   Hadoop 3 的 `hadoop_start_daemon_wrapper` 最后用 `ps -p $!` 判断进程；在受限沙箱的虚拟 `/proc` 下 procps 会拒绝工作。`ns` 模板已提供轻量 `/usr/local/bin/ps`；标准 Docker 容器中 procps 正常。脚本本身也不依赖启动命令返回值，而是轮询进程是否真的拉起。
2. **HA 下 kill 掉 Active 后 Standby 一直不切换**
   查看新 Active 节点的 `hadoop-root-zkfc-*.log`：若出现 `Auth fail`，多为 JSch 0.1.55 不识别 OpenSSH 新格式私钥或不支持 `rsa-sha2-*`。解决：`ssh-keygen -p -m PEM -N "" -P "" -f /root/.ssh/id_rsa`，并在 `sshd_config` 增加 `PubkeyAcceptedAlgorithms +ssh-rsa` 后重启 sshd。本仓库已内置这两项。
3. **DataNode 宕机后等了很久 `Dead datanodes` 仍为 0**
   默认判死时间 = `2 × dfs.namenode.heartbeat.recheck-interval(300000ms) + 10 × dfs.heartbeat.interval(3s) ≈ 10.5 分钟`。实验配置改为 `2000ms` + `1s`，约 14 秒即可观察；生产请勿使用实验值。
4. **WordCount 卡在 RUNNING 或 Reduce 失败**
   检查 `yarn-site.xml` 的 `yarn.nodemanager.aux-services=mapreduce_shuffle` 是否拼写正确、`mapred-site.xml` 是否给容器传入 `HADOOP_MAPRED_HOME`，以及 `yarn node -list -all` 是否有 3 个 RUNNING 节点。本实验为 4 GB 内存把每个 NM 设为 1024 MB、容器 256 MB；物理机可适当调大。
5. **`hdfs fsck` 在副本不足时仍显示 `Status: HEALTHY`**
   Hadoop 的 `HEALTHY` 表示没有缺失/损坏块；副本不足通过 `Under-replicated blocks`、`Missing replicas` 和 `Average block replication` 体现。本报告图 4-3/4-4 明确给出这些指标，不把 HEALTHY 误读为“副本已满”。
6. **`zkServer.sh start` 打印 FAILED TO START，但 `jps` 有 QuorumPeerMain**
   `zkServer.sh` 启动 1 秒后立刻 `ps -p` 检查，在虚拟 `/proc` 快照下可能误判。`scripts/lib/common.sh` 的 `zk_start` 以 `ruok → imok` 为最终判据并轮询，不依赖该返回值。
7. **端口冲突**
   单机跑三节点必须使用独立网络命名空间/容器 IP；不要让三个实例共享同一网络栈后都绑定 `0.0.0.0:8020/9870`。本仓库通过 `hadoop-net`（Docker）或 `br-hadoop` + veth（NS）隔离。
8. **内存不足 / OOM**
   4 GB 内存运行 HA 共 14 个 JVM，已在 `hadoop-env.sh` 中压到 64–256 MB 堆并启用 SerialGC。若宿主机小于 4 GB，可只对 BASE 阶段做完整验证；HA 阶段建议 6–8 GB。
9. **重置实验**
   `bash scripts/99-teardown.sh --yes --purge` 可彻底清理节点和网络；镜像/NS 模板保留以便快速重建。`--purge` 后需重新执行 `00-provision-nodes.sh`。

---

## 7. 参考资料

- Apache Hadoop 3.3.6 官方文档：<https://hadoop.apache.org/docs/r3.3.6/>
- HDFS High Availability Using the Quorum Journal Manager：<https://hadoop.apache.org/docs/r3.3.6/hadoop-project-dist/hadoop-hdfs/HDFSHighAvailabilityWithQJM.html>
- Apache ZooKeeper 3.7 文档：<https://zookeeper.apache.org/doc/r3.7.2/>
- Hadoop 3.3.6 / ZooKeeper 3.7.2 官方发布包与 SHA512 校验文件（`archive.apache.org` / `downloads.apache.org`，校验值固化在 `docker/CHECKSUMS.sha512`）
- 安装包下载使用清华大学开源镜像站加速：<https://mirrors.tuna.tsinghua.edu.cn/apache/>
- JSch 0.1.55 与 OpenSSH 新算法兼容说明：Hadoop `SshFenceByTcpPort` 使用 JSch，故实验环境启用 PEM 私钥与 `ssh-rsa`。
- 除上述开源软件与官方文档外，本仓库脚本、模板、截图与报告均为独立完成；未复制他人仓库或密钥。

---

## 8. Git 与提交说明（提交前由学生完成）

本仓库已初始化并保留多次有意义的提交（`git log` 见报告图 6-4）。提交到远端时执行：

```bash
git remote add origin <你的 GitHub / Gitee 仓库地址>
git branch -M main
git push -u origin main
```

- 若仓库为 **Public**：直接提交链接即可。
- 若仓库为 **Private（闭源）**：在 GitHub 仓库 `Settings → Collaborators and teams → Add people` 将教师账号 **`nicezack`** 添加为 **Read**（只读）观察者，再提交链接。
- 最终提交前请确认 `git status` 干净，且不含 `.state/`、`build/*.tar.gz` 或任何私钥/真实凭据（`.gitignore` 已排除）。