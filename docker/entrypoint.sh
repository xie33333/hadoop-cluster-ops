#!/bin/bash
# 容器 PID 1：启动 sshd 后保持容器存活，其余守护进程由集群脚本按角色启动。
set -e
mkdir -p /run/sshd /var/log/chrony
/usr/sbin/sshd
exec sleep infinity