#!/bin/bash
# =============================================================================
# rootfs/common.sh — rootfs 构建公用层（环境变量、下载校验、镜像挂载、发货前审计）
# 由 build_rootfs.sh source，不单独执行。
# 结构沿用原 common.sh：MODE/镜像参数集中在这里，rootfs_inner.sh 只管 chroot 内的事。
# =============================================================================

ROOTFS_IMG="${ROOTFS_IMG:-out/rootfs.img}"
ROOTFS_SIZE="${ROOTFS_SIZE:-2G}"
ROOTFS_LABEL="${ROOTFS_LABEL:-rootfs}"
ROOTFS_DIR="${ROOTFS_DIR:-build_rootfs}"

UBUNTU_VERSION="${UBUNTU_VERSION:-22.04.5}"
UBUNTU_ARCH="${UBUNTU_ARCH:-armhf}"
MIRROR="${MIRROR:-http://repo.huaweicloud.com/ubuntu-ports}"
# 国内源在境外 runner 上偶发超时，失败自动退回官方源（见 fetch_base_base 的 fallback）
MIRROR_FALLBACK="${MIRROR_FALLBACK:-http://ports.ubuntu.com/ubuntu-ports}"

TARGET_HOSTNAME="${TARGET_HOSTNAME:-rk3188}"
TIMEZONE="${TIMEZONE:-Asia/Shanghai}"
ROOT_PASSWORD="${ROOT_PASSWORD:-root}"

# 三个开关由 build.yml 传进来，空值/ no 表示"这一段什么都不做"
CPU_MAX_MHZ="${CPU_MAX_MHZ:-}"
INSTALL_MESA="${INSTALL_MESA:-no}"
INSTALL_SSH="${INSTALL_SSH:-yes}"

CACHE_DIR="${CACHE_DIR:-$(pwd)/cache}"
SUDO="${SUDO:-sudo}"

case "$UBUNTU_VERSION" in
  20.04) UBUNTU_CODENAME="focal" ;;
  22.04) UBUNTU_CODENAME="jammy" ;;
  24.04) UBUNTU_CODENAME="noble" ;;
  *)     UBUNTU_CODENAME="jammy" ;;
esac
export UBUNTU_CODENAME

BASE_URL="${BASE_URL:-https://cdimage.ubuntu.com/ubuntu-base/releases/${UBUNTU_CODENAME}/release}"
BASE_TARBALL="ubuntu-base-${UBUNTU_VERSION}-base-${UBUNTU_ARCH}.tar.gz"

export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C

log()  { echo "==> $*"; }
die()  { echo "❌ $*" >&2; exit 1; }

# ---------------------------------------------------------------- 下载与校验
fetch_base() {
  mkdir -p "$CACHE_DIR"
  local url="${BASE_URL}/${BASE_TARBALL}"
  log "下载 ${BASE_TARBALL}"
  ( cd "$CACHE_DIR"
    # 缓存里的 tar 先验一遍完整性：截断的包解到一半才报错，最费时间
    if [ -f "$BASE_TARBALL" ] && ! tar -tzf "$BASE_TARBALL" >/dev/null 2>&1; then
      rm -f "$BASE_TARBALL"
    fi
    if [ ! -f "$BASE_TARBALL" ]; then
      wget -q -c --tries=5 --timeout=60 "$url" || die "下载失败：$url"
    fi
    # 官方 SHA256SUMS 校验；拿不到 SHA256SUMS 就跳过，不阻断
    if wget -q -O SHA256SUMS "${BASE_URL}/SHA256SUMS" 2>/dev/null && \
       grep -qF "$BASE_TARBALL" SHA256SUMS; then
      grep -F "$BASE_TARBALL" SHA256SUMS | sha256sum -c - || die "sha256 校验失败"
      log "sha256 校验通过"
    else
      log "⚠️ 没取到 SHA256SUMS，跳过校验"
    fi
  )
  [ -s "$CACHE_DIR/$BASE_TARBALL" ] || die "base tar 缺失：$CACHE_DIR/$BASE_TARBALL"
}

