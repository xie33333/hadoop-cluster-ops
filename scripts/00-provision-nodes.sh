#!/usr/bin/env bash
# ============================================================
# 00-provision-nodes.sh
# 目的：按 config/hosts.env 创建/启动 3 个节点容器，并完成：
#       hosts、SSH 全互信、chrony 时间同步、数据目录、Hadoop/ZooKeeper 配置渲染。
# 用法：bash scripts/00-provision-nodes.sh [base|ha]
# 幂等：容器/网络/密钥存在则复用；配置每次按模板覆盖，结果一致。
# ============================================================
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

PROFILE="${1:-${PROFILE:-base}}"
[[ "$PROFILE" == "base" || "$PROFILE" == "ha" ]] || die "PROFILE 只能是 base 或 ha，当前：$PROFILE"
docker_require

CUR="$(current_profile)"
if [[ -n "$CUR" && "$CUR" != "$PROFILE" ]]; then
  die "当前集群阶段为 $CUR，要切换到 $PROFILE 请先执行：bash scripts/99-teardown.sh --yes"
fi

log "========== 阶段：${PROFILE} =========="

# 1. 镜像/模板与网络（均幂等）
if [[ "$RUNTIME" == "docker" ]]; then
  if ! "$DOCKER_BIN" image inspect "${IMAGE_NAME}:${IMAGE_TAG}" >/dev/null 2>&1; then
    die "镜像 ${IMAGE_NAME}:${IMAGE_TAG} 不存在，请先执行 bash docker/build.sh"
  fi
fi
runtime_ensure_network

# 2. 节点（存在则启动，不存在则创建；Docker=容器，ns=命名空间节点）
for n in $NODES; do
  runtime_ensure_node "$n"
done
echo "$PROFILE" > "$STATE_DIR/profile"

# 等待节点内 shell 可用
for n in $NODES; do
  for _ in $(seq 1 30); do
    node_exec "$n" 'true' >/dev/null 2>&1 && break
    sleep 1
  done
  node_exec "$n" 'true' >/dev/null 2>&1 || die "节点 $n 无法执行命令"
done

# 3. 基础目录与 profile 环境
for n in $NODES; do
  log "$n: 初始化目录与全局环境变量"
  node_exec "$n" 'mkdir -p /data/hadoop/{name,data,tmp,logs,run,namesecondary,journal} /data/zookeeper/logs /var/log/chrony /run/chrony /root/.ssh && chmod 700 /root/.ssh'
  cat > "$STATE_DIR/profile.sh" <<EOF
export JAVA_HOME=${JAVA_HOME}
export HADOOP_HOME=${HADOOP_HOME}
export HADOOP_CONF_DIR=${HADOOP_HOME}/etc/hadoop
export HADOOP_MAPRED_HOME=${HADOOP_HOME}
export HADOOP_COMMON_HOME=${HADOOP_HOME}
export HADOOP_HDFS_HOME=${HADOOP_HOME}
export HADOOP_YARN_HOME=${HADOOP_HOME}
export HADOOP_LOG_DIR=${DATA_ROOT}/logs
export HADOOP_PID_DIR=${DATA_ROOT}/run
export ZOOKEEPER_HOME=${ZK_HOME}
export ZK_HOME=${ZK_HOME}
export ZOO_LOG_DIR=${ZK_DATA_DIR}/logs
export ZK_SERVER_HEAP=128
export SERVER_JVMFLAGS="-Xms64m -Xmx128m -XX:+UseSerialGC"
export PATH=${HADOOP_HOME}/bin:${HADOOP_HOME}/sbin:${ZK_HOME}/bin:\$PATH
EOF
  node_cp "$STATE_DIR/profile.sh" "$n" /etc/profile.d/hadoop-cluster.sh
done

# 4. SSH 全互信（每节点独立密钥，公钥互相追加；重复执行不产生重复行）
log "配置 SSH 免密登录..."
for n in $NODES; do
  node_exec "$n" 'test -f /root/.ssh/id_rsa || ssh-keygen -t rsa -b 4096 -m PEM -N "" -f /root/.ssh/id_rsa -q; chmod 600 /root/.ssh/id_rsa; touch /root/.ssh/authorized_keys; chmod 600 /root/.ssh/authorized_keys'
done
for n in $NODES; do
  pub="$(node_exec "$n" 'cat /root/.ssh/id_rsa.pub')"
  for m in $NODES; do
    node_exec "$m" "grep -qxF '$pub' /root/.ssh/authorized_keys || echo '$pub' >> /root/.ssh/authorized_keys"
  done
done
cat > "$STATE_DIR/ssh_config" <<'EOF'
Host *
    StrictHostKeyChecking no
    UserKnownHostsFile /dev/null
    LogLevel ERROR
    IdentityFile ~/.ssh/id_rsa
    User root
