#!/bin/bash
# lib/rootfs_inner.sh — chroot 内配置（三发行版兼容）
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C LANG=C
export SYSTEMD_OFFLINE=1

DISTRO="${DISTRO:-ubuntu}"

echo "==> [${MODE} / ${DISTRO}] 挂载 tmpfs"
mount -t tmpfs tmpfs /tmp 2>/dev/null || true
mkdir -p /var/cache/apt/archives
mount -t tmpfs tmpfs /var/cache/apt/archives 2>/dev/null || true

cat > /etc/apt/apt.conf.d/99minimize << 'APTCONF'
APT::Install-Recommends "false";
APT::Install-Suggests "false";
DPkg::Options:: "--path-exclude=/usr/share/doc/*";
DPkg::Options:: "--path-exclude=/usr/share/man/*";
DPkg::Options:: "--path-exclude=/usr/share/info/*";
DPkg::Options:: "--path-exclude=/usr/share/lintian/*";
DPkg::Options:: "--path-exclude=/usr/share/groff/*";
APTCONF

cat > /etc/apt/apt.conf.d/99locale-keep << 'LOCCONF'
DPkg::Options:: "--path-exclude=/usr/share/locale/*";
DPkg::Options:: "--path-include=/usr/share/locale/en/*";
DPkg::Options:: "--path-include=/usr/share/locale/zh_CN/*";
LOCCONF

cat > /etc/apt/apt.conf.d/99-no-translations << 'APTCONF'
Acquire::IndexTargets::deb::DEP-11::DefaultEnabled "false";
Acquire::IndexTargets::deb::DEP-11-icons::DefaultEnabled "false";
Acquire::IndexTargets::deb::DEP-11-icons-small::DefaultEnabled "false";
Acquire::IndexTargets::deb::DEP-11-icons-large::DefaultEnabled "false";
Acquire::Languages "none";
APTCONF

CODENAME="${UBUNTU_CODENAME:-jammy}"
echo "==> 发行版: $DISTRO  代号: $CODENAME"

case "${DISTRO}" in
  debian)
    cat > /etc/apt/sources.list << SOURCES
deb http://deb.debian.org/debian ${CODENAME} main
deb http://deb.debian.org/debian ${CODENAME}-updates main
deb http://deb.debian.org/debian-security ${CODENAME}-security main
SOURCES
    ;;
  armbian)
    cat > /etc/apt/sources.list << SOURCES
deb http://deb.debian.org/debian ${CODENAME} main contrib non-free non-free-firmware
deb http://deb.debian.org/debian ${CODENAME}-updates main contrib non-free non-free-firmware
deb http://deb.debian.org/debian-security ${CODENAME}-security main contrib non-free non-free-firmware
SOURCES
    rm -f /etc/apt/sources.list.d/armbian*.list 2>/dev/null || true
    ;;
  ubuntu|*)
    if [ "$CODENAME" = "noble" ]; then
        mkdir -p /etc/apt/sources.list.d
        cat > /etc/apt/sources.list.d/ubuntu.sources << SOURCES
Types: deb
URIs: ${MIRROR}
Suites: ${CODENAME} ${CODENAME}-updates ${CODENAME}-backports
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg

Types: deb
URIs: ${MIRROR}
Suites: ${CODENAME}-security
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
SOURCES
        : > /etc/apt/sources.list
    else
        cat > /etc/apt/sources.list << SOURCES
deb ${MIRROR} ${CODENAME} main restricted universe multiverse
deb ${MIRROR} ${CODENAME}-updates main restricted universe multiverse
deb ${MIRROR} ${CODENAME}-security main restricted universe multiverse
deb ${MIRROR} ${CODENAME}-backports main restricted universe multiverse
SOURCES
    fi
    ;;
esac

if [ "${DISTRO}" = "debian" ]; then
  if ! dpkg -l debian-archive-keyring >/dev/null 2>&1; then
    apt-get install -y -qq debian-archive-keyring 2>/dev/null || true
  fi
fi

apt-get update -qq
apt-get -f install -y -qq 2>&1 || true

# ---- 补 kmod（实测）----
# 原值（保留备查）：
# PKGS="systemd systemd-sysv dbus udev \
#   ifupdown isc-dhcp-client iproute2 iputils-ping iputils-arping procps \
#   openssh-server ssh sudo e2fsprogs ca-certificates \
#   vim-tiny less wget curl cron locales tzdata \
#   file network-manager wpasupplicant iw rfkill iptables systemd-timesyncd"
# 为什么补：缺 kmod 时 /bin/kmod、/sbin/modprobe 都不存在，导致
#   kmod-static-nodes.service 报 "Failed at step EXEC spawning /bin/kmod"，
#   modprobe@configfs/drm/fuse/efi_pstore 全部 "Executable /sbin/modprobe missing, skipping"，
#   文末的 depmod -a 也无法执行（内核模块依赖表建不出来）。
PKGS="systemd systemd-sysv dbus udev kmod python3 \
  ifupdown isc-dhcp-client iproute2 iputils-ping iputils-arping procps \
  openssh-server ssh sudo e2fsprogs ca-certificates \
  vim-tiny less wget curl cron locales tzdata \
  file network-manager wpasupplicant iw rfkill iptables systemd-timesyncd \
  ethtool net-tools"

#补 ethtool 与 net-tools。
#   起因：装 CWNAS 后"网卡信息无法获取"。CWNAS 读网卡速率/双工/链路
#   状态走的是 ethtool 和 ifconfig，而 Ubuntu Base 本身不带这两个包，
#   PKGS 里也没列 —— 等于镜像里根本没有。
#   体积代价：ethtool 约 200KB（含 libmnl），net-tools 约 900KB，
#   相对 3.7GB 的 eMMC 可忽略，但对"能不能把网卡信息显示出来"是决定性的。
#   这属于"瘦身过度导致功能缺失"，与"保障现有功能"的前提冲突，必须补回。

# python3：与网口无关。
#   网口完全由 DTB + realtek.c 完成，rootfs 里没有 mdio-scan、也不写任何 PHY 寄存器，
#   所以 python3 不是网口依赖。保留它只有一个原因：CWNAS 这类 NAS 面板的脚本要 python3。
#   要瘦身可以直接从 PKGS 里删 python3，网口不受影响。

#不再装 rsyslog 与 bash-completion。
#   rsyslog：与 journald 功能完全重复，常驻约 10MB RSS，还额外往 eMMC 双写一份。
#     需要 syslog 协议时再 `apt install rsyslog`，或用 `journalctl -f` 替代。
#   bash-completion：无人值守设备用不上，纯占磁盘。
# 原值（保留备查）：[ "${DISTRO}" = "ubuntu" ] && PKGS="$PKGS rsyslog bash-completion"

apt-get install -y -qq --no-install-recommends $PKGS

if [ -x /usr/sbin/iptables-legacy ]; then
    update-alternatives --set iptables /usr/sbin/iptables-legacy 2>/dev/null || true
    update-alternatives --set ip6tables /usr/sbin/ip6tables-legacy 2>/dev/null || true
fi

#补 alsa-utils（aplay / amixer / speaker-test）。
#   起因：刷完包后 aplay 不存在，音频验收做不了（是手工装的，
#   重刷就没了）。alsa-utils 体积约 600KB，却决定"能不能验证声音"。
apt-get install -y -qq --no-install-recommends \
  util-linux usbutils dosfstools ntfs-3g exfat-fuse eject i2c-tools gpiod \
  alsa-utils

# ============================================================
# Mali-400 的用户态（可选：build.yml 里的 mali400 勾选，默认开）
# ------------------------------------------------------------
# 内核 lima 只提供 /dev/dri/renderD128，真正画图还得靠 Mesa 的 lima 驱动。
# Ubuntu/Debian 的 armhf libgl1-mesa-dri 里已经带着 lima_dri.so
# （它是合并库 armada-drm_dri.so 的硬链接，入口符号
#  __driDriverGetExtensions_lima），所以不需要自己编 Mesa，装包即可。
# 配套还要三个前端：
#   libegl1 + libegl-mesa0  EGL 加载器与实现（kmscube / 任何 GL 程序都走它）
#   libgles2                GLESv2 的 glvnd 分派
#   libgbm1                 直接分配 DRM buffer（kmscube 的显示后端）
# 五个包合计约 25MB，全落在 eMMC 上；勾选关掉时这里一行都不执行。
# ============================================================
# 兼容三种写法（yes/true/1）：上层是哪种布尔风格都不会静默跳过。
MESA_ON=no
case "${INSTALL_MESA:-no}" in
  yes|YES|true|TRUE|1) MESA_ON=yes ;;
esac
if [ "${MESA_ON}" = "yes" ]; then
    # kmscube 一并装：它是"lima 真能出图"的唯一现场验证手段
    # （kmscube -D /dev/dri/card1 直接走 KMS + GLES）。
    # 装进镜像的目的不是省事，而是让板上验证不再需要 apt：
    # 实测在板上 apt-get update 走到 Reading package lists 43% 会卡死，
    # 一次被 30s 看门狗复位、一次整机硬停，现场无法定位。
    apt-get install -y -qq --no-install-recommends \
      libgl1-mesa-dri libegl1 libegl-mesa0 libgles2 libgbm1 kmscube
    DRI_DIR="$(ls -d /usr/lib/*-linux-gnueabihf/dri 2>/dev/null | head -1)"
    if [ -z "${DRI_DIR}" ] || [ ! -e "${DRI_DIR}/lima_dri.so" ]; then
        echo "❌ Mesa 已装但找不到 ${DRI_DIR}/lima_dri.so（这个包不带 lima）"
        exit 1
    fi
    # 不依赖 readelf（binutils 不一定在镜像里），直接在 .so 里搜符号名：
    # 动态符号表的名字是明文串，grep -a 就够。
    if ! grep -aq __driDriverGetExtensions_lima "$(readlink -f "${DRI_DIR}/lima_dri.so")"; then
        echo "❌ lima_dri.so 存在但没有 __driDriverGetExtensions_lima 符号"
        exit 1
    fi
    command -v kmscube > /dev/null 2>&1 \
      || { echo "❌ kmscube 没装进镜像（开关开了就必须有，板上不能靠 apt 补）"; exit 1; }
    echo "==> Mesa lima 就绪：${DRI_DIR}/lima_dri.so（$(du -sh "${DRI_DIR}" | cut -f1)）+ $(command -v kmscube)"
else
    echo "==> Mesa 未安装（INSTALL_MESA=no）：只有内核 /dev/dri 节点，没有 GL 驱动"
fi

# 音量与开机预热都由内核 + DTS 完成，rootfs 不再装任何音频辅助脚本：
#   默认音量   DTS 的 everest,dac-volume-reg（es8316 驱动 probe 时写寄存器）
#   音量保持   驱动在解除静音时把 regmap 缓存刷回芯片
#   首次播放   驱动在 DAI probe 预热 sclk_i2s0，不再需要开机预热脚本
# 运行时调整仍用标准 ALSA：amixer -c 0 sset 'DAC Playback Volume' N

cat > /etc/udev/rules.d/99-usb-storage-mount.rules << 'UDEV'
ACTION=="add", SUBSYSTEM=="block", KERNEL=="sd[a-z][0-9]", ENV{SYSTEMD_WANTS}+="usb-mount@%k.service"
ACTION=="remove", SUBSYSTEM=="block", KERNEL=="sd[a-z][0-9]", ENV{SYSTEMD_WANTS}+="usb-umount@%k.service"
UDEV

