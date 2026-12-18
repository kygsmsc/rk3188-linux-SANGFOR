#!/bin/bash
# =============================================================================
# rootfs/rootfs_inner.sh — 在 chroot 里执行的全部 rootfs 配置
#
# 参考原 common.sh / rootfs_inner.sh 的分工：外层只负责下载、挂载、装盘，
# 系统内的"装什么包、写哪些配置文件"全部集中在这一个脚本里。
#
# 本版口径（1GB DDR3 + 4GB eMMC + 四核 A9）：
#   · 能不常驻的就不常驻（networkd 取代 NetworkManager，mask snapd/自动更新）
#   · 该占内存的地方换成压缩内存（zram lz4 swap 768M）
#   · 少写 eMMC、少攒脏页（journald volatile、dirty_ratio 收紧、commit=60）
#   · 四个核别让中断全压在 CPU0（IRQ 亲和 + performance governor）
# 每一段都可单独注释掉，不影响其它段。
#
# 本地自检（不需要 root、不碰宿主机）：
#   TARGET_DIR=/tmp/rt DRY_RUN=1 bash rootfs_inner.sh
# 只把配置文件写进 /tmp/rt 并打印会被执行的系统命令。
# =============================================================================
set -euo pipefail

R="${TARGET_DIR:-}"                 # chroot 里为空，本地自检时指向一个临时目录
DRY="${DRY_RUN:-0}"
E="$R/etc"; U="$R/usr"; S="$R/etc/systemd/system"; SH="$R/usr/local/sbin"

MIRROR="${MIRROR:-http://repo.huaweicloud.com/ubuntu-ports}"
MIRROR_FALLBACK="${MIRROR_FALLBACK:-http://ports.ubuntu.com/ubuntu-ports}"
UBUNTU_CODENAME="${UBUNTU_CODENAME:-jammy}"
HOSTNAME_T="${HOSTNAME_T:-rk3188}"
TIMEZONE="${TIMEZONE:-Asia/Shanghai}"
ROOT_PASSWORD="${ROOT_PASSWORD:-root}"
INSTALL_MESA="${INSTALL_MESA:-no}"
INSTALL_SSH="${INSTALL_SSH:-yes}"
CPU_MAX_MHZ="${CPU_MAX_MHZ:-}"      # 空 = full；非空则把 governor 的封顶对齐到该档
ZRAM_SIZE="${ZRAM_SIZE:-768M}"
GOVERNOR="${GOVERNOR:-performance}"

export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C

run() { if [ "$DRY" = "1" ]; then echo "  [dry] $*"; return 0; fi; "$@"; }

mkdir -p "$E" "$SH" "$S" "$R/etc/systemd/system.conf.d" "$R/etc/systemd/journald.conf.d" \
         "$R/etc/sysctl.d" "$R/etc/udev/rules.d" "$R/etc/tmpfiles.d" "$R/etc/apt" "$R/tmp"

echo "===== 1. 身份与 fstab ====="
printf '%s\n' "$HOSTNAME_T" > "$E/hostname"
cat > "$E/hosts" <<'EOF'
127.0.0.1       localhost
127.0.1.1       rk3188
::1             localhost ip6-localhost ip6-loopback
EOF

# 根分区固定 mmcblk1p1（本机 eMMC 枚举名，写 mmcblk0p1 会 unknown-block(0,0)）
# commit=60：默认 5s 一次回写日志，1GB 机器上频繁刷 eMMC 会带来周期性顿感
# /dev/shm 限 64M：默认 50% RAM（约 480M），被 shm 吃满时 page cache 被挤干
# /tmp 不挂 tmpfs：装机脚本把安装包全丢 /tmp，64M 秒满报 No space left
cat > "$E/fstab" <<'EOF'
/dev/mmcblk1p1  /        ext4   noatime,commit=60,errors=remount-ro  0 1
proc            /proc    proc   defaults                            0 0
sysfs           /sys     sysfs  defaults                            0 0
devtmpfs        /dev     devtmpfs mode=0755,nosuid                  0 0
tmpfs           /dev/shm tmpfs  defaults,size=64M,nosuid,nodev      0 0
EOF
mkdir -p "$R/tmp"; chmod 1777 "$R/tmp" 2>/dev/null || true

