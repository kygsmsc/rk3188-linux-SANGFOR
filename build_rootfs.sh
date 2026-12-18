#!/bin/bash
# =============================================================================
# build_rootfs.sh — rootfs.img 构建入口（在 CI 里由 build.yml 调用）
#
# 分层与原 common.sh 一致：
#   common.sh        下载/校验、建镜像、挂载、发货前审计
#   rootfs_inner.sh  chroot 内的全部配置
#   build_rootfs.sh  串起来，并负责装内核模块、写构建戳、卸载、fsck
#
# 用法（本地也能跑，只要 loop 挂载可用）：
#   ROOTFS_IMG=out/rootfs.img KERNEL_DIR=linux-6.12.117 ARCH=arm \
#   INSTALL_MESA=yes CPU_MAX_MHZ=1416 bash build_rootfs.sh
# =============================================================================
set -euo pipefail
cd "$(dirname "$0")"

# shellcheck source=rootfs/common.sh
. ./rootfs/common.sh

KERNEL_DIR="${KERNEL_DIR:-}"
ARCH="${ARCH:-arm}"
RUN_ID="${RUN_ID:-local}"
KERNEL_VER="${KERNEL_VER:-unknown}"
GOVERNOR="${GOVERNOR:-performance}"
HANTRO_MOD="${HANTRO_MOD:-no}"

log "开始构建 rootfs.img"
log "hostname=${TARGET_HOSTNAME} ubuntu=${UBUNTU_VERSION}/${UBUNTU_ARCH} mesa=${INSTALL_MESA} cpu_max=${CPU_MAX_MHZ:-full} governor=${GOVERNOR}"

fetch_base
mk_fs_img
mount_fs_img
trap 'umount_fs_img' EXIT INT TERM

# ---- 先确认 armhf 能真跑起来（binfmt/qemu 没生效就在这一步停住）----
$SUDO chroot "$MNT" /bin/true || die "armhf chroot 起不来（qemu-arm / binfmt 未生效）"
log "armhf chroot 可执行"

# ---- chroot 内配置 ----
$SUDO cp rootfs/rootfs_inner.sh "$MNT/tmp/rootfs_inner.sh"
$SUDO chmod +x "$MNT/tmp/rootfs_inner.sh"
$SUDO chroot "$MNT" /usr/bin/env \
    MIRROR="$MIRROR" MIRROR_FALLBACK="$MIRROR_FALLBACK" UBUNTU_CODENAME="$UBUNTU_CODENAME" \
    HOSTNAME_T="$TARGET_HOSTNAME" TIMEZONE="$TIMEZONE" ROOT_PASSWORD="$ROOT_PASSWORD" \
    INSTALL_MESA="$INSTALL_MESA" INSTALL_SSH="$INSTALL_SSH" CPU_MAX_MHZ="$CPU_MAX_MHZ" \
    GOVERNOR="$GOVERNOR" \
    /bin/bash /tmp/rootfs_inner.sh

# ---- 内核模块（必须在 chroot 退出后、卸载之前）----
if [ -n "$KERNEL_DIR" ] && [ -d "$KERNEL_DIR" ]; then
  log "装内核模块到 $MNT/lib/modules"
  ( cd "$KERNEL_DIR" && $SUDO make INSTALL_MOD_PATH="$MNT" ARCH="$ARCH" modules_install )
  ls "$MNT"/lib/modules/*/ >/dev/null 2>&1 || die "模块没装进 rootfs"
  # 硬解是 =m：模块必须在盘里，否则板上看不到 /dev/video*
  if [ "$HANTRO_MOD" = "yes" ]; then
    $SUDO find "$MNT/lib/modules" -name 'hantro-vpu.ko*' | grep -q . \
      || die "hantro-vpu.ko 没进 rootfs（hantro 开关开了但模块缺失）"
    log "hantro-vpu.ko 已进盘"
  fi
else
  log "⚠️ 未给 KERNEL_DIR，跳过 modules_install"
fi

# ---- 构建戳：刷完 cat /etc/rk3188-build 就知道是哪一次构建 ----
printf 'build: run=%s kernel=%s mesa=%s cpu_max=%s governor=%s arch=%s\n' \
  "$RUN_ID" "$KERNEL_VER" "$INSTALL_MESA" "${CPU_MAX_MHZ:-full}" "$GOVERNOR" "$ARCH" \
  | $SUDO tee "$MNT/etc/rk3188-build" >/dev/null
$SUDO chmod 644 "$MNT/etc/rk3188-build"

# 仿真器不能留在镜像里
$SUDO rm -f "$MNT/usr/bin/qemu-arm-static"

audit_rootfs
$SUDO sync
umount_fs_img
trap - EXIT INT TERM

log "e2fsck 只读校验"
$SUDO e2fsck -fn "$ROOTFS_IMG" | tail -3 || true
ls -l "$ROOTFS_IMG"
log "rootfs.img 完成"