# ---------------------------------------------------------------- 仿真
# x86_64 runner 上 chroot 进 armhf 根文件系统，必须靠 qemu-arm-static 做指令翻译；
# runner 默认不带，缺了整个 chroot 一步都跑不动（报 Exec format error）。
setup_qemu() {
  if [ ! -x /usr/bin/qemu-arm-static ]; then
    log "安装 qemu-user-static"
    $SUDO apt-get update -qq >/dev/null 2>&1 || true
    $SUDO apt-get install -y -qq qemu-user-static >/dev/null 2>&1 || \
      die "qemu-user-static 装不上，armhf chroot 无法执行"
  fi
  $SUDO cp /usr/bin/qemu-arm-static "$MNT/usr/bin/" || die "拷贝 qemu-arm-static 失败"
  command -v update-binfmts >/dev/null 2>&1 && $SUDO update-binfmts --enable qemu-arm 2>/dev/null || true
  log "qemu-arm-static 就位"
}

# ---------------------------------------------------------------- 镜像
mk_fs_img() {
  log "创建 ${ROOTFS_SIZE} 的 ext4 镜像（label=${ROOTFS_LABEL}）"
  mkdir -p "$(dirname "$ROOTFS_IMG")"
  truncate -s "$ROOTFS_SIZE" "$ROOTFS_IMG"
  mkfs.ext4 -F -q -L "$ROOTFS_LABEL" "$ROOTFS_IMG"
}

mount_fs_img() {
  MNT="${MNT:-/mnt/rkrootfs}"
  $SUDO mkdir -p "$MNT"
  $SUDO mount -o loop "$ROOTFS_IMG" "$MNT" || die "loop 挂载失败"
  $SUDO tar --numeric-owner -xzf "$CACHE_DIR/$BASE_TARBALL" -C "$MNT"
  $SUDO chown root:root "$MNT"

  # 之前踩过：resolv.conf 是符号链接时 cp 会写到宿主机去
  $SUDO rm -f "$MNT/etc/resolv.conf"
  $SUDO cp /etc/resolv.conf "$MNT/etc/resolv.conf"

  setup_qemu
  $SUDO mount -t proc  proc  "$MNT/proc"
  $SUDO mount -t sysfs sysfs "$MNT/sys"
  $SUDO mount -o bind /dev  "$MNT/dev"
  $SUDO mount -o bind /dev/pts "$MNT/dev/pts"
  $SUDO mkdir -p "$MNT/tmp"
  $SUDO chmod 1777 "$MNT/tmp"
}

umount_fs_img() {
  local m
  for m in dev/pts dev sys proc; do
    $SUDO umount -lf "$MNT/$m" 2>/dev/null || true
  done
  $SUDO umount -lf "$MNT" 2>/dev/null || true
}

# ---------------------------------------------------------------- 发货前审计
audit_rootfs() {
  log "rootfs 发货前审计"
  local FAIL=0
  local suspect=(qemu-arm-static rootfs_inner.sh common.sh inner.sh)
  for s in "${suspect[@]}"; do
    [ -e "$MNT/$s" ] && { echo "❌ 残留脚本/仿真器：/$s"; FAIL=1; }
    [ -e "$MNT/root/$s" ] && { echo "❌ 残留脚本/仿真器：/root/$s"; FAIL=1; }
  done
  [ -e "$MNT/usr/bin/qemu-arm-static" ] && { echo "❌ 仿真器留在 /usr/bin"; FAIL=1; }
  # /root 只允许骨架文件
  local BAD
  BAD=$($SUDO find "$MNT/root" -mindepth 1 -maxdepth 1 \
        ! -name '.bashrc' ! -name '.profile' ! -name '.bash_logout' 2>/dev/null)
  [ -n "$BAD" ] && { echo "❌ /root 非标准："; echo "$BAD"; FAIL=1; }
  # 关键文件必须在
  for f in etc/fstab etc/hostname etc/systemd/system/rk3188-modorder.service \
           usr/local/sbin/zram-swap.sh usr/local/sbin/irq-affinity.sh \
           usr/local/sbin/cpu-governor.sh etc/sysctl.d/99-lowmem.conf; do
    [ -e "$MNT/$f" ] || { echo "❌ 缺 /$f"; FAIL=1; }
  done
  grep -q '^/dev/mmcblk1p1' "$MNT/etc/fstab" || { echo "❌ fstab 根分区不是 mmcblk1p1"; FAIL=1; }
  grep -q '^MALLOC_ARENA_MAX=' "$MNT/etc/environment" || { echo "❌ MALLOC_ARENA_MAX 没写进 /etc/environment"; FAIL=1; }
  [ "$FAIL" = 0 ] || die "审计未通过"
  log "审计通过（$(du -sh "$MNT" | cut -f1)）"
}