echo "===== 2. apt 源与基础包 ====="
cat > "$E/apt/sources.list" <<EOF
deb ${MIRROR} ${UBUNTU_CODENAME} main restricted universe multiverse
deb ${MIRROR} ${UBUNTU_CODENAME}-updates main restricted universe multiverse
deb ${MIRROR} ${UBUNTU_CODENAME}-security main restricted universe multiverse
EOF
# 国内源超时就换官方源重来一次，两条源不同时留着（避免 apt 双倍索引时间）
if ! run apt-get update -qq; then
  echo "  ⚠️ 主源更新失败，改官方源重试"
  cat > "$E/apt/sources.list" <<EOF
deb ${MIRROR_FALLBACK} ${UBUNTU_CODENAME} main restricted universe multiverse
deb ${MIRROR_FALLBACK} ${UBUNTU_CODENAME}-updates main restricted universe multiverse
deb ${MIRROR_FALLBACK} ${UBUNTU_CODENAME}-security main restricted universe multiverse
EOF
  run apt-get update -qq || echo "  ⚠️ 官方源更新也失败（离线构建）"
fi

# 包清单：只留"没有它就不完整"的
#   kmod       缺了就没有 /sbin/modprobe，kmod-static-nodes 报 EXEC 失败，depmod 也跑不了
#   ethtool/net-tools  面板类程序读速率/双工走它们，Ubuntu Base 不带
#   alsa-utils  aplay/amixer，音频验收要用
#   i2c-tools gpiod  i2cget/i2cset、gpioset 现场调试要用
# 刻意不装：NetworkManager / ifupdown（走 systemd-networkd，省 ~20MB RSS 与一堆常驻进程）
#           rsyslog（与 journald 重复，还双写一份到 eMMC）
#           bash-completion（无人值守设备用不上）
PKGS="systemd systemd-sysv dbus udev kmod python3 procps util-linux \
      e2fsprogs ca-certificates openssh-server sudo \
      iproute2 iputils-ping ethtool net-tools wget curl vim-tiny less \
      locales tzdata usbutils alsa-utils i2c-tools gpiod"
run apt-get install -y -qq --no-install-recommends $PKGS || echo "  ⚠️ 部分包没装上（无网构建时可忽略）"

echo "===== 3. Mali-400 用户态（INSTALL_MESA=${INSTALL_MESA}）====="
# 内核 lima 只给 /dev/dri/renderD128，真正画图要靠 Mesa 的 lima_dri.so，
# armhf 的 libgl1-mesa-dri 里已经带着（与 armada-drm_dri 同一硬链接）。
case "$INSTALL_MESA" in
  yes|YES|true|TRUE|1)
    run apt-get install -y -qq --no-install-recommends \
        libgl1-mesa-dri libegl1 libegl-mesa0 libgles2 libgbm1 mesa-utils || true
    # kmscube 是"lima 真能出图"的唯一现场判据，必须烘进镜像（板上 apt 会卡）
    run apt-get install -y -qq --no-install-recommends kmscube || \
      echo "  ⚠️ kmscube 没装进去（源里没有这个包）"
    ;;
  *) echo "  → 跳过（mali400 开关关）" ;;
esac

echo "===== 4. 串口与登录 ====="
printf 'root:%s\n' "$ROOT_PASSWORD" | run chpasswd
# 物理 TTL 接 UART2（0x20064000），主线叫 ttyS2
run systemctl enable serial-getty@ttyS2.service
run systemctl enable getty@tty1.service
ln -sf /usr/share/zoneinfo/"$TIMEZONE" "$E/localtime" 2>/dev/null || true

echo "===== 5. 网络（systemd-networkd + DHCP）====="
mkdir -p "$R/etc/systemd/network" "$R/etc/systemd/resolved.conf.d"
cat > "$R/etc/systemd/network/20-wired.network" <<'EOF'
[Match]
Name=eth0

[Network]
DHCP=yes
EOF
cat > "$R/etc/systemd/resolved.conf.d/20-small.conf" <<'EOF'
[Resolve]
# 1GB 机器不做本地缓存池，省几 MB；DNS 交给上游
Cache=no
EOF
run systemctl enable systemd-networkd.service
run systemctl enable systemd-resolved.service

echo "===== 6. 看门狗 ====="
# dw_wdt 在 DTS 打开；systemd 每半周期喂狗，30s 没喂就整机复位。
# udev 补一个 /dev/watchdog 链接：内核给的是 watchdog0，systemd 只认 watchdog。
cat > "$R/etc/udev/rules.d/99-watchdog.rules" <<'EOF'
KERNEL=="watchdog0", SYMLINK+="watchdog"
EOF
cat > "$R/etc/systemd/system.conf.d/50-watchdog.conf" <<'EOF'
[Manager]
RuntimeWatchdogUSec=30s
RebootWatchdogUSec=5min
EOF