EOF
for n in $NODES; do
  node_cp "$STATE_DIR/ssh_config" "$n" /root/.ssh/config
  node_exec "$n" 'chmod 600 /root/.ssh/config'
done
# 触发一次 SSH 连接，确认免密可用
node_exec "$MASTER_HOST" 'ssh -o BatchMode=yes -o PasswordAuthentication=no worker1 hostname' >/dev/null \
  || die "SSH 免密失败：master -> worker1"

# 5. 时间同步：chrony（-x 仅跟踪时间不修改宿主机时钟，适合容器实验环境）
log "配置 chrony 时间同步..."
for n in $NODES; do
  if [[ "$n" == "$MASTER_HOST" ]]; then
    render_template "$ROOT/config/chrony/chrony-master.conf.tpl" "$STATE_DIR/config/$n/chrony.conf"
  else
    render_template "$ROOT/config/chrony/chrony-worker.conf.tpl" "$STATE_DIR/config/$n/chrony.conf"
  fi
  node_cp "$STATE_DIR/config/$n/chrony.conf" "$n" /etc/chrony/chrony.conf
  # 幂等：先按虚拟/真实 /proc 的 comm 找到旧 chronyd 并优雅停止，再启动（-x 仅跟踪不改时钟）
  node_exec "$n" 'for f in /proc/[0-9]*/comm; do [ -r "$f" ] || continue; if [ "$(cat "$f" 2>/dev/null)" = "chronyd" ]; then kill "$(basename "$(dirname "$f")")" 2>/dev/null || true; fi; done; sleep 1; chronyd -x -u root -f /etc/chrony/chrony.conf'
done
sleep 3

# 6. 渲染 Hadoop 配置（四个 xml + hadoop-env.sh + workers）
log "渲染 Hadoop 配置（profile=${PROFILE}）..."
for n in $NODES; do
  cfg="$STATE_DIR/config/$n"
  mkdir -p "$cfg"
  if [[ "$PROFILE" == "base" ]]; then
    render_template "$ROOT/config/core-site.base.xml.tpl" "$cfg/core-site.xml"
    render_template "$ROOT/config/hdfs-site.base.xml.tpl" "$cfg/hdfs-site.xml"
  else
    render_template "$ROOT/config/core-site.ha.xml.tpl" "$cfg/core-site.xml"
    render_template "$ROOT/config/hdfs-site.ha.xml.tpl" "$cfg/hdfs-site.xml"
  fi
  render_template "$ROOT/config/yarn-site.xml.tpl" "$cfg/yarn-site.xml"
  render_template "$ROOT/config/mapred-site.xml.tpl" "$cfg/mapred-site.xml"
  render_template "$ROOT/config/hadoop-env.sh.tpl" "$cfg/hadoop-env.sh"
  # workers 文件按 NODES 逐行生成，实现 hosts 参数化
  : > "$cfg/workers"
  for m in $NODES; do printf '%s\n' "$m" >> "$cfg/workers"; done

  for f in core-site.xml hdfs-site.xml yarn-site.xml mapred-site.xml hadoop-env.sh workers; do
    # 使用版本化真实目录作为目标，兼容 NS 后端（宿主机侧不解析 chroot 内 /opt/hadoop 符号链接）
    node_cp "$cfg/$f" "$n" "/opt/hadoop-${HADOOP_VERSION}/etc/hadoop/$f"
  done
  node_exec "$n" 'chmod 644 /opt/hadoop/etc/hadoop/*.xml /opt/hadoop/etc/hadoop/workers; chmod 755 /opt/hadoop/etc/hadoop/hadoop-env.sh'
done

# 7. HA 阶段：ZooKeeper 配置与 myid（base 不启动 ZK，但提前准备配置便于对照）
if [[ "$PROFILE" == "ha" ]]; then
  log "渲染 ZooKeeper 配置与 myid..."
  for n in $NODES; do
    cfg="$STATE_DIR/config/$n"
    render_template "$ROOT/config/zookeeper/zoo.cfg.tpl" "$cfg/zoo.cfg"
    node_cp "$cfg/zoo.cfg" "$n" "/opt/apache-zookeeper-${ZK_VERSION}-bin/conf/zoo.cfg"
    node_exec "$n" "echo $(node_id "$n") > /data/zookeeper/myid"
  done
fi

log "节点准备完成（profile=${PROFILE}）。"
log "下一步："
if [[ "$PROFILE" == "base" ]]; then
  echo "  bash scripts/01-init-hdfs.sh          # 格式化 NameNode"
  echo "  bash scripts/02-start-cluster.sh      # 启动 BASE 集群"
else
  echo "  bash scripts/06-init-ha.sh            # 初始化 ZooKeeper/JournalNode/HA 元数据"
  echo "  bash scripts/02-start-cluster.sh      # 启动 HA 集群"
fi