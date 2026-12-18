# RK3188 aDesk-STD-200H-s — 主线 Linux 在线编译工程（规范版）

盒子硬件：4×Cortex-A9 / 1GB DDR3 / 4GB eMMC / 6×USB2.0（末口 OTG）/ 百兆网口（RTL8201F）/
HDMI（MS7210 做 RGB→TMDS）/ 模拟音频（ES8316）/ 三个按键（burn、reset、power）/
RK808-B 电源管理 / FE2.1 USB Hub。无 WiFi 芯片。

产物只有两件：`boot.img`（纯内核 + dtb，无 ramdisk）和 `rootfs.img`（Ubuntu Base 22.04 armhf，2GB ext4）。
用 `parameter.txt` 交给 loader，按分区刷入即可。

## 目录

```
.github/workflows/build.yml   在线编译：内核 → boot.img → rootfs.img → zip
kernel/configs/3188_defconfig 来自 Armbian 21.05 rk3188 镜像的 config-5.10.27-rk3188（原样）
kernel/dts/rk3188-adesk-std-200h-s.dts   板级设备树（按原厂加载顺序组织）
kernel/patches/               板级驱动补丁
  0001-board-platform.patch    RTL8201F PHY / ARC EMAC / RK8xx MFD / 电源键 / dwc2
  0002-audio-es8316-i2s.patch  ES8316 + Rockchip I2S
  0003-hdmi-ms7210.patch       MS7210 RGB→HDMI 发送器驱动
  0004-hdmi-tx-stability.patch MS7210 CTS 判稳 + 四轮重试（hdmi_stable 开关控制）
build_rootfs.sh                rootfs.img 构建入口（建镜像 → 挂载 → chroot → 装模块 → 审计）
rootfs/common.sh              公用层：下载校验、qemu-arm 仿真、挂载、发货前审计
rootfs/rootfs_inner.sh        chroot 内的全部配置：基础包、串口/网络、看门狗，
                              以及性能与内存调优（governor/IO 调度/IRQ 亲和/zram/日志）
flash/parameter.txt           主刷参数（root=/dev/mmcblk1p1）
flash/parameter-shell.txt     救援参数（init=/bin/sh，系统起不来时用）
docs/原厂加载顺序.md          原厂 TTL 跑马的驱动顺序 → 本树节点/驱动的对照表
docs/性能与内存优化.md        每一项调优的取值、理由、怎么撤
```

## 五个用户自选项（编译前在 Actions 页面勾选）

| 开关 | 默认 | 作用 | 实现方式 |
|---|---|---|---|
| `mali400` | 开 | Mali-400 GPU（lima） | `CONFIG_DRM_LIMA` + DTS `&gpu` |
| `hantro` | 开 | H.264 硬解（vpu） | `CONFIG_VIDEO_HANTRO=m` + `_ROCKCHIP=y`，模块 `hantro-vpu.ko` 烘进 rootfs 并开机加载 |
| `hdmi_stable` | 开 | ms7210 显示稳定性（CTS 判稳 + 四轮重试） | 是否打 `0004` 补丁 |
| `cpu_max_mhz` | `full` | CPU 最高档：full / 1608 / 1416 / 1200 / 1008 | 板级 DTS 里 `/delete-node/` 删 OPP 高档 |
| `cpu_governor` | `performance` | 调频策略：performance（性能版）/ ondemand（折中）/ powersave（省电版） | rootfs 写 `/etc/cpu-governor.conf` + `cpu-governor.service` |

性能版与省电版用的**是同一份内核**：三个 governor 在 `.config` 里都是 `=y`，产物差别只在 rootfs 里的一个配置文件和包名（`rk3188-linux-<档位>-<策略>.zip`）。板上想临时换策略：

```sh
sed -i 's/^GOV=.*/GOV=powersave/' /etc/cpu-governor.conf && systemctl restart cpu-governor
```

`cpu_max_mhz` 走设备树而不是运行时写 `scaling_max_freq`：频率表里根本没有高挡，
cpufreq-dt 就不会选它，`vdd_arm` 也不会走到对应电压，重启后不会"自己升回去"。

## 与原版教程不同的四处（都是实机踩出来的）

1. **`root=/dev/mmcblk1p1`**，不是教程的 `mmcblk0p1`。本机 eMMC 挂在 dw-mci 上，
   主线只枚举出 `mmcblk1`（另有 boot0/boot1），写 `mmcblk0p1` 会 `unknown-block(0,0)`。