echo "===== 7. 性能：CPU governor（${GOVERNOR}）====="
# 第五个编译开关：performance=性能版，powersave=省电版，ondemand=折中。
# 三种 governor 在 .config 里都是 =y，换策略只要改 /etc/cpu-governor.conf
# 再 systemctl restart cpu-governor，连 boot.img 都不用重刷。
cat > "$E/cpu-governor.conf" <<CONF
# 目标策略：performance / ondemand / powersave
# 改这一行再 systemctl restart cpu-governor 就切了，不用重刷内核
GOV=${GOVERNOR}
# 频率上限（空 = 不写 scaling_max_freq，交给 DTS 里删 OPP 决定）
CAP_MHZ=${CPU_MAX_MHZ}
CONF
cat > "$SH/cpu-governor.sh" <<'GOVSH'
#!/bin/sh
# 由 rootfs_inner.sh 生成；策略与封顶读 /etc/cpu-governor.conf
GOV=performance
CAP_MHZ=
[ -f /etc/cpu-governor.conf ] && . /etc/cpu-governor.conf
[ -n "${GOVERNOR:-}" ] && GOV="$GOVERNOR"      # 兼容写 GOVERNOR= 的写法
set +e

# cpufreq-dt 是内建驱动，正常 initcall 阶段就 probe 完；留 10s 退避窗口
i=0
while [ $i -lt 40 ]; do
    [ -r /sys/devices/system/cpu/cpu0/cpufreq/scaling_available_governors ] && break
    i=$((i+1)); sleep 0.25
done

# governor 若配成 =m，列表里看不到它，先 modprobe 再看
modprobe "cpufreq_${GOV}" 2>/dev/null
AVAIL=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_available_governors 2>/dev/null)
[ -n "$AVAIL" ] || AVAIL=$(cat /sys/devices/system/cpu/cpu*/cpufreq/scaling_available_governors 2>/dev/null | head -1)

# 目标不可用时按 performance -> ondemand 退；三个都没有就别瞎写，报一声退出
OK=0
for g in $GOV performance ondemand; do
    case " $AVAIL " in
        *" $g "*)
            [ "$g" != "$GOV" ] && echo "cpu-governor: $GOV 不可用(可用: $AVAIL)，退回 $g" > /dev/kmsg
            GOV="$g"; OK=1; break ;;
    esac
done
if [ "$OK" = 0 ]; then
    echo "cpu-governor: 没有可用 governor(可用: ${AVAIL:-空})，保持内核默认" > /dev/kmsg
    exit 0
fi

for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
    [ -w "$f" ] || continue
    echo "$GOV" > "$f" 2>/dev/null
done

if [ -n "$CAP_MHZ" ]; then
    for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_max_freq; do
        echo $((CAP_MHZ * 1000)) > "$f" 2>/dev/null
    done
fi

echo "cpu-governor: gov=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null) avail=${AVAIL:-?} cur=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq 2>/dev/null)" > /dev/kmsg
exit 0
GOVSH
chmod 755 "$SH/cpu-governor.sh"
cat > "$S/cpu-governor.service" <<'EOF'
[Unit]
Description=Set cpufreq governor
After=local-fs.target
DefaultDependencies=yes

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/cpu-governor.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
run systemctl enable cpu-governor.service

echo "===== 8. 性能：IO 调度与预读 ====="
# eMMC 是唯一持久存储，多队列排序在单卡无并发时只有开销：调度改 none。
# 预读 512KB：小文件读不至于过度预取，顺序读也够。
cat > "$R/etc/udev/rules.d/99-io-sched.rules" <<'EOF'
ACTION=="add|change", KERNEL=="mmcblk*", ATTR{queue/scheduler}="none", ATTR{queue/read_ahead_kb}="512"
EOF

