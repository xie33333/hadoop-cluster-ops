#!/usr/bin/env bash
# ============================================================
# ns-runtime.sh
# 受限 Linux 沙箱的轻量节点后端：不使用 Docker 守护进程，而是用
#   - netns + veth + bridge 提供 3 个独立 IP 的 L2 网络
#   - uts/ipc + chroot 提供独立主机名与根文件系统
#   - 每节点虚拟 /proc（按 netns 归属收集进程快照，供 jps/pgrep/ps 使用）
# 在标准 Docker 主机上无需使用本文件；默认 NODE_RUNTIME=docker。
# ============================================================

NS_HOME="${NS_HOME:-/home/user/hadoop-ns}"
NS_TEMPLATE="${NS_TEMPLATE:-/home/user/hadoop-rootfs}"
NS_BRIDGE="${NS_BRIDGE:-br-hadoop}"
NS_HOLDER_PID_FILE="$NS_HOME/holder.pid"

ns_holder_pid() { cat "$NS_HOLDER_PID_FILE" 2>/dev/null || true; }

ns_require() {
  command -v unshare >/dev/null || die "缺少 unshare（util-linux）"
  command -v ip >/dev/null || die "缺少 iproute2"
  sudo -n true 2>/dev/null || die "NS 后端需要免密 sudo 以进入命名空间"
  [[ -x "$NS_TEMPLATE/bin/bash" ]] || die "缺少根文件系统模板 $NS_TEMPLATE，请先运行 bash scripts/tools/build_ns_rootfs.sh"
}

# 在 holder 的用户/挂载/网络命名空间内执行命令
ns_enter() {
  local hpid; hpid="$(ns_holder_pid)"
  [[ -n "$hpid" ]] || die "NS holder 未运行"
  sudo nsenter -t "$hpid" -U -r -m -n -- "$@"
}

# 启动 holder（幂等）：用户命名空间提供 CAP_NET_ADMIN，网络/挂载命名空间相互隔离
ns_init_holder() {
  ns_require
  mkdir -p "$NS_HOME"/{pids,logs,proc,nodes}
  local hpid; hpid="$(ns_holder_pid)"
  if [[ -n "$hpid" ]] && kill -0 "$hpid" 2>/dev/null; then
    :
  else
    log "启动 NS holder（unshare -Urn -m）..."
    nohup unshare -Urn -m --propagation private --fork sleep infinity >"$NS_HOME/holder.log" 2>&1 &
    echo $! > "$NS_HOLDER_PID_FILE"
    sleep 1
    hpid="$(ns_holder_pid)"
    kill -0 "$hpid" 2>/dev/null || die "NS holder 启动失败：$(cat "$NS_HOME/holder.log" 2>/dev/null)"
  fi

  # holder 的 /run 改为私有 tmpfs（只初始化一次），便于 ip netns 写 /run/netns
  ns_enter sh -c '
    if [ ! -f /run/.ns_holder_ready ]; then
      mount -t tmpfs tmpfs /run
      mkdir -p /run/netns
      touch /run/.ns_holder_ready
    fi
    if ! ip link show '"$NS_BRIDGE"' >/dev/null 2>&1; then
      ip link add '"$NS_BRIDGE"' type bridge
      ip addr add '"$GATEWAY"'/24 dev '"$NS_BRIDGE"'
      ip link set '"$NS_BRIDGE"' up
    fi
  '

  # 每节点 /proc 快照同步守护进程（幂等）
  if ! ns_enter pgrep -f '[n]s_proc_sync.sh' >/dev/null 2>&1; then
    log "启动虚拟 /proc 同步进程..."
    ns_enter sh -c "nohup bash '$ROOT/scripts/tools/ns_proc_sync.sh' '$NS_HOME' '$MASTER_HOST' '$WORKER1_HOST' '$WORKER2_HOST' > '$NS_HOME/proc-sync.log' 2>&1 &"
  fi
}

# 准备节点 rootfs 副本与 hosts/hostname
# 优化：只读的 /opt、/usr、/lib 等使用硬链接（cp -al）零拷贝共享；所有运行期可写目录
#       （/data /root /tmp /run /var/log /var/tmp）均删除后独立重建，避免跨节点串写。
ns_prepare_node_rootfs() {
  local node="$1" dir="$NS_HOME/nodes/$node" rootfs="$NS_HOME/nodes/$node/rootfs"
  if [[ ! -d "$rootfs" ]]; then
    log "$node: 基于模板创建 rootfs（硬链接只读层 + 独立可写目录）..."
    mkdir -p "$dir"
    cp -al "$NS_TEMPLATE" "$rootfs"
    rm -rf "$rootfs/data" "$rootfs/root" "$rootfs/tmp" "$rootfs/run" "$rootfs/var/log" "$rootfs/var/tmp"
    mkdir -p "$rootfs/data" "$rootfs/root/.ssh" "$rootfs/tmp" "$rootfs/run" "$rootfs/var/log" "$rootfs/var/tmp"
    chmod 700 "$rootfs/root" "$rootfs/root/.ssh"
    chmod 1777 "$rootfs/tmp" "$rootfs/var/tmp"
  fi
  # 设备节点改为占位普通文件，由 ns_enter 在 holder 内 bind 真实设备
  mkdir -p "$rootfs/dev/pts" "$rootfs/dev/shm" "$rootfs/proc" "$rootfs/sys" "$rootfs/run" "$rootfs/root/.ssh" "$rootfs/tmp"
  local ip; ip="$(node_ip "$node")"
  rm -f "$rootfs/etc/hosts" "$rootfs/etc/hostname" "$rootfs/etc/resolv.conf" "$rootfs/etc/profile.d/prompt.sh"
  {
    echo "127.0.0.1 localhost"
    echo "::1 localhost ip6-localhost ip6-loopback"
    echo "ff02::1 ip6-allnodes"
    echo "ff02::2 ip6-allrouters"
    for n in $NODES; do printf '%s %s\n' "$(node_ip "$n")" "$n"; done
  } > "$rootfs/etc/hosts"
  echo "$node" > "$rootfs/etc/hostname"
  cp -L /etc/resolv.conf "$rootfs/etc/resolv.conf" 2>/dev/null || true
  printf 'export PS1="[\\u@\\h \\W]# "\n' > "$rootfs/etc/profile.d/prompt.sh"
  rm -f "$rootfs/var/lib/chrony/chrony.drift" 2>/dev/null || true
}