2. **必须显式打开 `CONFIG_PARTITION_ADVANCED` + `CONFIG_CMDLINE_PARTITION`**（6.12 已没有
   旧教程里那个 `CONFIG_OF_PARTITION`，写它会当场判失败）。
   教程那版 `config-5.10.27-rk3188` 里只有老符号 `BLK_CMDLINE_PARSER=y`，
   6.12 改名了，`olddefconfig` 不会迁移；漏了就解析不到 `blkdevparts` 的分区表。
3. **硬解必须 `VIDEO_HANTRO=y` 且 `VIDEO_HANTRO_ROCKCHIP=y`**。6.12 里前者是 tristate、
   后者是 bool 且 `depends on` 前者；写成 `=m` 时那个 bool 会被 Kconfig 直接丢弃。
4. **boot.img 不带 ramdisk**（`ramdisk_size=0`），cmdline 由 `parameter.txt` 提供。
   老 loader 支持这个形态，教程也是这个形态。

## rootfs 分层（沿用原 common.sh / rootfs_inner.sh 的分工）

```
build_rootfs.sh      串流程，负责模块安装、构建戳、卸载、fsck
 └ common.sh         下载+sha256、建 ext4、qemu-arm-static、绑定挂载、发货前审计
 └ rootfs_inner.sh   chroot 内：包、串口、网络、看门狗、性能、内存
```

为什么拆开：rootfs 里凡是"写什么配置文件"的事都集中在 `rootfs_inner.sh`，
可以脱离 CI 单独验证——

```sh
TARGET_DIR=/tmp/rt DRY_RUN=1 bash rootfs/rootfs_inner.sh   # 只写文件、不打 sudo
```

调优清单与撤销方法见 `docs/性能与内存优化.md`。

## 构建

Actions → `rk3188-linux` → Run workflow，勾选五个开关，等 20~40 分钟，
下载 `rk3188-linux-<档位>-<策略>-<run编号>` 产物（zip 内部就是 `boot.img` + `rootfs.img` + parameter）。

两套对照的最省事打法：同样的 mali400/hantro/hdmi_stable，只改 `cpu_governor` 跑两次，
产物文件名自带 `-performance` / `-powersave`，刷完 `cat /etc/rk3188-build` 可核对。

## 产物在哪（Artifacts 与 Releases 都有）

一次成功构建会产出两处同样内容的 zip：

| 位置 | 名称 | 能留多久 |
|---|---|---|
| Actions → 本次 run 页面底部 Artifacts | `rk3188-linux-<档位>-<策略>-<run编号>` | 默认 90 天后过期 |
| 仓库 **Releases** 页 | tag `rk3188-<档位>-<策略>-r<run编号>` | 永久 |

Releases 的说明正文就是包内那份 `构建说明.txt` 再加 `sha256 / 大小 / commit`，
落地后可以 `sha256sum rk3188-linux-<档位>-<策略>.zip` 跟页面上的值对比，确认没下坏。

同一个 run 重跑（Re-run）会先删掉同名 release 再重建，不会因资产重名失败。
新建的 release 默认会被 GitHub 标成 latest，手上只会有一套包时正好；
同时挂多档位对照包时，想要哪一套当"推荐版"在页面上手动点一下即可。

## 刷写

1. 进 loader 模式（按住 reset 上电，或短接），用 `RKDevTool` / `upgrade_tool`；
2. `boot.img` → boot 分区（0x00008000@0x00002000）；
3. `rootfs.img` → rootfs 分区（从 24MB 起，`blkdevparts=mmcblk1:-@24M(rootfs)`）；
4. `parameter.txt` → parameter（loader 读 CMDLINE）。
   系统起不来时换成 `parameter-shell.txt`（`init=/bin/sh`），串口直接进 shell 修。

串口：UART2，115200 8N1，物理口就是板上的 TTL 排针。默认 root 密码 `root`，SSH 走 eth0。

## 已知事项

- 看门狗 `dw_wdt` 在 DTS 里打开、systemd 按 30s 喂狗；串口会有一行
  `dw_wdt 2004c000.watchdog: No valid TOPs array specified`，这是该 IP 无 TOP 表的常规告警，
  不影响计数与复位。
- 1.6GHz 档在原厂是 `suspend freq`，对多数片子属边缘档。若遇到开机初期重负载下卡死，
  先把 `cpu_max_mhz` 设成 `1416` 出一版对照。
- `CONFIG_WATCHDOG_SYSFS` 在上游默认未开，本树未改：`/sys/class/watchdog/watchdog0/` 下
  没有 `timeout/bootstatus`。要做"上次是不是看门狗复位"的验尸，需另开该符号重编。