cat > /etc/systemd/system/usb-mount@.service << 'SVC'
[Unit]
Description=Auto-mount USB /dev/%i
After=dev-%i.device
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/usb-mount.sh add %i
ExecStop=/usr/local/sbin/usb-mount.sh remove %i
SVC

cat > /etc/systemd/system/usb-umount@.service << 'SVC'
[Unit]
Description=Auto-unmount USB /dev/%i
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/usb-mount.sh remove %i
SVC

mkdir -p /usr/local/sbin
cat > /usr/local/sbin/usb-mount.sh << 'SCRIPT'
#!/bin/bash
set -euo pipefail
ACTION="$1"; DEV="$2"
DEV_PATH="/dev/$DEV"; MOUNT_POINT="/media/$DEV"
case "$ACTION" in
  add)
    [ -b "$DEV_PATH" ] || exit 0
    sleep 0.5
    FSTYPE=$(blkid -o value -s TYPE "$DEV_PATH" 2>/dev/null || true)
    [ -z "$FSTYPE" ] && exit 0
    mkdir -p "$MOUNT_POINT"
    case "$FSTYPE" in
      vfat|fat|msdos) mount -t vfat -o rw,uid=0,gid=0,umask=000 "$DEV_PATH" "$MOUNT_POINT" || true ;;
      exfat) mount.exfat-fuse -o rw,uid=0,gid=0,umask=000 "$DEV_PATH" "$MOUNT_POINT" 2>/dev/null || mount -t exfat -o rw,uid=0,gid=0,umask=000 "$DEV_PATH" "$MOUNT_POINT" 2>/dev/null || true ;;
      ntfs) mount -t ntfs-3g -o rw,uid=0,gid=0,umask=000 "$DEV_PATH" "$MOUNT_POINT" || true ;;
      *) mount -o rw "$DEV_PATH" "$MOUNT_POINT" 2>/dev/null || true ;;
    esac ;;
  remove)
    umount "$MOUNT_POINT" 2>/dev/null || umount -l "$MOUNT_POINT" 2>/dev/null || true
    rmdir "$MOUNT_POINT" 2>/dev/null || true ;;
esac
SCRIPT
chmod +x /usr/local/sbin/usb-mount.sh

# 日志只放内存：这块板子做移植调试，难免硬断电/panic，一旦 /var/log/journal
# 落盘时被切断就会留下"corrupted or uncleanly shut down"的坏 journal，
# 下次启动 journald 花时间收拾它，系统看起来就像卡在 udevd 上不动。
# 实测踩到过：日志里能看到 renaming and replacing 之后一切正常。
mkdir -p /etc/systemd/journald.conf.d
cat > /etc/systemd/journald.conf.d/10-volatile.conf << 'JCONF'
[Journal]
Storage=volatile
RuntimeMaxUse=64M
SystemMaxUse=64M
JCONF

echo "$HOSTNAME" > /etc/hostname
hostname "$HOSTNAME" 2>/dev/null || true
cat > /etc/hosts << HOSTS
127.0.0.1 localhost
127.0.1.1 $HOSTNAME
HOSTS
ln -sf "/usr/share/zoneinfo/$TIMEZONE" /etc/localtime
echo "$TIMEZONE" > /etc/timezone
dpkg-reconfigure -f noninteractive tzdata >/dev/null 2>&1 || true

# ---- 刷机后扩满 eMMC（改成"手动"）----
# 现象：rootfs.img 是按 rootfs_size=1G 造的，刷进去后 df -h 只有 974M，
#   eMMC 剩下的 2.5G 用不上——因为分区是 blkdevparts 的 "-@24M(rootfs)"
#   （一直延伸到盘尾），但文件系统只有 1G。
#
# 第 21~的做法是给根分区加 x-systemd.growfs，让 systemd 在挂载点扩。
# 把它从启动关键路径上摘掉，原因是实机出现的硬冻结：
#   开机 9.5s 起 systemd 同时启动
#     systemd-growfs@-.service（在线 EXT4_IOC_RESIZE_FS 大写入 eMMC）
#     systemd-journal-flush.service（把运行日志刷到盘）
#     systemd-sysusers.service（扫 /usr/lib/sysusers.d 建用户）
#   三者抢同一块 eMMC，然后整机在 9.8s 完全静默，ping 不通，
#   等满 5 分钟连 hung-task（120s）和 softlockup（22s）探针都打不出任何栈
#   —— 这不是"任务堵在 I/O 上"（那会打 D 状态栈），而是更底层的冻结。
# 隔离实验：先把这次大写入挪出启动路径，看能否正常进系统。
#   · 能进 login  → 卡死就出在"扩盘 + 并发写 eMMC"这一步，之后改用延后执行；
#   · 照样卡死    → 与扩盘无关，另行定位（内核已加了开机显示自检打印）。
# 空间不会丢：进系统后手动跑一次 /usr/local/sbin/grow-rootfs.sh 即可扩满。
# commit=60：ext4 默认 5 秒把脏数据+日志刷一次盘，48MB/s 的 eMMC 上就是
# 每 5 秒一次小尖峰。放到 60 秒后随机写明显减少（掉电最多丢最近 60 秒新写的数据，
# 元数据仍是 journal 保护的有序模式，不会掉文件系统）。
cat > /etc/fstab << 'FSTAB'
LABEL=rootfs     /              ext4       defaults,noatime,commit=60,errors=remount-ro 0     1
proc             /proc          proc       defaults                          0     0
sysfs            /sys           sysfs      defaults                          0     0
devtmpfs         /dev           devtmpfs   mode=0755,nosuid                  0     0
# /dev/shm 默认上限是 RAM 的 50%（1GB 机器上 339M）。它不预先占用内存，
# 但一旦被 shm 大文件吃满就等于把 RAM 钉死、page cache 被挤掉。
# 这台机器只跑 CWNAS/少量服务，64M 足够；需要更大就改这里再重编。
tmpfs            /dev/shm       tmpfs      defaults,size=64M,nosuid,nodev    0     0
# /tmp 不挂 tmpfs：装机后任何安装器都会撞 "No space left on device"——
# curl|bash 类脚本把安装包和解压内容全放 /tmp，64M 秒满。
# 1GB 内存的机器上 tmpfs 还会吃 RAM，所以干脆不挂，让 /tmp 落在 rootfs（eMMC）。
# 若以后确实想要内存盘，改成 size=256M 这样的小值，别用默认的 50% RAM。
FSTAB

# 手动扩盘脚本：进系统后执行一次 grow-rootfs 即可把根 fs 扩到分区大小。
# 用 systemd 自带的 systemd-growfs（走 EXT4_IOC_RESIZE_FS ioctl，在线扩，
# 不需要 resize2fs 二进制）；万一没有这个 helper 就退回 resize2fs。
cat > /usr/local/sbin/grow-rootfs.sh << 'GROW'
#!/bin/sh
# 把根文件系统扩到分区末尾。两种用法：
#   grow-rootfs.sh          手动扩一次（df -h / 应从 974M 变成约 3.5G）
#   grow-rootfs.sh --once   首启自动扩，带标记文件，只会成功跑一次
# 优先用 systemd 自带的 systemd-growfs（EXT4_IOC_RESIZE_FS 在线扩，
# 不需要 resize2fs 二进制）；没有这个 helper 再退回 resize2fs。
set -e
ONCE=0
[ "$1" = "--once" ] && ONCE=1
MARK=/var/lib/.rootfs-grown
if [ "$ONCE" = 1 ]; then
        [ -e "$MARK" ] && exit 0
        mkdir -p /var/lib
        : > "$MARK" || exit 1
        echo "grow: before $(df -h / | tail -1)" > /dev/kmsg 2>/dev/null
fi
df -h / | tail -1
grow() {
        if [ -x /usr/lib/systemd/systemd-growfs ]; then
                /usr/lib/systemd/systemd-growfs /
        elif command -v resize2fs >/dev/null 2>&1; then
                dev=$(findmnt -no SOURCE /)
                resize2fs "$dev"
        else
                echo "两个工具都没有：systemd-growfs / resize2fs" >&2
                return 1
        fi
}
if ! grow; then
        [ "$ONCE" = 1 ] && rm -f "$MARK"
        exit 1
fi
[ "$ONCE" = 1 ] && echo "grow: after $(df -h / | tail -1)" > /dev/kmsg 2>/dev/null
echo "--- 扩完 ---"
df -h / | tail -1
GROW
chmod +x /usr/local/sbin/grow-rootfs.sh
mkdir -p /tmp
chmod 1777 /tmp

# ---- 磁盘配额：3.6G 的 eMMC 上别让日志和临时文件把盘吃掉 ----
# journald 默认 SystemMaxUse=10% of fs（这里约 360M），小盘上必须收紧。
mkdir -p /etc/systemd/journald.conf.d /etc/tmpfiles.d
cat > /etc/systemd/journald.conf.d/99-size.conf << 'JCONF'
[Journal]
# 修正：这里原本写的是 Storage=persistent，会把上面
# 10-volatile.conf 的 Storage=volatile 覆盖掉（systemd 按文件名字典序读
# drop-in，99- 在 10- 之后）。后果是"日志只放内存"从起实际没生效，
# journald 一直往 /var/log/journal 落盘；硬断电/panic 一次就留一份坏 journal，
# 下次启动就要花时间收拾，表现成"卡在 Grow File System 之后完全静默"。
# journald 自己打的
#   File /var/log/journal/.../system.journal corrupted or uncleanly shut down
# 就是证据。下面的大小上限保留，Storage 统一改成 volatile。
Storage=volatile
#32M -> 16M。eMMC 只有 3.6G，日志没必要留 32M；
# 排查网口那类问题 16M（约十几万行）足够，也少占 page cache。
SystemMaxUse=16M
SystemMaxFileSize=4M
RuntimeMaxUse=8M
JCONF
#镜像里不要留 /var/log/journal。Storage=volatile 之后 journald
# 根本不会读它，但留着只会白占 eMMC，还会误导下次排查（以为日志是持久的）。
rm -rf /var/log/journal
# /tmp 现在落在 eMMC 上（不再挂 tmpfs），加个温和回收：3 天没动过的清掉，
# 避免装软件的残留越积越多（CWNAS 安装就撞过空间）。
cat > /etc/tmpfiles.d/tmp-clean.conf << 'TCONF'
d /tmp 1777 root root 3d
TCONF

# ---- 低内存机器的内核参数（含 vm.swappiness）----
# 默认 dirty_ratio=20%（1GB 上就是 200MB）意味着一口气攒 200MB 脏页再刷，
# eMMC 写入带宽只有几十 MB/s，攒得越多、刷的时候卡得越久（表现为整机顿一下）。
# 压到 10%/5% 让写盘更平滑；vfs_cache_pressure=50 让 dentry/inode 缓存留久一点，
# NAS 反复扫目录时少读元数据。
mkdir -p /etc/sysctl.d
cat > /etc/sysctl.d/99-lowmem.conf << 'SYSCTL'
vm.dirty_background_ratio = 5
vm.dirty_ratio = 10
vm.vfs_cache_pressure = 50
vm.swappiness = 100
SYSCTL

# ---- 块设备 IO 调度 ----
# eMMC 是这片板唯一的持久存储，mq-deadline 的多队列排序在单卡、无并发争抢时
# 只有开销没有收益：调度改成 none（谁提交谁排队，直接下发），顺带把预读拉到
# 512KB，小文件读与顺序读都更顺。mmcblk* 只命中 eMMC，U 盘等不受影响。
cat > /etc/udev/rules.d/99-io-sched.rules << 'IORULE'
ACTION=="add|change", KERNEL=="mmcblk*", ATTR{queue/scheduler}="none", ATTR{queue/read_ahead_kb}="512"
IORULE

