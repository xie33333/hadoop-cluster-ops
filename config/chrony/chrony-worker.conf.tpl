# worker 节点 chrony 配置：统一以 master 为集群内时间源
server {{MASTER_HOST}} iburst
driftfile /var/lib/chrony/chrony.drift
makestep 1.0 3
logdir /var/log/chrony