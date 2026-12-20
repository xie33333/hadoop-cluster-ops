#!/usr/bin/env bash
# ============================================================
# build_ns_rootfs.sh（可选，仅用于无法运行 Docker 守护进程的受限沙箱）
# 目的：用 debootstrap 构建 NODE_RUNTIME=ns 后端使用的节点根文件系统模板：
#       Ubuntu 22.04 + OpenJDK 11 + sshd + chrony + iproute2 + Hadoop 3.3.6 + ZooKeeper 3.7.2
# 说明：普通 Docker 主机无需本脚本，直接 bash docker/build.sh 即可。
# 依赖：sudo、debootstrap、gcc、curl；约 2.5 GB 磁盘。
# ============================================================
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=/dev/null
source "$ROOT/config/hosts.env"

TARGET="${NS_TEMPLATE:-/home/user/hadoop-rootfs}"
SUITE=jammy
MIRROR="${UBUNTU_MIRROR:-https://mirrors.tuna.tsinghua.edu.cn/ubuntu/}"
HADOOP_TGZ="$ROOT/build/hadoop-${HADOOP_VERSION}.tar.gz"
ZK_TGZ="$ROOT/build/apache-zookeeper-${ZK_VERSION}-bin.tar.gz"

for f in "$HADOOP_TGZ" "$ZK_TGZ"; do
  [[ -f "$f" ]] || { echo "缺少 $f，请先运行 bash docker/build.sh（或先同目录下载安装包）再中断" >&2; exit 1; }
done
command -v debootstrap >/dev/null || { echo "缺少 debootstrap：sudo apt-get install -y debootstrap" >&2; exit 1; }

echo "[ns-rootfs] 1/8 准备目录与设备绑定（沙箱禁止 mknod，改用 bind mount 真实设备）"
sudo rm -rf "$TARGET"
mkdir -p "$TARGET"/{dev/pts,dev/shm,proc,sys,run,root/.ssh,tmp,var/log,var/tmp,opt}
chmod 700 "$TARGET/root"
for d in null zero full random urandom tty ptmx; do
  touch "$TARGET/dev/$d"
  sudo mount --bind "/dev/$d" "$TARGET/dev/$d"
done
touch "$TARGET/dev/console"
sudo mount --bind /dev/null "$TARGET/dev/console"
sudo mount --bind /dev/pts "$TARGET/dev/pts" 2>/dev/null || true

cleanup() {
  for d in null zero full random urandom tty ptmx console; do sudo umount "$TARGET/dev/$d" 2>/dev/null || true; done
  sudo umount "$TARGET/dev/pts" 2>/dev/null || true
  if [[ -f /tmp/debootstrap-functions.ns.bak ]]; then
    sudo cp /tmp/debootstrap-functions.ns.bak /usr/share/debootstrap/functions
    sudo rm -f /tmp/debootstrap-functions.ns.bak
  fi
}
trap cleanup EXIT

echo "[ns-rootfs] 2/8 debootstrap ${SUITE}（main/restricted/universe/multiverse）..."
sudo cp /usr/share/debootstrap/functions /tmp/debootstrap-functions.ns.bak
# 沙箱不允许 mknod，仅绕过 debootstrap 的 /dev/null 探针；设备由上面的 bind mount 提供
sudo python3 - <<'PY'
p = '/usr/share/debootstrap/functions'
s = open(p).read().replace('mknod "$1/test-dev-null" c 1 3 || return 1', ': # sandbox patch')
open(p, 'w').write(s)
PY
sudo debootstrap --variant=minbase --arch=amd64 \
  --components=main,restricted,universe,multiverse \
  --include=openjdk-11-jdk-headless,openssh-server,openssh-client,chrony,netcat-openbsd,curl,ca-certificates,procps,psmisc,iproute2,iputils-ping,dnsutils,vim-tiny,less,tar,gzip,rsync,python3 \
  "$SUITE" "$TARGET" "$MIRROR"
sudo cp /tmp/debootstrap-functions.ns.bak /usr/share/debootstrap/functions
sudo rm -f /tmp/debootstrap-functions.ns.bak

echo "[ns-rootfs] 3/8 处理无 procfs 时的包配置：ca-certificates-java 与 Java 库路径"
# 说明：debootstrap 的 chroot 无法挂载 /proc，openjdk postinst 的 keytool 会失败。
#       用 mountpoint 临时 shim 让 postinst 通过，再补 ld.so.conf 使 java 不依赖 RUNPATH。
sudo chown -R user:user "$TARGET"
MP=/usr/bin/mountpoint
sudo cp -a "$TARGET$MP" "$TARGET${MP}.real"
printf '#!/bin/sh\nexit 0\n' | sudo tee "$TARGET$MP" >/dev/null
sudo chmod +x "$TARGET$MP"
sudo chroot "$TARGET" /bin/bash -lc 'export DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8 LD_LIBRARY_PATH=/usr/lib/jvm/java-11-openjdk-amd64/lib/jli:/usr/lib/jvm/java-11-openjdk-amd64/lib; dpkg --configure -a' || true
sudo mv -f "$TARGET${MP}.real" "$TARGET$MP"
printf '/usr/lib/jvm/java-11-openjdk-amd64/lib/jli\n/usr/lib/jvm/java-11-openjdk-amd64/lib\n' | sudo tee "$TARGET/etc/ld.so.conf.d/java.conf" >/dev/null
sudo chroot "$TARGET" /sbin/ldconfig
sudo chown -R user:user "$TARGET"