# ---- 中断亲和性：把 eMMC / 网口 / USB 的硬中断摊到不同核 ----
# 四个 A9 核共用一条 GIC，内核默认把所有 SPI 都投给 CPU0。跑 CWNAS 时
# 网口、eMMC、USB 的中断连同 softirq 全挤在一个核上，另外三个核在旁边看。
# 这里按 /proc/interrupts 里的设备名反查 IRQ 号（每次启动编号可能变，不能写死），
# 分别摊到 CPU1/2/3。任何一步失败都直接放过，绝不影响启动。
cat > /usr/local/sbin/irq-affinity.sh << 'IRQSH'
#!/bin/sh
# Spread device IRQs across cores; no-op when the proc entries are absent.
set +e
assign() {
    pat="$1"; mask="$2"
    for irq in $(awk -v p="$pat" '/^ *[0-9]+:/ { if ($0 ~ p) { gsub(":","",$1); print $1 } }' /proc/interrupts); do
        [ -r "/proc/irq/$irq/smp_affinity" ] || continue
        echo "$mask" > "/proc/irq/$irq/smp_affinity" 2>/dev/null
    done
}
assign "mmc|dw-mci" 4     # eMMC -> CPU2（中断名是 dw-mci，不含 mmc 字样）
assign eth 2     # emac -> CPU1
assign dwc2 8    # usb  -> CPU3
exit 0
IRQSH
chmod 755 /usr/local/sbin/irq-affinity.sh

cat > /etc/systemd/system/irq-affinity.service << 'IRQUNIT'
[Unit]
Description=Spread mmc/eth/usb IRQs across cores
After=multi-user.target
ConditionPathExists=/proc/interrupts

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/irq-affinity.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
IRQUNIT
systemctl enable irq-affinity.service 2>/dev/null || true

# ---- glibc 每线程内存池收敛 ----
# glibc 默认按 CPU 数×8 开 arena，每个 arena 实际可涨到几十 MB；Samba/Python
# 这类多线程服务在 1GB 机器上会因此多占上百 MB。钉成 2 个 arena，
# 内存更省；代价只是多线程分配时锁竞争略增，对这台机器可忽略。
mkdir -p /etc/systemd/system.conf.d
cat > /etc/systemd/system.conf.d/10-malloc-arena.conf << 'MALLOC'
[Manager]
DefaultEnvironment="MALLOC_ARENA_MAX=2"
MALLOC

# ---- systemd 自身日志同时进 /dev/kmsg ----
# 为什么：内核把 init 交给 /sbin/init 之后，systemd 的 job 状态行默认只写
# /dev/console（= 最后一个 console=，这台机器是 tty0 屏幕），串口上就一片空白。
# 开机前 300ms 内卡死时，串口只能看到 "Run /sbin/init" 一行，什么线索都没有。
# LogTarget=kmsg 让 systemd 的日志同时落在内核环形缓冲里，TTL 直接可见。
# 代价：kmsg 里多几百行；journal 仍会从 /dev/kmsg 抓到，不丢。
cat > /etc/systemd/system.conf.d/50-log-kmsg.conf << 'LOGK'
[Manager]
LogTarget=kmsg
LogLevel=info
LOGK
grep -q '^MALLOC_ARENA_MAX=' /etc/environment 2>/dev/null \
  || echo 'MALLOC_ARENA_MAX=2' >> /etc/environment

# ---- 硬件看门狗（dw_wdt）----
# 正常运行时的兜底：systemd 每半周期喂一次，60s 没喂就复位整机，
# 卡死不用再拔电；不需要就 systemctl stop 或把 RuntimeWatchdogSec 去掉。
#
# 为什么从 30s 提到 60s：实测 apt 在大批量写 /var/lib/apt/lists 时会出现
# 数十秒的不可中断停顿（48MB/s eMMC + commit=60），30s 的狗会把"慢"当成
# "死"直接复位，现场全丢（journald 是 volatile，重启即消失）。
# 60s 仍在 dw_wdt 的能力范围内（该 IP 的 TOP 上限约 2^31 个 pclk 周期，
# 本板 pclk 24MHz 时约 89s），既保留兜底、又不会误杀长停顿。

# 看门狗设备：内核给的是 /dev/watchdog0，systemd 只认 /dev/watchdog，用 udev 补个链接。
cat > /etc/udev/rules.d/99-watchdog.rules << 'WDRULE'
KERNEL=="watchdog0", SYMLINK+="watchdog"
WDRULE

# systemd 接管看门狗：60s 内没喂就复位。启动阶段就生效（早于大部分单元）。
mkdir -p /etc/systemd/system.conf.d
cat > /etc/systemd/system.conf.d/50-watchdog.conf << 'WDCNF'
[Manager]
RuntimeWatchdogSec=60s
RebootWatchdogSec=5min
WDCNF

# ---- boot.img / rootfs.img 一致性自检（防混搭刷机）----
# 起因：只刷 boot.img、不刷同一次构建的 rootfs.img 时，/lib/modules 与
# 内核版本错位。本仓库大部分驱动是 =m（emac_rockchip、arc_emac_core、
# hantro-vpu…），模块加载失败后没有任何驱动日志，表现只是"网卡消失、
# /sys/class/net 只剩 lo 和 sit0"——极难判，实机连查三轮才定位。
# 这里在开机早期把结论直接打到串口与屏幕（也进 dmesg），一眼可见。
# 控制台必须是 ASCII：fbcon 的 8x16 字体没有中文字形。
mkdir -p /usr/local/sbin
cat > /usr/local/sbin/krel-check.sh << 'KREL'
#!/bin/sh
# kernel release vs /lib/modules consistency check
set -u
run="$(uname -r)"
n=0
mod=""
for d in /lib/modules/*; do
    [ -d "$d" ] || continue
    n=$((n + 1))
    mod="$(basename "$d")"
done
# 工作点自证：CPU 频率上限与 vdd_arm 电压，这是卡死主线要的第一手数字。
cf=/sys/devices/system/cpu/cpu0/cpufreq
if [ -d "$cf" ]; then
    v=""
    for r in /sys/class/regulator/regulator.*; do
        [ "$(cat "$r/name" 2>/dev/null)" = "vdd_arm" ] && v="$(cat "$r/microvolts" 2>/dev/null)"
    done
    printf 'CPU: driver=%s gov=%s cur=%s max=%s vdd_arm=%s\n' \
        "$(cat "$cf/scaling_driver" 2>/dev/null)" \
        "$(cat "$cf/scaling_governor" 2>/dev/null)" \
        "$(cat "$cf/scaling_cur_freq" 2>/dev/null)" \
        "$(cat "$cf/scaling_max_freq" 2>/dev/null)" \
        "${v:-?}" > /dev/kmsg 2>/dev/null || true
else
    printf 'CPU: no cpufreq (driver not bound; running at loader default)\n' > /dev/kmsg 2>/dev/null || true
fi
msg=""
if [ "$n" -eq 0 ]; then
    msg="KREL: /lib/modules is empty (no module tree at all)"
elif [ "$n" -gt 1 ]; then
    msg="KREL: $n module trees under /lib/modules, kernel is $run (ambiguous)"
elif [ "$mod" != "$run" ]; then
    msg="KREL MISMATCH: kernel $run vs /lib/modules $mod -> boot.img and rootfs.img are from DIFFERENT builds, all =m drivers (ethernet, vpu) will NOT load"
fi
[ -z "$msg" ] && exit 0
# 只写 /dev/kmsg（非阻塞，且内核会同时广播到 ttyS2 与 tty0）。
# 不写 /dev/console：那是阻塞式字符设备，console 未就绪时会把这个 oneshot
# 挂死，进而挂死整条开机链。
printf '!! %s\n' "$msg" > /dev/kmsg 2>/dev/null || true
exit 0
KREL
chmod 755 /usr/local/sbin/krel-check.sh

cat > /etc/systemd/system/krel-check.service << 'KRELSVC'
# 刻意"只排在 basic.target 之后、不排在任何东西之前"：它只是个提示器，
# 只要没有单元排在它后面，它卡住就卡不住任何人。
# 上一版用 DefaultDependencies=no 并排在被拉起的 target 之前，等于把自己
# 放进了开机主链上，一旦它卡住（写 /dev/console 时 console 还没就绪），
# 整机就静默停在这一步 —— 这次冷启动 4/5 卡死就是从这个形状查出来的。
[Unit]
Description=kernel release vs /lib/modules consistency check
After=basic.target
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/krel-check.sh
TimeoutStartSec=20
StandardOutput=journal

[Install]
WantedBy=multi-user.target
KRELSVC
systemctl enable krel-check.service 2>/dev/null || true

# ---- 关掉 Ubuntu 基础镜像里与桌面/自动更新相关的后台常驻项 ----
# 这台机器是瘦终端 + NAS，snapd / 自动更新 / motd 拉取这些在 1GB 上纯属噪音：
# 它们会在开机后抢 IO 和 CPU，是"卡"的体感来源之一。统一 mask（不存在就跳过），
# 要恢复：systemctl unmask <名字>。
for u in snapd.service snapd.socket snapd.seeded.service \
         apt-daily.service apt-daily.timer \
         apt-daily-upgrade.service apt-daily-upgrade.timer \
         unattended-upgrades.service motd-news.service motd-news.timer \
         e2scrub_all.timer e2scrub_reap.service; do
    systemctl mask "$u" >/dev/null 2>&1 || true
done

# ---- zram 交换（1GB 跑 CWNAS 的救命项）----
# 1GB DDR3 跑 NAS 服务时，内存回收会把活跃页反复换出/换入到 eMMC，
# 那种抖动就是"卡得不行"的直接体感；再严重点就 OOM 杀进程。
# zram 用压缩内存当 swap：768M 的 zram 在 lz4 下通常能装 1.8~2.2G 数据
# （上一版是 512M；DTS 里那三块没人引用的 no-map 预留删掉后内存宽裕了，
#   这里同步加大，把"页在 RAM 里压着"的比例再往上提，少碰 eMMC）。
# 代价是压缩/解压占 CPU——4 核 + performance governor 有余量，拿一点换"不卡"是划算的。
# 不想要就 `touch /etc/zram.disabled && systemctl disable zram-swap`。
cat > /usr/local/sbin/zram-swap.sh << 'ZRAMSH'
#!/bin/sh
# zram swap 开关。SIZE 可用 /etc/zram.conf 覆盖。
SIZE=768M
[ -f /etc/zram.conf ] && . /etc/zram.conf

case "$1" in
  start)
    modprobe zram num_devices=1 2>/dev/null || exit 0
    [ -e /dev/zram0 ] || exit 0
    # 选中 lz4：压缩比略低于 zstd，但延迟低得多，适合当 swap
    echo lz4 > /sys/block/zram0/comp_algorithm 2>/dev/null || true
    echo "$SIZE" > /sys/block/zram0/disksize 2>/dev/null || exit 0
    mkswap /dev/zram0 >/dev/null 2>&1 || exit 0
    swapon -p 100 /dev/zram0 2>/dev/null || exit 0
    echo "zram-swap: ${SIZE} lz4 已启用"
    ;;
  stop)
    swapoff /dev/zram0 2>/dev/null || true
    echo 1 > /sys/block/zram0/reset 2>/dev/null || true
    ;;
esac
ZRAMSH
chmod 755 /usr/local/sbin/zram-swap.sh

cat > /etc/systemd/system/zram-swap.service << 'ZRAMUNIT'
[Unit]
Description=zram compressed swap
After=local-fs.target
ConditionPathExists=!/etc/zram.disabled

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/zram-swap.sh start
ExecStop=/usr/local/sbin/zram-swap.sh stop

[Install]
WantedBy=multi-user.target
ZRAMUNIT
systemctl enable zram-swap.service 2>/dev/null || true

# ---- 首启一次性扩容（只跑一次，且完全不在启动早期路径上）----
# 历史：fstab 的 x-systemd.growfs 和 rootfs-grow.service 都挂在启动路径上，
# 曾把"扩盘 + 并发写 eMMC"塞进 boot，出现 9.8s 硬冻结。现在：
#   · fstab 不写 growfs —— 挂载时不碰分区，boot 不受影响；
#   · 独立 oneshot，排在 multi-user.target 之后，再 sleep 20s 才动手；
#   · 与手动扩盘共用同一个脚本（grow-rootfs.sh --once），标记文件
#     /var/lib/.rootfs-grown 保证只扩一次。
cat > /etc/systemd/system/rootfs-grow-once.service << 'GROWUNIT'
[Unit]
Description=Grow rootfs once on first boot (after multi-user)
ConditionPathExists=!/var/lib/.rootfs-grown
After=multi-user.target
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStartPre=/bin/sleep 20
ExecStart=/usr/local/sbin/grow-rootfs.sh --once
[Install]
WantedBy=multi-user.target
GROWUNIT
systemctl enable rootfs-grow-once.service 2>/dev/null || true
rm -f /etc/systemd/system/rootfs-grow.service

echo "root:$ROOT_PASSWORD" | chpasswd
sed -i 's/^#*PermitRootLogin.*/PermitRootLogin yes/' /etc/ssh/sshd_config 2>/dev/null || true
#登录时不做反向 DNS（UseDNS yes 会让每次 SSH 登录等 PTR 解析超时，
# 在没有内网 DNS 的家庭网络里经常卡 3~5 秒），并关掉不用的 GSSAPI。
cat >> /etc/ssh/sshd_config << 'SSHD'
UseDNS no
GSSAPIAuthentication no
SSHD

