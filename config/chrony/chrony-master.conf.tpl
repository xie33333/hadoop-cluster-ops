# master 节点 chrony 配置：优先同步公网 NTP；若实验环境禁用 UDP 123，
# 则用 local stratum 10 作为集群内部时间源，供 worker1/worker2 同步。
server ntp.aliyun.com iburst
server ntp1.aliyun.com iburst
driftfile /var/lib/chrony/chrony.drift
makestep 1.0 3
rtcsync
allow {{SUBNET}}
local stratum 10
logdir /var/log/chrony