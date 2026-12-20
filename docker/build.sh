#!/usr/bin/env bash
# 构建实验节点镜像（宿主机需预下载 Hadoop / ZooKeeper 压缩包到 build/）
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/config/hosts.env"

DOCKER_BIN="${DOCKER_BIN:-docker}"
HADOOP_TGZ="$ROOT/build/hadoop-${HADOOP_VERSION}.tar.gz"
ZK_TGZ="$ROOT/build/apache-zookeeper-${ZK_VERSION}-bin.tar.gz"

if [[ ! -f "$HADOOP_TGZ" ]]; then
  echo "[build] 未找到 $HADOOP_TGZ，尝试从 $HADOOP_MIRROR 下载..."
  mkdir -p "$ROOT/build"
  curl -fL --retry 3 -o "$HADOOP_TGZ" \
    "${HADOOP_MIRROR}/hadoop-${HADOOP_VERSION}/hadoop-${HADOOP_VERSION}.tar.gz"
fi
if [[ ! -f "$ZK_TGZ" ]]; then
  echo "[build] 未找到 $ZK_TGZ，尝试从 $HADOOP_MIRROR 下载..."
  mkdir -p "$ROOT/build"
  curl -fL --retry 3 -o "$ZK_TGZ" \
    "${HADOOP_MIRROR}/zookeeper/zookeeper-${ZK_VERSION}/apache-zookeeper-${ZK_VERSION}-bin.tar.gz"
fi

if [[ -f "$ROOT/docker/CHECKSUMS.sha512" ]]; then
  echo "[build] 校验安装包完整性..."
  (cd "$ROOT" && sha512sum -c docker/CHECKSUMS.sha512)
fi

echo "[build] 构建镜像 ${IMAGE_NAME}:${IMAGE_TAG} ..."
"$DOCKER_BIN" build \
  --network=host \
  -f "$ROOT/docker/Containerfile" \
  --build-arg "HADOOP_VERSION=${HADOOP_VERSION}" \
  --build-arg "ZK_VERSION=${ZK_VERSION}" \
  -t "${IMAGE_NAME}:${IMAGE_TAG}" \
  "$ROOT"
echo "[build] 完成：${IMAGE_NAME}:${IMAGE_TAG}"