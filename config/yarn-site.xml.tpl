<?xml version="1.0" encoding="UTF-8"?>
<?xml-stylesheet type="text/xsl" href="configuration.xsl"?>
<!--
  yarn-site.xml
  目的：ResourceManager 固定在 master，3 个 NodeManager 通过 mapreduce_shuffle 辅助服务运行 MR。
-->
<configuration>
  <property>
    <name>yarn.resourcemanager.hostname</name>
    <value>{{MASTER_HOST}}</value>
    <description>RM 地址；不存在或解析错误会导致 NodeManager 无法注册。</description>
  </property>
  <property>
    <name>yarn.resourcemanager.webapp.address</name>
    <value>{{MASTER_HOST}}:{{RM_HTTP_PORT}}</value>
  </property>
  <property>
    <name>yarn.nodemanager.aux-services</name>
    <value>mapreduce_shuffle</value>
    <description>Shuffle 辅助服务；拼写错误或缺失将导致 Reduce 阶段无法拉取 Map 输出。</description>
  </property>
  <property>
    <name>yarn.nodemanager.aux-services.mapreduce_shuffle.class</name>
    <value>org.apache.hadoop.mapred.ShuffleHandler</value>
  </property>
  <property>
    <name>yarn.nodemanager.env-whitelist</name>
    <value>JAVA_HOME,HADOOP_COMMON_HOME,HADOOP_HDFS_HOME,HADOOP_CONF_DIR,CLASSPATH_PREPEND_DISTCACHE,HADOOP_YARN_HOME,HADOOP_HOME,HADOOP_MAPRED_HOME</value>
    <description>将 HADOOP_MAPRED_HOME 等传入容器，避免 MRAppMaster 找不到类。</description>
  </property>
  <property>
    <name>yarn.nodemanager.resource.memory-mb</name>
    <value>1024</value>
    <description>单 NM 可分配内存；3 节点合计 3072 MB，适配 4 GB 实验机。</description>
  </property>
  <property>
    <name>yarn.nodemanager.resource.cpu-vcores</name>
    <value>1</value>
  </property>
  <property>
    <name>yarn.scheduler.minimum-allocation-mb</name>
    <value>128</value>
  </property>
  <property>
    <name>yarn.scheduler.maximum-allocation-mb</name>
    <value>1024</value>
  </property>
  <property>
    <name>yarn.nodemanager.pmem-check-enabled</name>
    <value>false</value>
    <description>容器环境中物理内存统计偏差较大，关闭以避免误杀。</description>
  </property>
  <property>
    <name>yarn.nodemanager.vmem-check-enabled</name>
    <value>false</value>
    <description>关闭虚拟内存检查，否则 JVM 容器可能被误判超限。</description>
  </property>
  <property>
    <name>yarn.log-aggregation-enable</name>
    <value>false</value>
  </property>
  <property>
    <name>yarn.nodemanager.webapp.address</name>
    <value>0.0.0.0:8042</value>
  </property>
</configuration>