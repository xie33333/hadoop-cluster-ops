#!/usr/bin/env bash
# ============================================================
# 公共函数库：读取 hosts.env、提供节点运行时抽象（docker / ns）、模板渲染与守护进程工具。
#   NODE_RUNTIME=docker（默认）：使用 Docker 容器作为节点
#   NODE_RUNTIME=ns：受限沙箱后端（netns + chroot，不依赖 Docker 守护进程）
# ============================================================
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=/dev/null
source "$ROOT/config/hosts.env"

RUNTIME="${NODE_RUNTIME:-docker}"
DOCKER_BIN="${DOCKER_BIN:-docker}"
STATE_DIR="$ROOT/.state"
mkdir -p "$STATE_DIR"

log()  { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
warn() { printf '[%s] WARN: %s\n' "$(date '+%H:%M:%S')" "$*" >&2; }
die()  { printf '[%s] ERROR: %s\n' "$(date '+%H:%M:%S')" "$*" >&2; exit 1; }

node_container() { printf '%s-%s' "$CLUSTER_NAME" "$1"; }

node_ip() {
  local key var
  key="$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')"
  var="${key}_IP"
  [[ -n "${!var:-}" ]] || die "节点 $1 未在 config/hosts.env 中定义 ${var}"
  printf '%s' "${!var}"
}

node_id() {
  case "$1" in
    "$MASTER_HOST") echo 1 ;;
    "$WORKER1_HOST") echo 2 ;;
    "$WORKER2_HOST") echo 3 ;;
    *) die "未知节点：$1" ;;
  esac
}

if [[ "$RUNTIME" == "ns" ]]; then
  # shellcheck source=/dev/null
  source "$ROOT/scripts/lib/ns-runtime.sh"
elif [[ "$RUNTIME" != "docker" ]]; then
  die "NODE_RUNTIME 只能是 docker 或 ns，当前：$RUNTIME"
fi

# ---------------- 运行时检查与节点生命周期 ----------------
docker_require() {
  if [[ "$RUNTIME" == "ns" ]]; then
    ns_require
  else
    "$DOCKER_BIN" info >/dev/null 2>&1 || die "Docker 不可用，请确认 dockerd 已启动且当前用户有权限。"
  fi
}

runtime_ensure_network() {
  if [[ "$RUNTIME" == "ns" ]]; then
    ns_init_holder
    return 0
  fi
  if ! "$DOCKER_BIN" network inspect "$NETWORK_NAME" >/dev/null 2>&1; then
    log "创建桥接网络 ${NETWORK_NAME} (${SUBNET})"
    "$DOCKER_BIN" network create --driver bridge --subnet="$SUBNET" --gateway="$GATEWAY" "$NETWORK_NAME" >/dev/null
  else
    log "网络 ${NETWORK_NAME} 已存在"
  fi
}

container_running() {
  local node="$1"
  if [[ "$RUNTIME" == "ns" ]]; then
    ns_node_running "$node"
  else
    [[ "$("$DOCKER_BIN" inspect -f '{{.State.Running}}' "$(node_container "$node")" 2>/dev/null || true)" == "true" ]]
  fi
}

container_exists() {
  local node="$1"
  if [[ "$RUNTIME" == "ns" ]]; then
    [[ -d "$NS_HOME/nodes/$node/rootfs" ]]
  else
    "$DOCKER_BIN" inspect "$(node_container "$node")" >/dev/null 2>&1
  fi
}

runtime_ensure_node() {
  local node="$1" c ip
  c="$(node_container "$node")"; ip="$(node_ip "$node")"
  if [[ "$RUNTIME" == "ns" ]]; then
    ns_start_node "$node"
    return 0
  fi
  if container_exists "$node"; then
    if ! container_running "$node"; then
      log "启动已存在容器 $c"
      "$DOCKER_BIN" start "$c" >/dev/null
    else
      log "容器 $c 已运行，复用"
    fi
  else
    log "创建容器 $c ($node / $ip)"
    "$DOCKER_BIN" run -d \
      --name "$c" \
      --hostname "$node" \
      --network "$NETWORK_NAME" \
      --ip "$ip" \
      --add-host "${MASTER_HOST}:${MASTER_IP}" \
      --add-host "${WORKER1_HOST}:${WORKER1_IP}" \
      --add-host "${WORKER2_HOST}:${WORKER2_IP}" \
      --env TZ=Asia/Shanghai \
      "${IMAGE_NAME}:${IMAGE_TAG}" >/dev/null
  fi
}