echo "[ns-rootfs] 4/8 解压 Hadoop 与 ZooKeeper 到 /opt"
tar -xzf "$HADOOP_TGZ" -C "$TARGET/opt"
tar -xzf "$ZK_TGZ" -C "$TARGET/opt"
ln -sfn "/opt/hadoop-${HADOOP_VERSION}" "$TARGET/opt/hadoop"
ln -sfn "/opt/apache-zookeeper-${ZK_VERSION}-bin" "$TARGET/opt/zookeeper"

echo "[ns-rootfs] 5/8 SSH 配置与主机密钥"
cp "$ROOT/config/ssh/sshd_config" "$TARGET/etc/ssh/sshd_config"
# 沙箱 userns 只映射 uid/gid 0，将 sshd 特权分离用户改为 0/0（仅 NS 后端模板需要）
sed -i.bak -E 's/^sshd:x:[0-9]+:[0-9]+:/sshd:x:0:0:/' "$TARGET/etc/passwd" && rm -f "$TARGET/etc/passwd.bak"
ssh-keygen -A -f "$TARGET" >/dev/null 2>&1 || true
echo 'LANG=C.UTF-8' > "$TARGET/etc/default/locale"

echo "[ns-rootfs] 6/8 setgroups/initgroups EPERM 放行 shim（userns setgroups=deny）"
SHIM_DIR="$ROOT/build/shim"
mkdir -p "$SHIM_DIR"
cat > "$SHIM_DIR/allow_setgroups.c" <<'EOF'
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <grp.h>
#include <stddef.h>
typedef int (*setgroups_fn)(size_t, const gid_t *);
typedef int (*initgroups_fn)(const char *, gid_t);
int setgroups(size_t size, const gid_t *list) {
    static setgroups_fn real = NULL;
    if (!real) real = (setgroups_fn)dlsym(RTLD_NEXT, "setgroups");
    int r = real(size, list);
    if (r == -1 && errno == EPERM) return 0;
    return r;
}
int initgroups(const char *user, gid_t group) {
    static initgroups_fn real = NULL;
    if (!real) real = (initgroups_fn)dlsym(RTLD_NEXT, "initgroups");
    int r = real(user, group);
    if (r == -1 && errno == EPERM) return 0;
    return r;
}
EOF
gcc -shared -fPIC -O2 -o "$SHIM_DIR/liballow_setgroups.so" "$SHIM_DIR/allow_setgroups.c" -ldl
install -D -m 755 "$SHIM_DIR/liballow_setgroups.so" "$TARGET/usr/local/lib/liballow_setgroups.so"
if [[ ! -e "$TARGET/usr/sbin/sshd.real" ]]; then mv "$TARGET/usr/sbin/sshd" "$TARGET/usr/sbin/sshd.real"; fi
cat > "$TARGET/usr/sbin/sshd" <<'EOF'
#!/bin/sh
# 受限沙箱包装：放行 userns 下 setgroups/initgroups 的 EPERM
export LD_PRELOAD=/usr/local/lib/liballow_setgroups.so
exec /usr/sbin/sshd.real "$@"
EOF
chmod 755 "$TARGET/usr/sbin/sshd"

echo "[ns-rootfs] 7/8 节点初始化脚本与 ps 兼容包装（节点 /proc 为快照目录）"
cat > "$TARGET/usr/local/bin/node-init.sh" <<'EOF'
#!/bin/bash
# NS 节点 PID 1：准备运行时目录并启动 sshd，随后常驻。
export PATH=/opt/hadoop/bin:/opt/hadoop/sbin:/opt/zookeeper/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export LANG=C.UTF-8 LC_ALL=C.UTF-8
mkdir -p /run/sshd /run/chrony /var/log/chrony /var/run/sshd
chmod 0755 /run/sshd
/usr/sbin/sshd
exec /bin/sleep infinity
EOF
chmod 755 "$TARGET/usr/local/bin/node-init.sh"
cat > "$TARGET/usr/local/bin/ps" <<'EOF'
#!/bin/bash
# Hadoop/ZooKeeper 启动脚本只使用 `ps -p <pid>` 判断进程存活；节点 /proc 为快照目录，
# procps 的 ps 会校验 procfs 魔数而拒绝工作，因此提供轻量替代。
cmdline_of() { tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null | sed 's/[[:space:]]*$//'; }
if [ "$1" = "-p" ]; then
  pid="${2:-}"; pid="${pid//[^0-9]/}"
  if [ -n "$pid" ] && [ -d "/proc/$pid" ]; then
    c="$(cmdline_of "$pid")"; [ -n "$c" ] || c="[$(cat "/proc/$pid/comm" 2>/dev/null || echo unknown)]"
    echo "  PID TTY          TIME CMD"
    printf '%5s ?        00:00:00 %s\n' "$pid" "$c"
    exit 0
  fi
  exit 1
fi
echo "  PID TTY          TIME CMD"
for d in /proc/[0-9]*; do
  [ -d "$d" ] || continue
  pid="${d##*/}"; c="$(cmdline_of "$pid")"; [ -n "$c" ] || c="[$(cat "/proc/$pid/comm" 2>/dev/null || echo unknown)]"
  printf '%5s ?        00:00:00 %s\n' "$pid" "$c"
done
EOF
chmod 755 "$TARGET/usr/local/bin/ps"

echo "[ns-rootfs] 8/8 清理设备绑定与权限修正"
cleanup
trap - EXIT
sudo chown -R user:user "$TARGET"
du -sh "$TARGET"
echo "[ns-rootfs] 完成：$TARGET"