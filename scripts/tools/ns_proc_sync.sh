#!/usr/bin/env bash
# 在 NS holder 内运行：按 netns inode 收集各节点进程，写入该节点的虚拟 /proc 目录。
# 说明：沙箱禁止挂载真实 procfs 到用户命名空间，因此用快照文件（cmdline/stat/status/comm）
#       让 jps、pgrep、ps 等工具只看到本节点进程；不影响真实进程隔离（net/uts/ipc/chroot）。
set -u
NS_HOME="$1"; shift
NODES="$*"

mkdir -p "$NS_HOME/proc"

sync_one() {
  local node="$1" dir="$NS_HOME/proc/$1" inode p pid f
  mkdir -p "$dir"
  [[ -e "/run/netns/$node" ]] || return 0
  inode="$(stat -L -c %i "/run/netns/$node" 2>/dev/null || true)"
  [[ -n "$inode" ]] || return 0

  # 记录当前存活 PID
  local -A seen=()
  for p in /proc/[0-9]*; do
    pid="${p#/proc/}"
    [[ "$(stat -L -c %i "$p/ns/net" 2>/dev/null || true)" == "$inode" ]] || continue
    seen[$pid]=1
    mkdir -p "$dir/$pid"
    for f in cmdline stat status comm; do
      cp "$p/$f" "$dir/$pid/$f" 2>/dev/null || true
    done
  done

  # 清理已退出 PID
  for p in "$dir"/[0-9]*; do
    [[ -d "$p" ]] || continue
    pid="${p##*/}"
    [[ -n "${seen[$pid]:-}" ]] || rm -rf "$p"
  done

  # 常用全局文件快照
  for f in meminfo cpuinfo uptime loadavg stat version filesystems cgroup; do
    cp "/proc/$f" "$dir/$f" 2>/dev/null || true
  done
  mkdir -p "$dir/self"
  for f in cgroup mountinfo status cmdline; do
    cp "/proc/self/$f" "$dir/self/$f" 2>/dev/null || true
  done
}

while true; do
  for n in $NODES; do sync_one "$n"; done
  sleep 0.4
done