runtime_remove_node() {
  local node="$1" c
  c="$(node_container "$node")"
  if [[ "$RUNTIME" == "ns" ]]; then
    ns_stop_node "$node"
    rm -rf "$NS_HOME/nodes/$node" "$NS_HOME/proc/$node" "$NS_HOME/pids/$node.pid"
  else
    if container_exists "$node"; then
      log "删除容器 $c"
      "$DOCKER_BIN" rm -f "$c" >/dev/null
    fi
  fi
}

runtime_cleanup_network() {
  if [[ "$RUNTIME" == "ns" ]]; then
    if [[ -f "$NS_HOLDER_PID_FILE" ]]; then
      local hpid; hpid="$(cat "$NS_HOLDER_PID_FILE")"
      kill "$hpid" 2>/dev/null || true
      rm -f "$NS_HOLDER_PID_FILE"
    fi
  else
    if "$DOCKER_BIN" network inspect "$NETWORK_NAME" >/dev/null 2>&1; then
      log "删除网络 $NETWORK_NAME"
      "$DOCKER_BIN" network rm "$NETWORK_NAME" >/dev/null
    fi
  fi
}

# 在指定节点中执行命令（登录 shell，自动加载 /etc/profile.d）
# 用法：node_exec master 'hdfs dfsadmin -report'
node_exec() {
  local node="$1"; shift
  if [[ "$RUNTIME" == "ns" ]]; then
    ns_node_exec "$node" "$*"
  else
    "$DOCKER_BIN" exec "$(node_container "$node")" bash -lc "$*"
  fi
}

# 复制本地文件到节点内路径
node_cp() {
  local src="$1" node="$2" dst="$3"
  if [[ "$RUNTIME" == "ns" ]]; then
    ns_node_cp "$src" "$node" "$dst"
  else
    "$DOCKER_BIN" cp "$src" "$(node_container "$node"):$dst"
  fi
}

# 将本地文件通过 stdin 写入节点内路径
node_put_file() {
  local src="$1" node="$2" dst="$3"
  if [[ "$RUNTIME" == "ns" ]]; then
    mkdir -p "$(dirname "$NS_HOME/nodes/$node/rootfs$dst")"
    rm -f "$NS_HOME/nodes/$node/rootfs$dst"
    cat "$src" > "$NS_HOME/nodes/$node/rootfs$dst"
  else
    "$DOCKER_BIN" exec -i "$(node_container "$node")" bash -c "cat > '$dst'" < "$src"
  fi
}

# 使用 sed 替换 {{VAR}} 占位符；模板中的 ${HADOOP_HOME} 等保持原样
render_template() {
  local src="$1" dst="$2" v
  mkdir -p "$(dirname "$dst")"
  cp "$src" "$dst"
  for v in CLUSTER_NAME NETWORK_NAME SUBNET GATEWAY MASTER_HOST MASTER_IP WORKER1_HOST WORKER1_IP \
           WORKER2_HOST WORKER2_IP IMAGE_NAME IMAGE_TAG HADOOP_VERSION ZK_VERSION \
           HADOOP_HOME JAVA_HOME ZK_HOME DATA_ROOT ZK_DATA_DIR NN_RPC_PORT NN_HTTP_PORT \
           RM_HTTP_PORT JHS_HTTP_PORT ZK_CLIENT_PORT JN_RPC_PORT; do
    sed -i "s|{{${v}}}|${!v}|g" "$dst"
  done
  if grep -q '{{[A-Z0-9_]*}}' "$dst"; then
    warn "模板 $src 中仍有未替换占位符：$(grep -o '{{[A-Z0-9_]*}}' "$dst" | sort -u | tr '\n' ' ')"
  fi
}

