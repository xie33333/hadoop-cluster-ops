# ZooKeeper 3 节点配置模板
tickTime=2000
initLimit=10
syncLimit=5
dataDir={{ZK_DATA_DIR}}
clientPort={{ZK_CLIENT_PORT}}
maxClientCnxns=60
# 关闭内置 AdminServer，避免在容器内额外占用 8080 端口
admin.enableServer=false
# 允许 ruok/stat/conf 四字命令用于健康检查
4lw.commands.whitelist=stat,ruok,conf,mntr
server.1={{MASTER_HOST}}:2888:3888
server.2={{WORKER1_HOST}}:2888:3888
server.3={{WORKER2_HOST}}:2888:3888