<?xml version="1.0" encoding="UTF-8"?>
<?xml-stylesheet type="text/xsl" href="configuration.xsl"?>
<!--
  hdfs-site.xml（BASE 单 NameNode + SecondaryNameNode 阶段）
  目的：3 副本、NameNode/DataNode 数据目录、检查点周期与 SecondaryNameNode 地址。
-->
<configuration>
  <property>
    <name>dfs.replication</name>
    <value>3</value>
    <description>默认块副本数；必须不超过 DataNode 数量，否则 fsck 长期 Under-replicated。</description>
  </property>
  <property>
    <name>dfs.namenode.name.dir</name>
    <value>file://{{DATA_ROOT}}/name</value>
    <description>NameNode 元数据（fsimage/edits）目录。</description>
  </property>
  <property>
    <name>dfs.datanode.data.dir</name>
    <value>file://{{DATA_ROOT}}/data</value>
    <description>DataNode 数据块目录。</description>
  </property>
  <property>
    <name>dfs.namenode.checkpoint.dir</name>
    <value>file://{{DATA_ROOT}}/namesecondary</value>
    <description>SecondaryNameNode 检查点目录。</description>
  </property>
  <property>
    <name>dfs.namenode.secondary.http-address</name>
    <value>{{WORKER2_HOST}}:9868</value>
    <description>SecondaryNameNode 固定部署在 worker2，避免与 NameNode 争抢 master 资源。</description>
  </property>
  <property>
    <name>dfs.namenode.checkpoint.period</name>
    <value>60</value>
    <description>实验中缩短为 60 秒，便于观察检查点；生产建议 3600 秒。</description>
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
  <!-- 实验参数：缩短 DataNode 判死时间（默认 2*300s + 10*3s = 630s，不适合课堂验证） -->
  <property>
    <name>dfs.namenode.heartbeat.recheck-interval</name>
    <value>2000</value>
  </property>
  <property>
    <name>dfs.heartbeat.interval</name>
    <value>1</value>
  </property>
</configuration>