<?xml version="1.0" encoding="UTF-8"?>
<?xml-stylesheet type="text/xsl" href="configuration.xsl"?>
<!--
  hdfs-site.xml（HA 阶段：2 NameNode + 3 JournalNode + 3 ZooKeeper + ZKFC）
  目的：基于 QJM 共享编辑日志与 ZKFC 自动选主，实现 Active NameNode 宕机后自动切换。
-->
<configuration>
  <property>
    <name>dfs.replication</name>
    <value>3</value>
  </property>
  <property>
    <name>dfs.namenode.name.dir</name>
    <value>file://{{DATA_ROOT}}/name</value>
  </property>
  <property>
    <name>dfs.datanode.data.dir</name>
    <value>file://{{DATA_ROOT}}/data</value>
  </property>

  <!-- ===== HDFS HA 核心配置 ===== -->
  <property>
    <name>dfs.nameservices</name>
    <value>mycluster</value>
    <description>逻辑名称服务 ID，供客户端和 JournalNode 路径使用。</description>
  </property>
  <property>
    <name>dfs.ha.namenodes.mycluster</name>
    <value>nn1,nn2</value>
    <description>两个 NameNode 的逻辑 ID：nn1 在 master，nn2 在 worker1。</description>
  </property>
  <property>
    <name>dfs.namenode.rpc-address.mycluster.nn1</name>
    <value>{{MASTER_HOST}}:{{NN_RPC_PORT}}</value>
  </property>
  <property>
    <name>dfs.namenode.rpc-address.mycluster.nn2</name>
    <value>{{WORKER1_HOST}}:{{NN_RPC_PORT}}</value>
  </property>
  <property>
    <name>dfs.namenode.http-address.mycluster.nn1</name>
    <value>{{MASTER_HOST}}:{{NN_HTTP_PORT}}</value>
  </property>
  <property>
    <name>dfs.namenode.http-address.mycluster.nn2</name>
    <value>{{WORKER1_HOST}}:{{NN_HTTP_PORT}}</value>
  </property>
  <property>
    <name>dfs.namenode.shared.edits.dir</name>
    <value>qjournal://{{MASTER_HOST}}:{{JN_RPC_PORT}};{{WORKER1_HOST}}:{{JN_RPC_PORT}};{{WORKER2_HOST}}:{{JN_RPC_PORT}}/mycluster</value>
    <description>QJM 共享编辑日志地址，3 个 JournalNode 允许 1 个故障，必须至少 2 个存活才能写入。</description>
  </property>
  <property>
    <name>dfs.journalnode.edits.dir</name>
    <value>{{DATA_ROOT}}/journal</value>
    <description>JournalNode 本地 edits 存储目录。</description>
  </property>
  <property>
    <name>dfs.client.failover.proxy.provider.mycluster</name>
    <value>org.apache.hadoop.hdfs.server.namenode.ha.ConfiguredFailoverProxyProvider</value>
    <description>客户端自动重试 Active NameNode 的代理提供者。</description>
  </property>
  <property>
    <name>dfs.ha.fencing.methods</name>
    <value>sshfence</value>
    <description>脑裂时通过 SSH 登录旧 Active 节点并结束其 NameNode 进程。</description>
  </property>
  <property>
    <name>dfs.ha.fencing.ssh.private-key-files</name>
    <value>/root/.ssh/id_rsa</value>
  </property>
  <property>
    <name>dfs.ha.fencing.ssh.connect-timeout</name>
    <value>10000</value>
  </property>
  <property>
    <name>dfs.ha.automatic-failover.enabled</name>
    <value>true</value>
    <description>由 ZKFC 自动选主；若为 false，需要手工 failover。</description>
  </property>

  <!-- ===== 检查点（HA 阶段由 Standby NameNode 负责） ===== -->
  <property>
    <name>dfs.namenode.checkpoint.period</name>
    <value>60</value>
  </property>
  <property>
    <name>dfs.namenode.checkpoint.check.period</name>
    <value>10</value>
  </property>
  <property>
    <name>dfs.namenode.checkpoint.txns</name>
    <value>1000</value>
  </property>
  <property>
    <name>dfs.ha.tail-edits.period</name>
    <value>10</value>
  </property>

  <property>
    <name>dfs.namenode.safemode.threshold-pct</name>
    <value>0.999f</value>
  </property>
  <property>
    <name>dfs.namenode.handler.count</name>
    <value>10</value>
  </property>
  <property>
    <name>dfs.datanode.handler.count</name>
    <value>5</value>
  </property>
  <!-- 实验参数：缩短 DataNode 判死时间（默认约 10.5 分钟） -->
  <property>
    <name>dfs.namenode.heartbeat.recheck-interval</name>
    <value>2000</value>
  </property>
  <property>
    <name>dfs.heartbeat.interval</name>
    <value>1</value>
  </property>
</configuration>