printf '%s\n' "$ROOT_PASSWORD" > /etc/firstboot-pwd.txt
chmod 600 /etc/firstboot-pwd.txt
cat > /usr/local/sbin/firstboot-password.sh << 'SH'
#!/bin/bash
PWDFILE=/etc/firstboot-pwd.txt
[ -f "$PWDFILE" ] || exit 0
if { printf 'root:'; cat "$PWDFILE"; } | chpasswd; then
    rm -f "$PWDFILE"; touch /var/lib/firstboot-password.done
else
    exit 1
fi
SH
chmod +x /usr/local/sbin/firstboot-password.sh

# ============================================================
#状态灯交给 LED 子系统（内核定时器触发器），不再由 init 前置脚本闪
# ============================================================
# 原厂顺序（反汇编 machine_rk30_board_init）：0.378 req_sys_leds 先红后蓝 →
# 0.765 enable_sys_leds 亮屏/点灯 → 0.785 free_sys_leds 交出去。
# 也就是"灯是板级初始化的一部分，之后就交给系统"。
#
# 我们这版用内核自带的 ledtrig-timer：开机把蓝灯挂成 1Hz 闪（delay_on/off=500ms），
# 闪 60 次（约 60 秒）后切回"常亮"，表示系统已经就绪——和你在实物上看到的
# "蓝灯 1 秒一闪约 60 次后转常亮"一一对应。
# 好处：闪烁在内核里做，用户态进程不参与、不占 CPU、也不用 shell 循环。
cat > /usr/local/sbin/led-status.sh << 'LEDS'
#!/bin/sh
# d：修"闪 60 次后不是常亮而是灭掉"。
#
# 收尾不能用 `echo none > trigger` 再 `echo 1 > brightness`。
# 实测：闪完 60 次蓝灯直接灭了 —— 说明"取消触发器"那一下
# 把亮度清成了 0，而我们随后手写的那一次亮度没顶住（LED 子系统的亮度
# 更新是走延迟 work 的，先后顺序并不保证）。
#
# 这一版改成内核自己的"常亮"触发器（ledtrig-default-on）：由内核把亮度
# 钉在 1，不跟手工写亮度抢时序。写 1 秒后**读回真实状态**打日志，
# 万一是极性/触发器的问题，下次日志里就能直接看出来。
B=/sys/class/leds/adesk:blue:status
R=/sys/class/leds/adesk:red:power
[ -d "$B" ] || exit 0

say() {
    echo "LED $*" > /dev/kmsg 2>/dev/null
    echo "LED $*" > /dev/ttyS2 2>/dev/null
}
br() { cat "$B/brightness" 2>/dev/null; }
trig_val() { cat "$B/trigger" 2>/dev/null; }
#把这条灯的真实"线电平"读出来。LED 类只知道 brightness，
# 不知道线是高还是低；debugfs 的 gpio 表里能直接看到 out hi / out lo。
# 蓝灯极性这轮刚由实测改成 ACTIVE_HIGH，万一还不亮，这行就是判据：
#   ln=...out hi 但灯灭 ⇒ 电路是低电平点亮（极性还得翻回去）
#   ln=...out hi 且灯亮 ⇒ 极性正确，问题结束
# 注意：不要把这里的 tr 写成裸 tr —— 本脚本里曾有同名 shell 函数把 /bin/tr 顶掉，
# 结果这一行管道被函数接管，ln= 打出来的是 trigger 列表（当初就是这么坏的）。
ln() {
    mount -t debugfs none /sys/kernel/debug 2>/dev/null
    grep -m1 'adesk:blue' /sys/kernel/debug/gpio 2>/dev/null | command tr -s ' ' | cut -c1-72
}

# 电源灯（红）开机即亮，与 DTS 的 default-state="on" 同向；写一次兜底
[ -w "$R/brightness" ] && echo 1 > "$R/brightness" 2>/dev/null

# 蓝灯：先清干净，再挂 1Hz 定时器触发（内核闪，不走用户态）
echo none > "$B/trigger" 2>/dev/null
if echo timer > "$B/trigger" 2>/dev/null; then
    echo 500 > "$B/delay_on"  2>/dev/null
    echo 500 > "$B/delay_off" 2>/dev/null
    say "blink-start t=$(cut -d. -f1 /proc/uptime 2>/dev/null) trig=$(trig_val | command tr -s ' ' | cut -c1-40)"
    # 不再 sleep 60。蓝灯的闪烁段由内核 linux,default-trigger=timer 从
    # 上电约 1s 起就已经在跑；本服务在 multi-user（约 8s）接手，正好对应
    # 用户要的"8~9s 蓝灯转常亮、随后显示登录"。所以这里只补 1 次 500ms 节拍，
    # 然后立刻切常亮。
    echo 500 > "$B/delay_on"  2>/dev/null
    echo 500 > "$B/delay_off" 2>/dev/null
fi

# 就绪：交给内核常亮触发器（不再手写亮度抢时序）
echo default-on > "$B/trigger" 2>/dev/null
sleep 1
if [ "$(br)" != "1" ]; then
    # 兜底：老写法（清触发 + 手写亮度），也被读回记录下来
    effect=none
    echo none > "$B/trigger" 2>/dev/null
    echo 1    > "$B/brightness" 2>/dev/null
    sleep 1
else
    effect=default-on
fi
say "ready t=$(cut -d. -f1 /proc/uptime 2>/dev/null) via=$effect br=$(br)"
say "ready ln=$(ln)"
# 再过 2 秒复读一次，专门抓"被延迟 work 又改回 0"的竞态
sleep 2
say "check t=$(cut -d. -f1 /proc/uptime 2>/dev/null) br=$(br)"
say "check ln=$(ln)"
exit 0
LEDS
chmod +x /usr/local/sbin/led-status.sh

cat > /etc/systemd/system/led-status.service << 'SVC'
[Unit]
Description=aDesk status LED: 1Hz blink 60s then steady on
After=local-fs.target
ConditionPathExists=/sys/class/leds/adesk:blue:status

[Service]
Type=simple
ExecStart=/usr/local/sbin/led-status.sh
StandardOutput=null
StandardError=null

[Install]
WantedBy=multi-user.target
SVC
systemctl enable led-status.service 2>/dev/null || true

# ---- 电源键策略（短按无动作 / 双击关机 / 长按交给 PMIC 硬件）----
# systemd-logind 默认把"短按电源键"直接 poweroff，与用户要的"短按无反应"冲突，
# 所以先把 logind 这边的 Handle*Key 关掉，改由 powerkeyd.sh 统一处理：
#   短按一次 = 什么都不做；1.5s 内两次 = 关机；按住 ≈10s 由 RK808 硬件关机/复位。
mkdir -p /etc/systemd/logind.conf.d
cat > /etc/systemd/logind.conf.d/50-powerkey.conf << 'LOGIND'
[Login]
HandlePowerKey=ignore
HandlePowerKeyLongPress=ignore
HandleSuspendKey=ignore
HandleHibernateKey=ignore
HandleLidSwitch=ignore
LOGIND

cat > /usr/local/sbin/powerkeyd.sh << 'PKD'
#!/bin/sh
# 电源键策略（事件源：内核 adesk-pwrkey -> EV_KEY/KEY_POWER=116）
#   短按一次        -> 无动作（只记一行 PWRKEY）
#   1.5s 内两次短按 -> 关机（DEV_OFF，红蓝随断电全灭，短按可再开机）
#   按住 >=10s      -> RK808 芯片内部的硬件关机/复位，软件关不掉，这里不判
#
# 内核只会给出"按下"这一个沿：RK808 只有锁存的 PWRON 状态位，没有松开中断，
# 驱动补的抬起沿是固定 250ms 后到。所以双击必须用两次"按下"的间隔来判，
# 不能像以前那样"按下后等 5s 看有没有释放"来判长按。
say() { echo "PWRKEY $*" > /dev/kmsg 2>/dev/null; }
EV=""
i=0
while [ "$i" -lt 30 ]; do
    for d in /sys/class/input/event*; do
        [ -r "$d/device/name" ] || continue
        n=$(cat "$d/device/name" 2>/dev/null)
        case "$n" in
            *pwrkey*|*Power\ Button*) EV="/dev/input/${d##*/}"; break;;
        esac
    done
    [ -n "$EV" ] && break
    i=$(( i + 1 ))
    sleep 1