current_profile() {
  if [[ -f "$STATE_DIR/profile" ]]; then cat "$STATE_DIR/profile"; else echo ""; fi
}

wait_until() {
  local timeout="$1"; shift
  local desc="$1"; shift
  local waited=0
  until "$@" >/dev/null 2>&1; do
    if (( waited >= timeout )); then
      warn "等待超时（${timeout}s）：${desc}"
      return 1
    fi
    sleep 2
    waited=$((waited + 2))
  done
  log "已就绪：${desc}（${waited}s）"
}

# 在节点内扫描虚拟/真实 /proc/<pid>/cmdline 判断进程是否存活
# 说明：沙箱 NS 后端的 /proc 是快照目录，procps 的 pgrep 会检查 procfs 魔数而拒绝工作，
#       因此这里直接读取 /proc/*/cmdline，Docker 与 NS 两种后端均可用。
daemon_running() {
  local node="$1" pattern="$2"
  node_exec "$node" "for f in /proc/[0-9]*/cmdline; do [ -r \"\$f\" ] || continue; p=\$(basename \$(dirname \"\$f\")); kill -0 \"\$p\" 2>/dev/null || continue; c=\$(tr '\\0' ' ' < \"\$f\" 2>/dev/null) || continue; printf '%s\\n' \"\$c\" | grep -qE '$pattern' && exit 0; done; exit 1"
}

# 幂等启动 Hadoop 守护进程
# 说明：先按 /proc/*/cmdline 确认进程不存在，再清理可能残留的 pid 文件后启动；
#       启动脚本偶发返回非 0 时以进程是否真正拉起为准（30s 内轮询）。
start_hadoop_daemon() {
  local node="$1" module="$2" daemon="$3" pattern="$4"
  if daemon_running "$node" "$pattern"; then
    log "$node: $daemon 已在运行，跳过"
    return 0
  fi
  log "$node: 启动 $daemon"
  node_exec "$node" "rm -f /data/hadoop/run/*-${daemon}.pid 2>/dev/null || true"
  node_exec "$node" "$module --daemon start $daemon" || true
  if wait_until 40 "$node $daemon 进程就绪" daemon_running "$node" "$pattern"; then
    return 0
  fi
  warn "$node: $daemon 未在预期时间内启动"
  return 1
}

stop_hadoop_daemon() {
  local node="$1" module="$2" daemon="$3" pattern="$4"
  if daemon_running "$node" "$pattern"; then
    node_exec "$node" "$module --daemon stop $daemon"
  else
    log "$node: $daemon 未运行"
  fi
}

# ZooKeeper 启动（幂等）
# 说明：zkServer.sh start 在启动 1 秒后立刻用 ps 检查 PID，受限快照 /proc 下可能误报
#       FAILED TO START（进程实际已拉起），因此以 2181 端口的 ruok=imok 为最终判据。
zk_start() {
  local node="$1" i
  if node_exec "$node" 'echo ruok | nc -w 1 127.0.0.1 2181 2>/dev/null | grep -q imok' >/dev/null 2>&1; then
    log "$node: ZooKeeper 已在运行"
    return 0
  fi
  log "$node: 启动 ZooKeeper"
  node_exec "$node" 'export ZOO_LOG_DIR=/data/zookeeper/logs ZK_SERVER_HEAP=128 SERVER_JVMFLAGS="-Xms64m -Xmx128m -XX:+UseSerialGC"; /opt/zookeeper/bin/zkServer.sh start' || true
  for i in $(seq 1 30); do
    if node_exec "$node" 'echo ruok | nc -w 1 127.0.0.1 2181 2>/dev/null | grep -q imok' >/dev/null 2>&1; then
      log "$node: ZooKeeper 已就绪（${i}s）"
      return 0
    fi
    sleep 1
  done
  warn "$node: ZooKeeper 未就绪，检查 /data/zookeeper/logs"
  return 1
}

zk_stop() {
  local node="$1"
  node_exec "$node" 'export ZOO_LOG_DIR=/data/zookeeper/logs; /opt/zookeeper/bin/zkServer.sh stop' || true
}