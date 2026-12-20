<?xml version="1.0" encoding="UTF-8"?>
<?xml-stylesheet type="text/xsl" href="configuration.xsl"?>
<!--
  core-site.xml（HA 阶段）
  目的：把默认文件系统切换为逻辑名称服务 mycluster，并通过 ZooKeeper 实现自动选主。
-->
<configuration>
  <property>
    <name>fs.defaultFS</name>
    <value>hdfs://mycluster</value>
    <description>HA 逻辑名称服务；客户端通过 ConfiguredFailoverProxyProvider 自动找到 Active NameNode。</description>
  </property>
  <property>
    <name>hadoop.tmp.dir</name>
    <value>{{DATA_ROOT}}/tmp</value>
  </property>
  <property>
    <name>io.file.buffer.size</name>
    <value>131072</value>
  </property>
  <property>
    <name>hadoop.http.staticuser.user</name>
    <value>root</value>
  </property>
  <property>
    <name>hadoop.proxyuser.root.hosts</name>
    <value>*</value>
  </property>
  <property>
    <name>hadoop.proxyuser.root.groups</name>
    <value>*</value>
  </property>
  <property>
    <name>ha.zookeeper.quorum</name>
    <value>{{MASTER_HOST}}:{{ZK_CLIENT_PORT}},{{WORKER1_HOST}}:{{ZK_CLIENT_PORT}},{{WORKER2_HOST}}:{{ZK_CLIENT_PORT}}</value>
    <description>ZKFC 与 NameNode 使用的 ZooKeeper 集群地址；缺失会导致 ZKFC 无法选主。</description>
  </property>
  <property>
    <name>ha.zookeeper.session-timeout.ms</name>
    <value>10000</value>
    <description>ZK 会话超时；值过大将延长故障切换时间。</description>
  </property>
</configuration>