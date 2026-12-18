#!/bin/sh
# ============================================================
# gpu-check.sh —— 板上自查图形与硬解
#
# 输出全部是 ASCII：这块板的控制台字体是 8x16，没有中文字形，
# 任何非 ASCII 打到 tty1 都会变成一格一格的方块，反而看不清。
# （本文件的注释是中文，注释不会上屏；被人 cat 时才会看到方块，属正常。）
#
# 用法（在盒子上）：
#   cp /path/to/gpu-check.sh /tmp/ && chmod +x /tmp/gpu-check.sh && sh /tmp/gpu-check.sh
#
# 期望（mali400/hantro 都打开时）：renderD128 在、dmesg 有 lima 的 gp/pp0..pp3、
# /dev/video* 有 hantro 的解码节点、eMMC 仍 48MHz、dclk_lcdc0 仍 148.5MHz。
# ============================================================
set +e
ok()  { echo "  [ok]   $*"; }
no()  { echo "  [MISS] $*"; }
say() { echo; echo "== $* =="; }

say "kernel"
uname -a

say "/dev/dri"
ls -l /dev/dri 2>/dev/null || no "no /dev/dri at all - check DRM_ROCKCHIP first"
RENDER=0
if [ -e /dev/dri/renderD128 ]; then
    ok "renderD128 present - lima render node registered"
    RENDER=1
else
    no "no renderD128 - mali400 is off, or CONFIG_DRM_LIMA not built in"
fi

say "dmesg: lima"
dmesg | grep -i lima | tail -12
dmesg | grep -qi "lima 10090000" || no "no 'lima 10090000' in dmesg - driver did not probe"

say "dmesg: hantro / vpu"
dmesg | grep -iE "hantro|verisilicon|rk3066-vpu" | tail -8
ls /dev/video* 2>/dev/null || no "no /dev/video* - hantro not built in, or vpu power domain down"

say "clocks (must re-check after enabling mali)"
CLK=/sys/kernel/debug/clk/clk_summary
if [ -r "$CLK" ]; then
    grep -E "dclk_lcdc0|aclk_gpu|pll_gpll" "$CLK" | head -6
    echo "  -> dclk_lcdc0 must still be 148500000; aclk_gpu is 100000000 (upstream default)"
else
    no "$CLK unreadable - is DEBUG_FS on?"
fi

say "eMMC speed and irq"
dmesg | grep -m1 "Bus speed (slot"
grep -E "dw-mci:" /proc/interrupts
# eMMC 中断本该被 /usr/local/sbin/irq-affinity.sh 钉到 CPU2（mask 4）。
# 这一段就是"到底绑上没有"的现场证据：smp_affinity_list 必须是 2，
# 如果还是 0，说明 irq-affinity.service 没跑或没匹配上中断名。
for irq in $(awk '/dw-mci/ { gsub(":", "", $1); print $1 }' /proc/interrupts); do
    if [ -r "/proc/irq/$irq/smp_affinity_list" ]; then
        AFF=$(cat "/proc/irq/$irq/smp_affinity_list")
        if [ "$AFF" = "2" ]; then
            ok "irq $irq (dw-mci) affinity = $AFF (CPU2, as intended)"
        else
            no "irq $irq (dw-mci) affinity = $AFF (want 2; check irq-affinity.service)"
        fi
    else
        no "irq $irq has no smp_affinity_list"
    fi
done
systemctl is-active irq-affinity.service 2>/dev/null \
    && ok "irq-affinity.service active" \
    || no "irq-affinity.service not active - eMMC irq stays on CPU0"

say "Mesa user space"
DRI_DIR="$(ls -d /usr/lib/*-linux-gnueabihf/dri 2>/dev/null | head -1)"
if [ -n "$DRI_DIR" ] && [ -e "$DRI_DIR/lima_dri.so" ]; then
    ok "$DRI_DIR/lima_dri.so"
    if grep -aq __driDriverGetExtensions_lima "$(readlink -f "$DRI_DIR/lima_dri.so")"; then
        ok "symbol __driDriverGetExtensions_lima found"
    else
        no "lima_dri.so present but the lima entry point is missing"
    fi
else
    no "lima_dri.so missing - apt install --no-install-recommends libgl1-mesa-dri libegl1 libegl-mesa0 libgles2 libgbm1"
fi
command -v kmscube >/dev/null 2>&1 && ok "kmscube present" \
    || no "kmscube missing - apt install kmscube (needed to render)"

say "VPU capability"
command -v v4l2-ctl >/dev/null 2>&1 && v4l2-ctl --list-devices 2>/dev/null | head -14 \
    || no "v4l2-ctl missing - apt install v4l-utils"

say "verdict"
if [ "$RENDER" = 1 ]; then
    echo "  GPU: render node present - next step is kmscube, then consider raising the clock (100 -> 200/400MHz)"
else
    echo "  GPU: no render node - read the lima lines above first, do not touch clocks yet"
fi
exit 0
