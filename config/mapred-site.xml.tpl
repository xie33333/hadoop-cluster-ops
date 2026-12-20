<?xml version="1.0" encoding="UTF-8"?>
<?xml-stylesheet type="text/xsl" href="configuration.xsl"?>
<!--
  mapred-site.xml
  目的：MapReduce 运行在 YARN 上，JobHistoryServer 固定在 master。
-->
<configuration>
  <property>
    <name>mapreduce.framework.name</name>
    <value>yarn</value>
    <description>使用 YARN 调度；若写成 local，作业不会出现在 YARN/History UI。</description>
  </property>
  <property>
    <name>mapreduce.jobhistory.address</name>
    <value>{{MASTER_HOST}}:10020</value>
  </property>
  <property>
    <name>mapreduce.jobhistory.webapp.address</name>
    <value>{{MASTER_HOST}}:{{JHS_HTTP_PORT}}</value>
  </property>
  <property>
    <name>yarn.app.mapreduce.am.env</name>
    <value>HADOOP_MAPRED_HOME={{HADOOP_HOME}}</value>
    <description>向 MRAppMaster 容器传递 MapReduce 安装目录，否则易报找不到主类。</description>
  </property>
  <property>
    <name>mapreduce.map.env</name>
    <value>HADOOP_MAPRED_HOME={{HADOOP_HOME}}</value>
  </property>
  <property>
    <name>mapreduce.reduce.env</name>
    <value>HADOOP_MAPRED_HOME={{HADOOP_HOME}}</value>
  </property>
  <property>
    <name>yarn.app.mapreduce.am.resource.mb</name>
    <value>256</value>
  </property>
  <property>
    <name>yarn.app.mapreduce.am.command-opts</name>
    <value>-Xmx192m -XX:+UseSerialGC</value>
  </property>
  <property>
    <name>mapreduce.map.memory.mb</name>
    <value>256</value>
  </property>
  <property>
    <name>mapreduce.reduce.memory.mb</name>
    <value>256</value>
  </property>
  <property>
    <name>mapreduce.map.java.opts</name>
    <value>-Xmx192m -XX:+UseSerialGC</value>
  </property>
  <property>
    <name>mapreduce.reduce.java.opts</name>
    <value>-Xmx192m -XX:+UseSerialGC</value>
  </property>
  <property>
    <name>mapreduce.task.io.sort.mb</name>
    <value>64</value>
  </property>
  <property>
    <name>mapreduce.task.timeout</name>
    <value>600000</value>
  </property>
</configuration>