echo "===== 9. 性能：中断亲和 ====="
# 四个核共用一条 GIC，内核默认把所有 SPI 都投 CPU0：网口/eMMC/USB 的中断
# 连同 softirq 全挤在一个核上。按 /proc/interrupts 里的设备名反查编号（每次
# 启动编号会变，不能写死），摊到 CPU1/2/3；任何一步失败直接放过。
cat > "$SH/irq-affinity.sh" <<'EOF'
#!/bin/sh
set +e
assign() {
    pat="$1"; mask="$2"
    for irq in $(awk -v p="$pat" '/^ *[0-9]+:/ { if ($0 ~ p) { gsub(":","",$1); print $1 } }' /proc/interrupts); do
        [ -r "/proc/irq/$irq/smp_affinity" ] || continue
        echo "$mask" > "/proc/irq/$irq/smp_affinity" 2>/dev/null
    done
}
assign "dw-mci" 4     # eMMC  -> CPU2（中断名是 dw-mci，不含 mmc）
assign "eth"    2     # 网口  -> CPU1
assign "dwc2"   8     # USB   -> CPU3
exit 0
EOF
chmod 755 "$SH/irq-affinity.sh"
cat > "$S/irq-affinity.service" <<'EOF'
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
EOF
run systemctl enable irq-affinity.service

echo "===== 10. 内存：内核参数 ====="
# dirty_ratio 默认 20%（1GB 上 200MB）：一口气攒 200MB 脏页再刷，eMMC 只有
# 几十 MB/s，攒越多刷的时候顿得越久。收紧到 10%/5%，写盘平滑。
# vfs_cache_pressure=50：dentry/inode 留久一点，反复扫目录少读元数据。
# swappiness=100：有 zram 时优先把冷页压进内存，而不是丢给 eMMC。
cat > "$E/sysctl.d/99-lowmem.conf" <<'EOF'
vm.dirty_background_ratio = 5
vm.dirty_ratio = 10
vm.vfs_cache_pressure = 50
vm.swappiness = 100
EOF

echo "===== 11. 内存：zram 交换 ====="
# 1GB DDR3 跑服务时，回收会把活跃页反复换进换出 eMMC，那就是"卡"的体感。
# zram 用压缩内存当 swap：768M 在 lz4 下通常能装 1.8~2G 数据。
# 代价是压缩占 CPU，四核 performance 有余量，拿一点换"不卡"划算。
# 不要就 `touch /etc/zram.disabled` 后重启。
cat > "$SH/zram-swap.sh" <<EOF
#!/bin/sh
SIZE="${ZRAM_SIZE}"
[ -f /etc/zram.conf ] && . /etc/zram.conf
case "\$1" in
  start)
    modprobe zram num_devices=1 2>/dev/null || exit 0
    [ -e /dev/zram0 ] || exit 0
    echo lz4 > /sys/block/zram0/comp_algorithm 2>/dev/null || true
    echo "\$SIZE" > /sys/block/zram0/disksize 2>/dev/null || exit 0
    mkswap /dev/zram0 >/dev/null 2>&1 || exit 0
    swapon -p 100 /dev/zram0 2>/dev/null || exit 0
    ;;
  stop)
    swapoff /dev/zram0 2>/dev/null || true
    echo 1 > /sys/block/zram0/reset 2>/dev/null || true
    ;;
esac
EOF
chmod 755 "$SH/zram-swap.sh"
cat > "$S/zram-swap.service" <<'EOF'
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
EOF
run systemctl enable zram-swap.service

echo "===== 12. 内存：用户态每线程池收敛 ====="
# glibc 默认按 CPU×8 开 arena，每个可涨到几十 MB；Samba/Python 这类多线程
# 服务在 1GB 上会因此多占上百 MB。钉成 2 个，代价只是锁竞争略增。
cat > "$R/etc/systemd/system.conf.d/10-malloc-arena.conf" <<'EOF'
[Manager]
DefaultEnvironment="MALLOC_ARENA_MAX=2"
EOF
grep -q '^MALLOC_ARENA_MAX=' "$E/environment" 2>/dev/null || echo 'MALLOC_ARENA_MAX=2' >> "$E/environment"

echo "===== 13. 内存：透明大页改 madvise ====="
# THP=always 在 1GB 机器上会在长跑服务里攒出 kcompactd 抖动；madvise 只让
# 明确申请的进程用，系统整体更稳。用 tmpfiles 在开机时写入，无需额外服务。
cat > "$R/etc/tmpfiles.d/10-thp.conf" <<'EOF'
w /sys/kernel/mm/transparent_hugepage/enabled - - - - madvise
EOF