done
[ -n "$EV" ] || { say "no pwrkey input device after 30s, policy inactive"; exit 0; }
# 设备只 open 一次，之后所有读都走同一个 fd（fd 3）：每次 dd 都重新 open/close
# 会把两次 open 之间的事件丢掉，快速双击的第二下就正好掉在这个缝里。
exec 3<"$EV" || { say "cannot open $EV"; exit 1; }
say "takeover $EV ($(cat "/sys/class/input/${EV##*/}/device/name" 2>/dev/null))"

parse() {
    set -- $(od -An -tu1 -v "$1" | tr -s ' ' '\n' | sed '/^$/d')
    [ $# -ge 16 ] || return 1
    # struct input_event 16 字节（armhf）：type 低字节=第 9 项、code 低字节=第 11 项、
    # value 低字节=第 13 项。必须写 ${13}/${14}/${15}，写 $13 会被解析成 ${1}3。
    E_TYPE=${9}
    E_CODE=${11}
    E_VAL=$(( ${13} + ${14} * 256 + ${15} * 65536 ))
    return 0
}

last=0
while :; do
    timeout 5 dd bs=16 count=1 of=/tmp/.pkev <&3 2>/dev/null
    if [ $? -ne 0 ]; then
        sleep 1
        continue
    fi
    parse /tmp/.pkev || { sleep 1; continue; }
    [ "$E_TYPE" = 1 ] || continue
    [ "$E_CODE" = 116 ] || continue
    [ "$E_VAL" = 1 ] || continue

    t=$(cut -d. -f1 /proc/uptime 2>/dev/null)
    t=${t:-0}
    if [ "$last" != 0 ] && [ $(( t - last )) -le 1 ]; then
        say "double click within 1.5s (gap $(( t - last ))s) -> poweroff"
        last=0
        systemctl poweroff
        continue
    fi
    say "short press t=${t}s -> no action"
    last=$t
done
PKD
chmod +x /usr/local/sbin/powerkeyd.sh

cat > /etc/systemd/system/powerkeyd.service << 'PKSVC'
[Unit]
Description=Power key policy (short ignored, double-click poweroff, hold handled by PMIC)
After=multi-user.target
[Service]
Type=simple
ExecStart=/usr/local/sbin/powerkeyd.sh
Restart=always
RestartSec=3
[Install]
WantedBy=multi-user.target
PKSVC
systemctl enable powerkeyd.service 2>/dev/null || true


# ============================================================
# 排查件 preinit：只提前挂伪文件系统 + 两条串口打点，然后 exec /sbin/init。
# 正式版不用它（init=/sbin/init）；要串口打点时把 CMDLINE 的 init= 临时改成 /usr/local/sbin/preinit.sh。
# 注意：这里一行文件 I/O 都不要做 —— 7~10s 正是 ext4 刚 replay 完、systemd 要
# remount 的窗口，往里写盘+sync 会把启动拖死。
# ============================================================
cat > /usr/local/sbin/preinit.sh << 'PING'
#!/bin/sh
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH
mount -t proc proc /proc 2>/dev/null
mount -t sysfs sysfs /sys 2>/dev/null
mount -t devtmpfs devtmpfs /dev 2>/dev/null
mount -t tmpfs tmpfs /run 2>/dev/null
mkdir -p /run/udev

# 1 号：tty 通道（只过 tty 层，绕开 printk / console_lock）
(
  i=0
  while [ $i -lt 30 ]; do
    echo "P t=$(cut -d. -f1 /proc/uptime 2>/dev/null)" > /dev/ttyS2 2>&1
    i=$((i+1))
    sleep 2
  done
) &

# 2 号：printk 通道（带 <3> 电平前缀，必过 console_lock；写失败就把错误码回报给 tty 通道）
(
  i=0
  while [ $i -lt 6 ]; do
    msg="<3>KMSG-P t=$(cut -d. -f1 /proc/uptime 2>/dev/null)"
    if echo "$msg" > /dev/kmsg 2>/dev/null; then
      :
    else
      echo "KMSG-FAIL rc=$? t=$(cut -d. -f1 /proc/uptime 2>/dev/null)" > /dev/ttyS2 2>&1
    fi
    i=$((i+1))
    sleep 10
  done
) &

# 3 号：LED 通道。这是唯一不经过 UART / printk / console_lock 的判据：
#   /sys/class/leds/.../brightness 写下去就是一次 GPIO 电平翻转，中间只有 sysfs。
#   卡住时用户看一眼盒子：
#     红灯仍在 1 秒一闪  ⇒ 机器活着，死的只是串口/printk 那条路（下一轮直接换掉
#                         console 路线，不再跟 8250 较劲）；
#     红灯一动不动      ⇒ CPU/总线真死了（那就往 DDR/L2/电源/中断风暴那边查）。
#   闪 300 次（约 5 分钟）后把红灯点亮常亮（当电源灯）、蓝灯灭，不影响后续使用。
#   为什么从 60 次加到 300 次：60 秒够盖住"开机头十几秒"的卡死窗口，但盖不住
#   "进 shell 后空转 5 分钟"那个对照实验 —— 那个实验里 LED 就是唯一的判据。
#   实测（用户回读）：看得见的那只灯其实挂在 red 这个节点上（GPIO1_B7，
#   物理上看着是蓝白，不是红），所以"闪完转常亮"正好对上 red 末尾写 1；
#   蓝节点（GPIO0_B4）在板上另有一只，不一定看得见。两只都翻，谁被看见都能用。
#
#   第一手结论：进 login 后这灯 1 秒一闪、60 次后转常亮；
#   而卡住时它**一动不动** ⇒ 这次是"机器真死"，不是 console 哑。
(
  if [ -w /sys/class/leds/adesk:red:power/brightness ]; then
    n=0
    while [ $n -lt 300 ]; do
      if [ $((n % 2)) -eq 0 ]; then
        echo 0 > /sys/class/leds/adesk:red:power/brightness 2>/dev/null
        echo 1 > /sys/class/leds/adesk:blue:status/brightness 2>/dev/null
      else
        echo 1 > /sys/class/leds/adesk:red:power/brightness 2>/dev/null
        echo 0 > /sys/class/leds/adesk:blue:status/brightness 2>/dev/null
      fi
      n=$((n + 1))
      sleep 1
    done
    echo 1 > /sys/class/leds/adesk:red:power/brightness 2>/dev/null
    echo 0 > /sys/class/leds/adesk:blue:status/brightness 2>/dev/null
    echo "LED-RUN t=$(cut -d. -f1 /proc/uptime 2>/dev/null)（300 次闪完，红灯常亮）" > /dev/ttyS2 2>&1
  else
    echo "NOLED t=$(cut -d. -f1 /proc/uptime 2>/dev/null)（/sys/class/leds 没出现，心跳只能靠串口）" > /dev/ttyS2 2>&1
  fi
) &

exec /sbin/init
PING
chmod +x /usr/local/sbin/preinit.sh

cat > /etc/systemd/system/firstboot-password.service << 'SVC'
[Unit]
Description=First boot: reset root password
ConditionPathExists=/etc/firstboot-pwd.txt
After=local-fs.target
Before=ssh.service
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/firstboot-password.sh
[Install]
WantedBy=multi-user.target
SVC
systemctl enable firstboot-password.service 2>/dev/null || true

rm -f /etc/network/interfaces.d/eth0
cat > /etc/network/interfaces << 'NETIF'
auto lo
iface lo inet loopback
NETIF

rm -f /usr/lib/NetworkManager/conf.d/10-globally-managed-devices.conf
mkdir -p /etc/NetworkManager/conf.d
cat > /etc/NetworkManager/conf.d/10-globally-managed-devices.conf << 'NMOVERRIDE'
[keyfile]
unmanaged-devices=
NMOVERRIDE

mkdir -p /etc/NetworkManager/system-connections
ETH_UUID=$(cat /proc/sys/kernel/random/uuid 2>/dev/null || echo "8a8b4b7a-1e6d-4a6c-9b1a-1a2b3c4d5e6f")
if [ -n "${CUSTOM_MAC:-}" ]; then
  cat > /etc/NetworkManager/system-connections/eth0.nmconnection << NMETH0
[connection]
id=eth0
uuid=$ETH_UUID
type=ethernet
interface-name=eth0
autoconnect=true
[ethernet]
cloned-mac-address=$CUSTOM_MAC
[ipv4]
method=auto
[ipv6]
method=auto
NMETH0
else
  cat > /etc/NetworkManager/system-connections/eth0.nmconnection << NMETH0
[connection]
id=eth0
uuid=$ETH_UUID
type=ethernet
interface-name=eth0
autoconnect=true
[ipv4]
method=auto
[ipv6]
method=auto
NMETH0
fi
chmod 600 /etc/NetworkManager/system-connections/eth0.nmconnection

cat > /etc/locale.gen << 'LGEN'
en_US.UTF-8 UTF-8
zh_CN.UTF-8 UTF-8
LGEN
locale-gen 2>/dev/null || true
cat > /etc/default/locale << 'LOCALE'
LANG=en_US.UTF-8
LC_ALL=en_US.UTF-8
LOCALE
update-locale LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 >/dev/null 2>&1 || true

systemd-machine-id-setup 2>/dev/null || true
rm -f /etc/ssh/ssh_host_*
for _t in rsa ecdsa ed25519; do
  ssh-keygen -t "$_t" -N '' -f "/etc/ssh/ssh_host_${_t}_key" -C "root@${HOSTNAME}" -q >/dev/null 2>&1 || true
done

systemctl enable ssh networking NetworkManager systemd-timesyncd 2>/dev/null || true
systemctl mask motd-news.timer apt-daily.timer apt-daily-upgrade.timer dpkg-db-backup.timer 2>/dev/null || true
# tmp.mount：Ubuntu 自带一个"把 /tmp 挂成 tmpfs"的 unit（默认 50% RAM）。
# 我们的 fstab 已经不挂 /tmp 的 tmpfs，但如果这个 unit 被 enable 就会覆盖 fstab，
# 1GB 机器上又变成几百 MB 内存盘、还可能写满 -> 装机后装大软件报 No space left on device。
# 所以这里显式 disable（不用 mask，留个后路：真想要内存盘可以手动 systemctl start）。
systemctl disable tmp.mount 2>/dev/null || true
rm -f /etc/systemd/system/local-fs.target.wants/tmp.mount 2>/dev/null || true
systemctl set-default multi-user.target 2>/dev/null || true
systemctl enable serial-getty@ttyS2.service 2>/dev/null || true
# ---- HDMI 上也要有登录口 ----
# 开了 CONFIG_FRAMEBUFFER_CONSOLE 之后 /dev/tty1 就是"屏幕上的那个虚拟终端"，
# 插上 USB 键盘即可在这儿登录（鼠标由 usbhid 直接识别，见 A9 测试步骤）。
# systemd 的 getty 模板会自动生成 tty1 实例，这里显式 enable 一次，别赌自动生成。
systemctl enable getty@tty1.service 2>/dev/null \
  || ln -sf /lib/systemd/system/getty@.service /etc/systemd/system/getty.target.wants/getty@tty1.service 2>/dev/null || true

# ---- 屏幕一通电就该看到"从 boot 起的日志"，而不是只有一个光标 ----
# 物理事实（软件绕不过去）：这块屏要等三件事做完才有信号——
#   VOP 出图（约 6.5s）→ DRM fbdev 注册 → MS7210 打开 TMDS（此后约 8.5s）。
# 在那之前写进 vt1 的东西只躺在显存缓冲里，屏幕是黑的；0~6.5s 的早期内核日志
# 在 HDMI 上不可能有画面（那时 MS7210 连 I2C 都还没配），只有 TTL 的 earlycon 有。
#
# 194 按 实机结果改口径（用户原话："日志滚屏时屏幕狂闪"）：
#   全量回放 327 行 = 327 次整屏滚动。fbcon 每次滚动都要把 1080p 整帧搬一遍
#   （实测 ~12ms/行，193 的 dmesg 里 CBLOG 11.4s→15.4s 正好 4 秒），193 之前这段
#   发生在屏亮之前所以看不见；193 把点亮提前到 8.56s 后，这 4 秒就变成肉眼可见的狂闪。
#   所以 194 只回放"一屏"：8 行 boot 摘要（内核/内存/mmc/ms7210/网口/音频）+ dmesg 尾部，
#   行数按实际屏幕行数算，一次 write 下去，最多一屏滚动。完整日志走 dmesg（TTL/SSH）。
#
#   另外：console 字体是 8x16，没有中文字形 —— 任何中文打到 tty1 都会变成 ▒。
#   所以凡是会走 printk / 控制台 / systemd Description 的字，一律 ASCII。
# ---- HDMI 控制台：回放一屏启动日志 + 自证屏上内容 ----
# 只回放"一屏"：8 行 boot 摘要 + dmesg 尾部，行数按实际屏幕行数算，一次 write 下去，
# 避免整屏滚动（fbcon 每滚一行都要搬一遍 1080p 整帧，实测约 12ms/行，几百行就是肉眼狂闪）。
# 完整日志走 dmesg（TTL / SSH）。console 字体 8x16 没有中文字形，凡会打到屏上或 printk
# 的字一律 ASCII，否则整屏都是方块。
cat > /usr/local/sbin/console-log.sh << 'CLOG'
#!/bin/sh
# HDMI console helper.
#   console-log.sh replay  : wait for display, write one screen of boot log to vt1
#   console-log.sh verify  : read vt1 back, refill one screen if it was wiped
# ASCII only: these strings may reach tty1 or printk.
cmd=${1:-replay}

rows_of() {
    rows=$(stty size < /dev/tty1 2>/dev/null | cut -d' ' -f1)
    [ "${rows:-0}" -ge 20 ] || rows=67
    echo "$rows"
}

wait_disp() {
    i=0
    while [ $i -lt 30 ]; do
        if [ -e /sys/class/graphics/fb0 ] &&
           dmesg 2>/dev/null | grep -q "display pipeline up"; then
            return 0
        fi
        sleep 1
        i=$((i+1))
    done
    return 1
}

# prove the unit was started by systemd: one trace line, hits every branch.
echo "CBLOG unit cmd=$cmd t=$(cut -d. -f1 /proc/uptime)s" > /dev/kmsg 2>/dev/null

# unit runs before getty, so /dev/tty1 is normally there; if devtmpfs has not
# created the node yet, wait up to 10s instead of exiting silently.
i=0
while [ ! -c /dev/tty1 ] && [ "$i" -lt 10 ]; do
    sleep 1
    i=$((i + 1))
done
if [ ! -c /dev/tty1 ]; then
    echo "CBLOG no /dev/tty1 after ${i}s, skip" > /dev/kmsg 2>/dev/null
    exit 0
fi

if [ "$cmd" = "verify" ]; then
    if [ ! -r /dev/vcs1 ]; then
        echo "CVLOG no /dev/vcs1, skip" > /dev/kmsg 2>/dev/null
        exit 0
    fi
    sleep 5
    cnt=$(LC_ALL=C tr -d ' \000' < /dev/vcs1 2>/dev/null | wc -c | tr -d ' ')
    if [ "${cnt:-0}" -lt 200 ]; then
        echo "CVLOG vt1 looks empty (${cnt:-0} chars), refill one screen" > /dev/kmsg 2>/dev/null
        rows=$(rows_of)
        body=$((rows - 3))
        {
            dmesg 2>/dev/null | tail -n "$body"
            echo "======== boot log tail refilled / dmesg for full ========"
        } > /dev/tty1 2>/dev/null
    else
        echo "CVLOG vt1 has ${cnt} chars, boot log is on screen" > /dev/kmsg 2>/dev/null
    fi
    exit 0
fi

t0=$(cut -d. -f1 /proc/uptime)
if wait_disp; then r=ok; else r=timeout; fi
echo "CBLOG disp=$r t=${t0}s" > /dev/kmsg 2>/dev/null
rows=$(rows_of)
body=$((rows - 16))
[ "$body" -ge 10 ] || body=10
mmc=$(dmesg 2>/dev/null | grep -o "Bus speed (slot 0) = [0-9]*Hz" | tail -1)
mem=$(awk '/^MemTotal:/{printf "%d", $2/1024}' /proc/meminfo 2>/dev/null)
{
    echo "======== rk3188 boot log (HDMI console) ========"
    echo "kernel $(uname -r)  mem ${mem}MB  tty ${rows} rows"
    echo "mmc1 ${mmc:-no-bus-speed-line}"
    dmesg 2>/dev/null | grep -m1 "display pipeline up"
    dmesg 2>/dev/null | grep -m1 "ms7210: selfcheck"
    dmesg 2>/dev/null | grep -m1 "RTL8201F link up"
    dmesg 2>/dev/null | grep -m1 "ES8316"
    echo "-------- last lines of dmesg (full log: dmesg) --------"
    dmesg 2>/dev/null | tail -n "$body"
    echo "======== login below / full log: dmesg ========"
} > /dev/tty1 2>/dev/null
echo "CBLOG replay rows=$rows body=$body done t=$(cut -d. -f1 /proc/uptime)s" > /dev/kmsg 2>/dev/null
exit 0
CLOG
chmod +x /usr/local/sbin/console-log.sh

cat > /etc/systemd/system/console-bootlog.service << 'CBUNIT'
[Unit]
Description=HDMI console: replay boot log (one screen) once display is up
After=local-fs.target
Before=getty@tty1.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/console-log.sh replay
TimeoutStartSec=90
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
CBUNIT
systemctl enable console-bootlog.service 2>/dev/null || true

# 让 getty@tty1 排在回放之后（否则 agetty 的提示先占屏、日志再糊上来）。
# 实机暴露过"回放写了、屏上却只剩 login"的现象，所以这里把两件事钉死：
#   ① ExecStart 显式带 --noclear：不同发行版自带单元里加没加这一项不可靠，
#      我们在 drop-in 里重置 ExecStart 并写清楚（空 ExecStart= 是"清空原值"的语法）；
#   ② TTYVTDisallocate=no：getty 退出时不要释放这个 VT，否则换 VT/重登会把日志冲掉。
mkdir -p /etc/systemd/system/getty@tty1.service.d
if [ -x /sbin/agetty ]; then
cat > /etc/systemd/system/getty@tty1.service.d/10-after-bootlog.conf << 'GETTYDROP'
[Unit]
After=console-bootlog.service

[Service]
TTYVTDisallocate=no
ExecStart=
ExecStart=-/sbin/agetty -o '-p -- \\u' --noclear --keep-baud 115200,38400,9600 %I $TERM
GETTYDROP
else
cat > /etc/systemd/system/getty@tty1.service.d/10-after-bootlog.conf << 'GETTYDROP'
[Unit]
After=console-bootlog.service
GETTYDROP
echo "  ⚠ 没找到 /sbin/agetty：只写了排序，--noclear 靠发行版自带单元（不保证）"
fi

# ---- 屏上到底还剩什么，别靠猜，直接读屏幕内容 ----
# 查 agetty 源码（util-linux 2.39.3）确认：带 --noclear 时它**不**发
#   \033[r\033[H\033[J；reset_virtual_console 只改 termios，不碰屏幕。
# 与其猜是哪个环节清的屏，不如让机器自己读一次屏幕自证：
#   /dev/vcs1 是 vt1 的文本快照（每格 1 字节），数一下非空白格就知道屏上有没字。
#   有字 -> /dev/kmsg 记一行 CVLOG（下次 dmesg 就能看到，不用人盯屏）；
#   基本空白 -> 补回最后一屏日志（只补一次，不动 tty 属性、不进登录流程）。
cat > /etc/systemd/system/console-log-verify.service << 'CVUNIT'
[Unit]
Description=HDMI console: verify vt1 still holds the boot log (refill if wiped)
After=getty@tty1.service
After=console-bootlog.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/console-log.sh verify
TimeoutStartSec=60
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
CVUNIT
systemctl enable console-log-verify.service 2>/dev/null || true



# ---- 电源轻触开关：语义是"开机门禁"，已在 dts/补丁里内核化 ----
# 硬件事实（实测定稿）：
#   * 面板键是瞬时轻触开关：运行中短按只让 gpio0-4 出现一个脉冲，PMIC 不响应，
#     系统毫无反应；poweroff（DEV_OFF bit0）之后板子真的黑着，短按才回来。
#   * 板上没有"这次是谁开的机"这根信号（原厂 system_on_flags 未接到 SoC）。
#
#门禁在内核（DTB + 驱动），rootfs 完全不参与，这里只留说明。
#   * DTS：rk808 节点带 adesk,cold-boot-gate;
#   * 驱动：0002 补丁读 RK808 的 RTC 域 0x13（吃 VIN，扛得住 DEV_OFF、拔 DC 才清）：
#     读到 0x5a 直接放行；读不到就写 0x5a 再 DEV_OFF，盒子黑着等短按。
#   * 临时关掉：cmdline 加 rk8xx_core.cold_boot_gate=0，或删掉 DTS 那一行属性。
#   * 进系统后按键无任何作用（DTS 无 gpio-keys，内核没有输入驱动绑这根线）。
#   * 长按 10 秒以上会触发 RK808 芯片内部的硬件关机/复位定时器（软件关不掉），
#     属已知边界，建议短按。
mkdir -p /etc/systemd/logind.conf.d
cat > /etc/systemd/logind.conf.d/90-powerkey.conf << 'LOGIND'
[Login]
HandlePowerKey=ignore
HandlePowerKeyLongPress=ignore
HandleSuspendKey=ignore
HandleHibernateKey=ignore
HandleLidSwitch=ignore
LOGIND


# ---- 禁止 USB 自动挂起（dwc2 hibernation 修复的运行时兜底） ----
# 背景见 docs/92-USB休眠与更早门禁.md。cmdline 已经加了
#   usbcore.autosuspend=-1 dwc2.power_down=0
# 这里再在系统侧钉一遍，双保险（cmdline 优先，此处只是运行期兜底/可现场调整）。
cat > /usr/local/sbin/usb-no-autosuspend << 'USBPF'
#!/bin/bash
# 禁止 USB 设备自动挂起：避免根 hub autosuspend 触发 dwc2 的 hibernation，
# 一旦进入 hibernation，0x101c0000 整块寄存器读回 0、写入被丢弃、端口再也回不来。
echo -1 > /sys/module/usbcore/parameters/autosuspend 2>/dev/null
for d in /sys/bus/usb/devices/usb*; do
    [ -d "$d/power" ] || continue
    echo on > "$d/power/control" 2>/dev/null
done
exit 0
USBPF
chmod +x /usr/local/sbin/usb-no-autosuspend

cat > /etc/systemd/system/usb-no-autosuspend.service << 'USBSVC'
[Unit]
Description=USB: disable autosuspend
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/usb-no-autosuspend
[Install]
WantedBy=multi-user.target
USBSVC
systemctl enable usb-no-autosuspend.service 2>/dev/null || true


# ---- 网口迟到初始化 + 自愈网络守护 ----
# 实测时间线：
#   * emac =y 内建时，eth0 在启动早期就存在 → PID1 在 4~6s 的 manager_preset_all
#     阶段硬卡死。改 =m 后由 udev 在 9.4s 自动加载，能正常进 login。
#   * eth0 up、静态 IP + 网关 ping 通，但 RX errors 持续增长。
#   * 连续运行约 40 分钟后出现
#       [2393.387] speed 4294967295 not supported   ← phydev->speed = SPEED_UNKNOWN
#       [2393.392] eth0: Link is Down               ← PHY 真的掉了链，不是 ICMP 丢包
#       [2397.497] eth0: Link is Up - 100Mbps/Full  ← 4 秒后自己回来
#       [2436.168] 又一次 Down → Up
#     说明链路本身在 flapping（phy_stop/phy_start 时 speed 被置为 SPEED_UNKNOWN，
#     arc_emac_adjust_link 见 speed 变化就调 set_mac_speed(0xFFFFFFFF) → 打这行错，
#     本身只是噪音，但它是"链路掉过"的铁证）。
#   * 那时 `ip -br addr` 显示 eth0 = 192.168.0.104/24 metric 1024 →
#     **DHCP 其实是能用的**（先前"DHCP 完全无应答"是链路质量差时的假象）。
#     但 ISC dhclient 在链路 down 时会执行 dhclient-script 把地址撤掉，
#     于是每次 flap 都变成"彻底没 IP" → 只能靠串口救。
# 做法：
#   1) blacklist 掉模块，让 udev 不再早期自动加载（彻底避开卡死窗口）；
#   2) 一个常驻守护进程 emac-netd.sh：上模块 → 拉起链路 → 配 IP（先 DHCP，
#      连败 3 次就锁死用静态）→ 监视 carrier，掉了就自己重启链路；
#      不依赖 dhclient 常驻，所以 flap 后能自动恢复，不用再插串口。
mkdir -p /etc/modprobe.d
cat > /etc/modprobe.d/emac-late.conf << 'EMACMOD'
# 禁止 udev 按设备别名自动加载网口驱动，
# 改由 emac-net.service 在系统启动完成后再 modprobe（避开 PID1 早期卡死窗口）。
blacklist emac_rockchip
blacklist arc_emac
EMACMOD

cat > /etc/emac-net.conf << 'EMACCONF'
# emac-net.service 的运行参数。改完 systemctl restart emac-net 就生效，不用重编内核。
#
# 网口现在是标准的「DTB + 驱动」方式：
#   * DTS 里 phy0 带 realtek,rmii-slave / realtek,rmii-rx-offset，&emac 带
#     local-mac-address；内核 realtek.c 在每次 ip link up（.config_aneg）先 BMCR
#     复位、再写 RMSR=0x1F4A；RMII 时钟方向与采样相位全部由 DTB 决定。
#   * 这个守护不碰任何 PHY 寄存器，不装 python，只做三件事：
#     modprobe -> 把 eth0 拉起来 -> 配 IP/DNS，并在长断链后重启一次链路。
#     重启链路是安全的：下次 up 时驱动会自己复位 + 重写。
DHCP_TRY=1
STATIC_IP=192.168.0.88
STATIC_MASK=24
STATIC_GW=192.168.0.254
DNS1=223.5.5.5
DNS2=223.6.6.6

# 开机等 carrier 的上限（秒）。本板实测 30s 上下才 Link Up（历史镜像 38.5s），
# 给到 45s。别在这里过早 down/up：那会把还在自协商的 PHY 打断。
BOOT_WAIT=45

# 运行期链路连续断开多久才动手（秒）。小于这个数只记日志：
# 拔插网线、对端重启都会短暂掉链，一掉就 down/up 会打断 ANEG。
DOWN_RECOVER_SEC=60

# 轮询周期。前 60 秒（TICK<=30）用 2 秒粒度，把"carrier 0->1"这个时刻抓准；
# 之后 30 秒一轮，只读一次 sysfs（read 是内建命令，零 fork）。
LOOP_SEC=30
EMACCONF

cat > /usr/local/sbin/emac-netd.sh << 'EMACD'
#!/bin/sh
# 网口(RTL8201FN) 常驻守护：modprobe / 拉起链路 / 配 IP / 配 DNS / 长断链重启
#
#收敛成普通盒子的做法 —— DTB 声明 + 驱动执行。
#   本脚本不再读写任何 PHY 寄存器，也不需要 python3 / mdio-scan：
#     * RMII 主从、RX 采样相位 = DTS 的两个 realtek,rmii-* 属性；
#     * 写入时机 = realtek.c 的 .config_aneg（每次 ip link up，EMAC 时钟已输出），
#       且写之前先 BMCR 复位，所以每次 down/up 都是一次干净的重配；
#     * 掉链、warm reboot 继承坏状态，都由驱动那条路径自愈。
#   这里只负责"系统层面"的事：模块、链路、地址、DNS，以及卡死时重启一次链路。
CFG=/etc/emac-net.conf
[ -f "$CFG" ] && . "$CFG"
: "${DHCP_TRY:=1}"
: "${STATIC_IP:=192.168.0.88}"
: "${STATIC_MASK:=24}"
: "${STATIC_GW:=192.168.0.254}"
: "${DNS1:=223.5.5.5}"
: "${DNS2:=223.6.6.6}"
: "${BOOT_WAIT:=45}"
: "${DOWN_RECOVER_SEC:=60}"
: "${LOOP_SEC:=30}"

IPCMD=/usr/sbin/ip
[ -x "$IPCMD" ] || IPCMD=/bin/ip
[ -x "$IPCMD" ] || IPCMD=ip

log() { echo "emac-netd: $*" > /dev/kmsg 2>/dev/null || true; }

has_ip() { $IPCMD -4 addr show eth0 2>/dev/null | grep -q " inet "; }

wait_eth0() {
  i=0
  while [ ! -d /sys/class/net/eth0 ] && [ $i -lt 15 ]; do i=$((i+1)); sleep 1; done
  [ -d /sys/class/net/eth0 ]
}

load_mod() {
  log "modprobe emac_rockchip"
  modprobe emac_rockchip 2>/dev/null || modprobe arc_emac 2>/dev/null || true
}

link_cycle() {
  # 只做链路层面的事：down 之后 up，驱动会在下一次 ip link up 里
  # 先 BMCR 复位、再按 DTB 重写 RMSR，不需要用户态关心寄存器。
  $IPCMD link set eth0 down 2>/dev/null || true
  sleep 2
  $IPCMD link set eth0 up 2>/dev/null || true
}

wait_carrier() {
  _lim=${1:-15}
  w=0
  while [ $w -lt "$_lim" ]; do
    _c=""; read -r _c < /sys/class/net/eth0/carrier 2>/dev/null || _c=""
    [ "$_c" = "1" ] && return 0
    w=$((w+1)); sleep 1
  done
  return 1
}

fix_dns() {
  # DHCP 成功时保留路由器下发的 DNS；只有静态回落才写公共 DNS。
  # Ubuntu Base 的 /etc/resolv.conf 是指向已 mask 的 systemd-resolved 的悬空
  # 符号链接，直接重定向会 ENOENT，所以先删链接再建普通文件。
  if [ "${DHCP_OK:-0}" = "1" ] && grep -q '^nameserver' /etc/resolv.conf 2>/dev/null; then
    _cur=$(awk '/^nameserver/{print $2; exit}' /etc/resolv.conf 2>/dev/null)
    if [ "$_cur" != "${DNS_LOGGED:-}" ]; then
      log "keep DHCP nameserver $_cur"
      DNS_LOGGED="$_cur"
    fi
    return 0
  fi
  if ! grep -q "$DNS1" /etc/resolv.conf 2>/dev/null; then
    rm -f /etc/resolv.conf
    { echo "nameserver $DNS1"; echo "nameserver $DNS2"; } > /etc/resolv.conf 2>/dev/null || true
    log "resolv.conf -> $DNS1 $DNS2"
  fi
}

DHCP_LOG=/tmp/dhclient-run.log

dhcp_reason() { tail -3 "$DHCP_LOG" 2>/dev/null | tr '\n' ' '; }

dhcp_run() {
  # 用法：dhcp_run <最多等几秒>；返回 dhclient 退出码，124 表示被我们掐掉
  # ISC dhclient 4.4.1 没有 -t（那是 dhcpcd 的参数），加了会 "Unknown command: -t"
  # 立刻退 1、一个包都不发。只能用 -1 加 shell 计时兜底。
  rm -f "$DHCP_LOG"
  /usr/sbin/dhclient -4 -1 -q eth0 >"$DHCP_LOG" 2>&1 &
  _dp=$!
  _n=0
  while kill -0 "$_dp" 2>/dev/null && [ $_n -lt "$1" ]; do
    _n=$((_n+1)); sleep 1
  done
  if kill -0 "$_dp" 2>/dev/null; then
    kill "$_dp" 2>/dev/null; sleep 1; kill -9 "$_dp" 2>/dev/null
    wait "$_dp" 2>/dev/null
    echo "dhclient 超过 $1 秒未返回，已终止" >> "$DHCP_LOG" 2>/dev/null
    return 124
  fi
  wait "$_dp"
  return $?
}

try_dhcp() {
  wait_carrier 15 || { log "carrier never 1, skip dhclient"; return 1; }
  sleep 3
  mkdir -p /var/lib/dhcp 2>/dev/null || true
  log "dhclient try"
  if dhcp_run 15 && has_ip; then
    DHCP_OK=1
    log "dhcp ok: $($IPCMD -4 -br addr show eth0 2>/dev/null)"
    return 0
  fi
  log "dhclient failed: $(dhcp_reason)"
  return 1
}

ensure_ip() {
  DHCP_FAIL=0
  if [ "${DHCP_TRY:-1}" = "1" ]; then
    try_dhcp && return 0
    sleep 5
    if try_dhcp; then DHCP_FAIL=0; return 0; fi
    DHCP_FAIL=$((DHCP_FAIL+1))
    log "dhclient failed $DHCP_FAIL/2"
  fi
  has_ip && return 0
  log "fallback static $STATIC_IP/$STATIC_MASK gw $STATIC_GW"
  $IPCMD -4 addr add "$STATIC_IP/$STATIC_MASK" dev eth0 2>/dev/null || true
  $IPCMD -4 route replace default via "$STATIC_GW" dev eth0 2>/dev/null || true
  has_ip
}

# 清掉可能残留的常驻 dhclient：它会在链路 down 时把地址撤掉（历史踩过的坑）
pkill -f "dhclient.*eth0" 2>/dev/null || true

[ -d /sys/class/net/eth0 ] || { load_mod; wait_eth0; }

# 拉起链路。DTB 里 local-mac-address 由驱动在 register_netdev 时生效，
# 这里不碰 MAC，也不碰 PHY 寄存器。
$IPCMD link set eth0 up 2>/dev/null || true

# 开机首轮：安静等 carrier（本板 30s 上下才 Link Up，给到 BOOT_WAIT）。
# 等不到才重启一次链路 —— 重启后驱动会复位 PHY 并按 DTB 重写，是安全的自愈。
if ! wait_carrier "$BOOT_WAIT"; then
  log "no carrier after ${BOOT_WAIT}s, reset link once"
  link_cycle
  wait_carrier 25 >/dev/null 2>&1 || true
fi

DHCP_FAIL=0
DHCP_OK=0
DOWN_SEC=0
RECOVER_AT=$DOWN_RECOVER_SEC
TICK=0

while :; do
  TICK=$((TICK+1))
  if [ $TICK -le 30 ]; then _iv=2; else _iv=$LOOP_SEC; fi

  if [ ! -d /sys/class/net/eth0 ]; then
    load_mod
    wait_eth0
    $IPCMD link set eth0 up 2>/dev/null || true
  fi

  C=""
  read -r C < /sys/class/net/eth0/carrier 2>/dev/null || C=""

  if [ "$C" = "1" ]; then
    DOWN_SEC=0
    RECOVER_AT=$DOWN_RECOVER_SEC
    if ! has_ip; then
      log "eth0 no IPv4, configuring"
      ensure_ip
      fix_dns          # 刚配完立刻写 DNS，别等下一轮
    fi
    # 租约续期。dhclient -1 拿完就退，不常驻，所以隔一段时间主动续一次；
    # 续期失败不动已配好的地址。 x 30 秒 = 20 分钟，远小于租约一半。
    if [ "$DHCP_OK" = "1" ] && [ $((TICK % 40)) -eq 0 ]; then
      if dhcp_run 15; then
        log "dhcp lease renewed"
      else
        log "dhcp renew failed (keep addr): $(dhcp_reason)"
      fi
    fi
  else
    DOWN_SEC=$((DOWN_SEC + _iv))
    # 每 30 秒记一条，别每轮刷 dmesg
    if [ $((DOWN_SEC % 30)) -lt "$_iv" ]; then
      log "carrier=${C:-?} down ${DOWN_SEC}s"
    fi
    # 动手间隔递减（60s → 120 → 240 → 480 → 600 封顶）：
    # 网线拔着的时候频繁重启链路没有意义，只会刷 dmesg。
    if [ "$DOWN_SEC" -ge "$RECOVER_AT" ]; then
      log "link down ${DOWN_SEC}s (threshold ${RECOVER_AT}s), reset eth0 (driver rewrites PHY)"
      link_cycle
      wait_carrier 25 >/dev/null 2>&1 || true
      DOWN_SEC=0
      RECOVER_AT=$((RECOVER_AT * 2))
      [ "$RECOVER_AT" -gt 600 ] && RECOVER_AT=600
    fi
  fi

  sleep "$_iv"
done
EMACD
chmod 755 /usr/local/sbin/emac-netd.sh

cat > /etc/systemd/system/emac-net.service << 'EMACUNIT'
[Unit]
Description=Rockchip EMAC (RTL8201FN) link bring-up and address configuration
Documentation=file:///etc/emac-net.conf
After=local-fs.target
Wants=local-fs.target
Before=network-online.target

[Service]
Type=simple
ExecStart=/usr/local/sbin/emac-netd.sh
Restart=always
RestartSec=10
# 不往串口写：115200 的 ttyS2 上一条日志能阻塞几毫秒，守护一天的日志会排队。
# 要看历史用 journalctl -u emac-net -b，或 dmesg（log 仍写 /dev/kmsg）。
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EMACUNIT

systemctl enable emac-net.service 2>/dev/null || true
if [ -L /etc/systemd/system/multi-user.target.wants/emac-net.service ]; then
  echo "✅ emac-net.service 已启用（modprobe + 配 IP + 配 DNS）"
else
  mkdir -p /etc/systemd/system/multi-user.target.wants
  ln -snf /etc/systemd/system/emac-net.service /etc/systemd/system/multi-user.target.wants/emac-net.service
  echo "✅ emac-net.service 已启用（手工建符号链接兜底）"
fi

if [ "${DISTRO}" = "ubuntu" ]; then
  systemctl enable systemd-resolved 2>/dev/null || true
  mkdir -p /etc/systemd/resolved.conf.d
  cat > /etc/systemd/resolved.conf.d/99-dns.conf << 'DNS'
[Resolve]
DNS=223.5.5.5 223.6.6.6
FallbackDNS=119.29.29.29 1.1.1.1
DNS
else
  cat > /etc/resolv.conf << 'RESOLV'
nameserver 223.5.5.5
nameserver 223.6.6.6
RESOLV
fi

cat > /etc/systemd/timesyncd.conf << 'NTP'
[Time]
NTP=ntp.aliyun.com ntp.tencent.com cn.pool.ntp.org
NTP

apt-get autoremove -y --purge
apt-get clean
rm -rf /var/tmp/* /tmp/* /root/.cache 2>/dev/null || true
rm -rf /usr/share/doc /usr/share/man /usr/share/info /usr/share/lintian /usr/share/groff 2>/dev/null || true
find /usr/lib -name '__pycache__' -type d -exec rm -rf {} + 2>/dev/null || true
find /usr/lib -name '*.pyc' -delete 2>/dev/null || true
rm -rf /usr/share/consolefonts /usr/share/keymaps 2>/dev/null || true
rm -f /etc/udev/hwdb.bin 2>/dev/null || true

if [ "${MINIMAL_MODE:-no}" = "yes" ]; then
    # 注意：net-tools / ethtool 不在 purge 列表里。
    # 它们被 CWNAS 用来读网卡信息，purge 掉会导致"网卡信息无法获取"。
    apt-get purge -y htop bash-completion rsyslog 2>/dev/null || true
    rm -rf /usr/share/bash-completion 2>/dev/null || true
fi

if [ -d /lib/modules ] && [ -n "$(ls -A /lib/modules 2>/dev/null)" ]; then
  depmod -a 2>/dev/null || true
fi

find /root -mindepth 1 -maxdepth 1 \
    ! -name '.bashrc' ! -name '.profile' ! -name '.bash_logout' \
    ! -name '.cache' ! -name '.local' -exec rm -rf {} + 2>/dev/null || true
find /tmp  -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
find /home -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true

# ---- 串口优先，默认屏蔽网络栈（实测）----
# 现象（debug 日志）：
#   systemd-resolved.service 起来了，但永远不 acquire "org.freedesktop.resolve1"，
#   于是 network.target 永远完不成 →
#   systemd-user-sessions.service 被压住 →
#   serial-getty@ttyS2.service 被压住 →
#   屏幕永远不出 login:（这就是当时"卡住"的真正原因）。
# 做法：默认整条网络栈 mask 掉，刷机即得 login:。
# 要用网络时把 SERIAL_ONLY 设成 no 再构建，或在跑起来的系统里执行撤销：
#   rm -f /etc/systemd/system/systemd-resolved.service \
#         /etc/systemd/system/NetworkManager.service \
#         /etc/systemd/system/networking.service \
#         /etc/systemd/system/wpa_supplicant.service
#   systemctl daemon-reload
SERIAL_ONLY="${SERIAL_ONLY:-yes}"
if [ "${SERIAL_ONLY}" = "yes" ]; then
  # 先走 systemctl（脚本开头已 export SYSTEMD_OFFLINE=1，chroot 内可离线生效）
  # 补两个：
  #   systemd-networkd            Ubuntu Base 里默认 enable，会常驻约 3MB；
  #                               没有 .network 文件时它不配接口，但会和我们的
  #                               emac-netd.sh 抢 eth0 的 up/down，属于隐患。
  #   systemd-networkd-wait-online 会拖长启动（等一个永远不来的"网络就绪"）。
  #   另外 getty@tty1 在无显示器的盒子上没有意义，白占一个 agetty（约 1MB）。
  #补 NetworkManager-wait-online。
  #   实机 systemctl --failed 上有一条 NetworkManager-wait-online.service failed：
  #   NetworkManager 本身已经被 mask 了，但它这个"等网络就绪"的单元仍是 enabled，
  #   开机等一个永远不来的就绪信号，超时后报 failed。没有功能影响，但每次开机
  #   都留一条失败记录，排查别的故障时容易被误认。一并 mask。
  systemctl mask systemd-resolved.service NetworkManager.service networking.service \
                 wpa_supplicant.service systemd-networkd.service \
                 systemd-networkd.socket systemd-networkd-wait-online.service \
                 NetworkManager-wait-online.service 2>/dev/null || true
  # getty@tty1 **不许**再进掩码列表。实机结果是
  #   `Loaded: masked (Reason: Unit getty@tty1.service is masked.)`
  #   → HDMI 上只有一个光标、键盘敲什么都没进程读 → "键鼠不能用"。
  #   原因是前面 enable 了，随后这段 SERIAL_ONLY 又把它 link 到 /dev/null。
  #   要让屏幕能登录，tty1 的 agetty 必须真的跑起来。
  # 兜底：systemctl 在 chroot 里万一降级失败，就直接手工建符号链接，保证一定落盘
  for u in systemd-resolved NetworkManager networking wpa_supplicant \
           systemd-networkd systemd-networkd.socket systemd-networkd-wait-online \
           NetworkManager-wait-online; do
    # 注意：socket 单元不能补 .service 后缀，否则会造出 systemd-networkd.socket.service
    case "$u" in
      *.socket) UNIT="$u" ;;
      *)        UNIT="${u}.service" ;;
    esac
    if [ ! -L "/etc/systemd/system/${UNIT}" ]; then
      mkdir -p /etc/systemd/system
      ln -snf /dev/null "/etc/systemd/system/${UNIT}" 2>/dev/null || true
    fi
    if [ -L "/etc/systemd/system/${UNIT}" ]; then
      echo "   masked: ${UNIT} -> $(readlink /etc/systemd/system/${UNIT})"
    else
      echo "❌ 无法 mask ${UNIT}（构建产物可能仍会卡在 network.target）"
    fi
  done
  echo "✅ SERIAL_ONLY=yes：已 mask 网络栈（systemd-resolved / NetworkManager / networking / wpa_supplicant / systemd-networkd）；tty1 的 agetty 保留（此后屏幕要能登录）"
else
  echo "ℹ️  SERIAL_ONLY=no：保留网络栈（若 systemd-resolved 不 ready，串口 getty 会被压住）"
fi

# ---- 不论文本怎么走，最后都把 tty1 的 agetty 落到"真的会跑"的状态 ----
# ① 若历史构建留下 getty@tty1 -> /dev/null 的掩码链接，先删掉；
# ② unmask 一遍（幂等）；③ enable 进 getty.target.wants。
# 判据（实机上要看得到）：systemctl status getty@tty1 => enabled / active (running)。
if [ -L /etc/systemd/system/getty@tty1.service ]; then
  rm -f /etc/systemd/system/getty@tty1.service
fi
systemctl unmask getty@tty1.service 2>/dev/null || true
systemctl enable getty@tty1.service 2>/dev/null \
  || ln -sf /lib/systemd/system/getty@.service /etc/systemd/system/getty.target.wants/getty@tty1.service 2>/dev/null || true
if [ -L /etc/systemd/system/getty.target.wants/getty@tty1.service ]; then
  echo "✅ getty@tty1 -> $(readlink /etc/systemd/system/getty.target.wants/getty@tty1.service)"
else
  echo "❌ getty@tty1 没有 enable 成功（屏幕将没有登录口）"
fi

echo "========== 审计 =========="
echo "DISTRO=$DISTRO CODENAME=$CODENAME"
cat /etc/apt/sources.list 2>/dev/null || cat /etc/apt/sources.list.d/ubuntu.sources 2>/dev/null
iptables --version 2>/dev/null | grep -q legacy || { echo "❌ iptables 非 legacy"; exit 1; }
[ -f /etc/firstboot-pwd.txt ] || { echo "❌ 密码文件缺失"; exit 1; }
systemctl is-enabled firstboot-password.service >/dev/null 2>&1 || { echo "❌ 服务未启用"; exit 1; }
echo "✅ 审计通过"

# ---------- 网口不再需要用户态 PHY 工具 ----------
# 曾在镜像里放一份 mdio-scan 做兜底；收敛成「DTB + 驱动」，
# RMSR 的写入完全由 realtek.c 在 .config_aneg 里完成，用户态一个寄存器都不碰。
# 所以 /usr/local/bin/mdio-scan 不再打进 rootfs，python3 也不再是网口依赖
# （仍保留在 PKGS 里，是因为 CWNAS 这类 NAS 面板的脚本需要它）。
# 排查用的原始工具还在仓库 tools/mdio_scan.py，需要时单独拷进设备即可，
# 但不要做成开机脚本：驱动持有 MDIO 总线时直写 /dev/mem 会和驱动抢同一组寄存器。
echo "✅ 网口为 DTB + 驱动方式（rootfs 不含 mdio-scan）"
