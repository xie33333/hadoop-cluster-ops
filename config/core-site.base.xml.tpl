<?xml version="1.0" encoding="UTF-8"?>
<?xml-stylesheet type="text/xsl" href="configuration.xsl"?>
<!--
  core-site.xml（BASE 单 NameNode 阶段）
  目的：指定默认文件系统、Hadoop 临时目录、Web 静态用户与代理用户。
-->
<configuration>
  <property>
    <name>fs.defaultFS</name>
    <value>hdfs://{{MASTER_HOST}}:{{NN_RPC_PORT}}</value>
    <description>客户端默认访问的 HDFS 地址；必须与 NameNode 实际 RPC 地址一致。</description>
  </property>
  <property>
    <name>hadoop.tmp.dir</name>
    <value>{{DATA_ROOT}}/tmp</value>
    <description>Hadoop 本地临时目录，不能使用 /tmp，否则容器重启易丢失。</description>
  </property>
  <property>
    <name>io.file.buffer.size</name>
    <value>131072</value>
    <description>顺序读写缓冲区 128 KB。</description>
  </property>
  <property>
    <name>hadoop.http.staticuser.user</name>
    <value>root</value>
    <description>Web UI 浏览 HDFS 时使用的静态用户（仅实验环境）。</description>
  </property>
  <property>
    <name>hadoop.proxyuser.root.hosts</name>
    <value>*</value>
  </property>
  <property>
    <name>hadoop.proxyuser.root.groups</name>
    <value>*</value>
  </property>
</configuration>