echo "===== 14. 日志与磁盘占用 ====="
# eMMC 4G：日志默认 SystemMaxUse=10% 盘（约 300MB）+ 落盘 journal 很浪费，
# 而且断电一次就留一份坏 journal，下次启动要花时间收拾。改成只放内存。
mkdir -p "$R/var/lib"
cat > "$R/etc/systemd/journald.conf.d/10-volatile.conf" <<'EOF'
[Journal]
Storage=volatile
SystemMaxUse=16M
SystemMaxFileSize=4M
RuntimeMaxUse=8M
EOF
rm -rf "$R/var/log/journal"
# /tmp 落在 eMMC 上，3 天没动的残留清掉（装软件撞过空间）
cat > "$R/etc/tmpfiles.d/tmp-clean.conf" <<'EOF'
d /tmp 1777 root root 3d
EOF

echo "===== 15. 关掉开机抢 IO 的后台常驻 ====="
# snapd / 自动更新 / motd 拉取在 1GB 上纯属噪音，开机后抢 IO 与 CPU。
# 要恢复：systemctl unmask <名字>。
for u in snapd.service snapd.socket snapd.seeded.service \
         apt-daily.service apt-daily.timer apt-daily-upgrade.service apt-daily-upgrade.timer \
         unattended-upgrades.service motd-news.service motd-news.timer \
         e2scrub_all.timer e2scrub_reap.service; do
  run systemctl mask "$u" >/dev/null 2>&1 || true
done
run systemctl disable systemd-timesyncd.service 2>/dev/null || true

echo "===== 16. 手动扩盘脚本（不进启动路径）====="
# 2G 镜像刷进 4G eMMC 后，根分区还有余量；要扩就手动跑一次。
# 不写 fstab x-systemd.growfs：那会把"扩盘 + 并发写 eMMC"塞进 boot。
cat > "$SH/grow-rootfs.sh" <<'EOF'
#!/bin/sh
set -e
grow() {
  if [ -x /usr/lib/systemd/systemd-growfs ]; then
    /usr/lib/systemd/systemd-growfs /
  elif command -v resize2fs >/dev/null 2>&1; then
    resize2fs "$(findmnt -no SOURCE /)"
  else
    echo "没有 systemd-growfs / resize2fs" >&2; return 1
  fi
}
df -h / | tail -1
grow
df -h / | tail -1
EOF
chmod +x "$SH/grow-rootfs.sh"
ln -sf /usr/local/sbin/grow-rootfs.sh "$R/usr/bin/grow-rootfs" 2>/dev/null || \
  { mkdir -p "$R/usr/bin"; ln -sf /usr/local/sbin/grow-rootfs.sh "$R/usr/bin/grow-rootfs"; }

echo "===== 17. 按原厂顺序补装模块 ====="
# 原厂 TTL（见 docs/原厂加载顺序.md）：rk808 0.71s → hym8563 2.79s → es8316 2.88s
# → mali 4.89s → ipp 4.97s → vpu 5.73s。本树多数是 =y（跟着 initcall 走），
# 这里只把"万一配成 =m"的按同序补上，缺一个不影响启动。
cat > "$SH/rk3188-modorder.sh" <<'EOF'
#!/bin/sh
for m in rk808 rtc-hym8563 snd-soc-es8316 lima hantro-vpu dwmac-rk; do
    modprobe "$m" 2>/dev/null && echo "rk3188-modorder: loaded $m" > /dev/kmsg
done
exit 0
EOF
chmod +x "$SH/rk3188-modorder.sh"
cat > "$S/rk3188-modorder.service" <<'EOF'
[Unit]
Description=按原厂顺序补装可选模块
After=local-fs.target
Before=multi-user.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/rk3188-modorder.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
run systemctl enable rk3188-modorder.service

echo "===== 18. SSH（INSTALL_SSH=${INSTALL_SSH}）====="
case "$INSTALL_SSH" in
  yes|YES|true|TRUE|1)
    if run apt-get install -y -qq --no-install-recommends openssh-server; then
      sed -i 's/^#*PermitRootLogin.*/PermitRootLogin yes/' "$E/ssh/sshd_config" 2>/dev/null || true
      sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication yes/' "$E/ssh/sshd_config" 2>/dev/null || true
      run systemctl enable ssh.service
    else
      echo "  ⚠️ ssh 装不上（无网构建时可忽略，串口仍可用）"
    fi
    ;;
  *) echo "  → 跳过" ;;
esac

echo "===== 19. 收尾 ====="
run apt-get clean || true
rm -rf "$R/var/lib/apt/lists"/* 2>/dev/null || true
rm -f "$R/tmp/rootfs_inner.sh" "$R/tmp/common.sh" 2>/dev/null || true
echo "===== rootfs_inner 完成 ====="
