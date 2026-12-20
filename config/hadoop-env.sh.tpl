# ============================================================
# hadoop-env.sh（由 scripts/00-provision-nodes.sh 模板渲染）
# 所有节点内容一致；节点差异通过启动的守护进程体现，而不是复制不同配置。
# ============================================================
export JAVA_HOME={{JAVA_HOME}}
export HADOOP_HOME={{HADOOP_HOME}}
export HADOOP_CONF_DIR={{HADOOP_HOME}}/etc/hadoop
export HADOOP_MAPRED_HOME={{HADOOP_HOME}}
export HADOOP_COMMON_HOME={{HADOOP_HOME}}
export HADOOP_HDFS_HOME={{HADOOP_HOME}}
export HADOOP_YARN_HOME={{HADOOP_HOME}}
export PATH=$HADOOP_HOME/bin:$HADOOP_HOME/sbin:$PATH

export HADOOP_LOG_DIR={{DATA_ROOT}}/logs
export HADOOP_PID_DIR={{DATA_ROOT}}/run
export HADOOP_IDENT_STRING=root
export HADOOP_ROOT_LOGGER=WARN,console

# 运行守护进程的操作系统用户（容器内统一为 root）
export HDFS_NAMENODE_USER=root
export HDFS_DATANODE_USER=root
export HDFS_SECONDARYNAMENODE_USER=root
export HDFS_JOURNALNODE_USER=root
export HDFS_ZKFC_USER=root
export YARN_RESOURCEMANAGER_USER=root
export YARN_NODEMANAGER_USER=root
export MAPRED_HISTORYSERVER_USER=root

# 小内存实验集群：限制各 JVM 堆，防止 4 GB 宿主机 OOM
export HDFS_NAMENODE_OPTS="-Xms128m -Xmx256m -XX:+UseSerialGC -Djava.net.preferIPv4Stack=true"
export HDFS_DATANODE_OPTS="-Xms64m -Xmx192m -XX:+UseSerialGC -Djava.net.preferIPv4Stack=true"
export HDFS_SECONDARYNAMENODE_OPTS="-Xms64m -Xmx128m -XX:+UseSerialGC -Djava.net.preferIPv4Stack=true"
export HDFS_JOURNALNODE_OPTS="-Xms64m -Xmx128m -XX:+UseSerialGC -Djava.net.preferIPv4Stack=true"
export HDFS_ZKFC_OPTS="-Xms32m -Xmx64m -XX:+UseSerialGC -Djava.net.preferIPv4Stack=true"
export YARN_RESOURCEMANAGER_OPTS="-Xms128m -Xmx256m -XX:+UseSerialGC -Djava.net.preferIPv4Stack=true"
export YARN_NODEMANAGER_OPTS="-Xms64m -Xmx192m -XX:+UseSerialGC -Djava.net.preferIPv4Stack=true"
export MAPRED_HISTORYSERVER_OPTS="-Xms64m -Xmx128m -XX:+UseSerialGC -Djava.net.preferIPv4Stack=true"