# 节点 netns 与 veth 创建（幂等）
ns_ensure_netns() {
  local node="$1" ip="$2" rootfs="$NS_HOME/nodes/$node/rootfs"
  ns_enter sh -c '
    node="$1"; ip="$2"; rootfs="$3"
    if ! ip netns list | awk "{print \$1}" | grep -qx "$node"; then
      ip netns add "$node"
      ip link add "veth-$node" type veth peer name eth0
      ip link set "veth-$node" master '"$NS_BRIDGE"'
      ip link set "veth-$node" up
      ip link set eth0 netns "$node"
      ip netns exec "$node" sh -c "ip link set lo up; ip addr add $ip/24 dev eth0; ip link set eth0 up"
    fi
    # 设备文件绑定
    mkdir -p "$rootfs/dev/pts" "$rootfs/dev/shm" "$rootfs/proc"
    for d in null zero full random urandom tty ptmx; do
      touch "$rootfs/dev/$d"
      mountpoint -q "$rootfs/dev/$d" || mount --bind "/dev/$d" "$rootfs/dev/$d" || true
    done
    touch "$rootfs/dev/console"
    mountpoint -q "$rootfs/dev/console" || mount --bind /dev/null "$rootfs/dev/console" || true
    mountpoint -q "$rootfs/dev/pts" || mount --bind /dev/pts "$rootfs/dev/pts" || true
    # 虚拟 /proc 绑定挂载（已绑定则跳过）
    mountpoint -q "$rootfs/proc" || mount --bind "'"$NS_HOME"'/proc/$node" "$rootfs/proc" || true
  ' sh "$node" "$ip" "$rootfs"
}

ns_node_running() {
  local pidf="$NS_HOME/pids/$1.pid" pid
  [[ -f "$pidf" ]] || return 1
  pid="$(cat "$pidf" 2>/dev/null || true)"
  [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null
}

ns_start_node() {
  local node="$1" ip rootfs
  ip="$(node_ip "$node")"
  rootfs="$NS_HOME/nodes/$node/rootfs"
  ns_init_holder
  ns_prepare_node_rootfs "$node"
  mkdir -p "$NS_HOME/proc/$node"
  ns_ensure_netns "$node" "$ip"
  if ns_node_running "$node"; then
    log "$node: NS 节点已运行，复用"
    return 0
  fi
  log "$node: 启动 NS 节点（chroot + uts/ipc/net 命名空间）..."
  ns_enter sh -c '
    node="$1"; rootfs="$2"; pidf="$3"; logf="$4"
    nohup ip netns exec "$node" unshare --uts --ipc --fork sh -c "hostname $node; exec chroot $rootfs /usr/local/bin/node-init.sh" >"$logf" 2>&1 &
    echo $! > "$pidf"
  ' sh "$node" "$rootfs" "$NS_HOME/pids/$node.pid" "$NS_HOME/logs/$node.log"
  sleep 1
  ns_node_running "$node" || die "$node: NS 节点启动失败：$(cat "$NS_HOME/logs/$node.log" 2>/dev/null)"
}

ns_stop_node() {
  local node="$1" pidf="$NS_HOME/pids/$node.pid"
  ns_init_holder
  ns_enter sh -c '
    node="$1"; pidf="$2"
    if [ -e "/run/netns/$node" ]; then
      inode=$(stat -L -c %i "/run/netns/$node")
      for p in /proc/[0-9]*; do
        [ "$(stat -L -c %i "$p/ns/net" 2>/dev/null)" = "$inode" ] || continue
        pid=${p#/proc/}
        [ "$pid" = "$$" ] && continue
        kill -9 "$pid" 2>/dev/null || true
      done
      ip netns del "$node" 2>/dev/null || true
    fi
    rm -f "$pidf"
  ' sh "$node" "$pidf"
}

ns_node_exec() {
  local node="$1"; shift
  local cmd="$*"
  local rootfs="$NS_HOME/nodes/$node/rootfs"
  [[ -d "$rootfs" ]] || die "节点 $node 的 rootfs 不存在"
  ns_enter ip netns exec "$node" unshare --uts --ipc -- sh -c \
    'export LANG=C.UTF-8 LC_ALL=C.UTF-8; hostname "$1"; exec chroot "$2" /bin/bash -lc "$3"' sh "$node" "$rootfs" "$cmd"
}

ns_node_cp() {
  local src="$1" node="$2" dst="$3"
  local rootfs="$NS_HOME/nodes/$node/rootfs"
  mkdir -p "$(dirname "$rootfs$dst")"
  # 先删再复制，避免 cp 原地截断硬链接共享的只读模板文件
  rm -rf "$rootfs$dst"
  cp -a "$src" "$rootfs$dst"
}