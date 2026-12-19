# RK3188 aDesk-STD-200H-s — 主线 Linux 在线编译工程（规范版）

盒子硬件：4×Cortex-A9 / 1GB DDR3 / 4GB eMMC / 6×USB2.0（末口 OTG）/ 百兆网口（RTL8201F）/
HDMI（MS7210 做 RGB→TMDS）/ 模拟音频（ES8316）/ 三个按键（burn、reset、power）/
RK808-B 电源管理 / FE2.1 USB Hub。无 WiFi 芯片。

产物是一个 zip：`boot.img`（纯内核 + dtb，无 ramdisk，显示 1920×1080@60）、
`boot-720p.img`（同一份内核，显示 1280×720@60，原厂实测就是这一档）、
`rootfs.img`（Ubuntu 或 Debian armhf，默认 1G ext4）、
两份板级 dtb（`dtb-1080p.dtb` / `dtb-720p.dtb`，便于核对或单换设备树），
外加 `parameter.txt` 与 `构建说明.txt`。
用 `parameter.txt` 交给 loader，按分区刷入即可；两个 boot 文件二选一，`rootfs.img` 两档通用。

## 目录

```
.github/workflows/build.yml   在线编译：内核 → boot.img → rootfs.img → zip
kernel/configs/3188_defconfig 来自 Armbian 21.05 rk3188 镜像的 config-5.10.27-rk3188（原样）
kernel/dts/rk3188-adesk-std-200h-s.dts   板级设备树（按原厂加载顺序组织）
kernel/patches/               板级驱动补丁（四个文件）
  0001-rk3188-board.patch      RTL8201F PHY / ARC EMAC / RK8xx MFD / 电源键 / dwc2
                               / ES8316 + Rockchip I2S / MS7210 RGB→HDMI（必打）
  0002-hdmi-tx-stability.patch MS7210 CTS 判稳 + 四轮重试（hdmi_stable 开关控制）
  0003-emac-rx-fix.patch       ARC EMAC 接收加固：环 128→192 / 长度校验 / 重启后对齐 BD 游标（必打）
  0004-ms7210-quiet-heartbeat.patch  心跳 dev_err→dev_dbg，login 后不再刷屏（跟随 hdmi_stable）
build_rootfs.sh               rootfs.img 一条龙（单文件三段：公用层 / --inner chroot 配置 / 外层流程）
flash/parameter.txt           主刷参数（root=/dev/mmcblk1p1）
flash/parameter-shell.txt     救援参数（init=/bin/sh，系统起不来时用）
docs/技术参考.md              原厂驱动加载顺序对照 + 性能与内存每一项的取值、理由、怎么撤
```

## 发行版与版本（都能在页面上改）

| 输入 | 默认 | 说明 |
|---|---|---|
| `distros` | `both` | `both` = Ubuntu 与 Debian 各起一个 job **并行**出包；也可只出其中一个 |
| `ubuntu_version` | `22.04.5` | `22.04.5` / `24.04.5` 精确点版本；只写 `22.04` 则取该系列最新点版本 |
| `debian_suite` | `bookworm` | `bookworm`(12) / `trixie`(13) |
| `debian_snapshot` | 空 | 留空 = **自动取镜像源上最新日期**（先抓目录页，主站取不到自动换 CDN 节点），日志会打印实际用到的快照名；要做可复现构建就把那个值填进来钉死 |
| `kernel_ver` | `6.12.117` | kernel.org 正式版号，`6.12.117` / `6.6.30` 都行；下载目录按主版本推（`v6.x`） |
| `ubuntu_mirror` | 华为云 `ubuntu-ports` | Ubuntu armhf 必须用 `*-ports` 类源；失败自动退回 `ubuntu_mirror_fallback`（官方源） |
| `debian_mirror` | 阿里云 `debian` | `debian-security` 由它自动派生（`.../debian` → `.../debian-security`） |

## 硬件功能开关（勾了就开，不勾就关，同一个开关同时管内核配置与设备树）

| 输入 | 默认 | 说明 |
|---|---|---|
| `mali400` | 勾 | Mali-400（lima 驱动）。不勾：`CONFIG_DRM_LIMA` 不开、`&gpu` 在 dtb 里 disable、Mesa 五包不烘进 rootfs |
| `hantro` | 勾 | H.264 硬解（hantro/vpu）。不勾：`CONFIG_VIDEO_HANTRO` 不开、`&vpu` disable、modorder 不加载它 |
| `cpu_dvfs` | **不勾** | CPU 调频。勾 = v18/v19 原样（`cpu_max_mhz` 与 性能/省电 策略生效）；不勾 = 删四核 OPP 表、`vdd_arm` 钉 1.35V，armclk 开机后不再变化 |
| `cpu_max_mhz` | `full` | CPU 最高档，靠删 OPP 实现；**只在 `cpu_dvfs` 勾上时有效**，不勾时构建日志会打警告 |
| `hdmi_stable` | 勾 | MS7210 CTS 判稳 + 四轮重试补丁 |

原理：源 DTS 永远保持"全开且能用"的形态，构建时按勾选往拷贝出来的那份 DTS 末尾追加
覆盖节点（`status = "disabled"` / `/delete-property/ operating-points-v2`），
所以勾选框不会变成哑巴。dtb 编完还会反编译回来核对一遍，对不上直接不出包。

两处容易踩的：

* **Debian 走 LXC 预构建 rootfs**（`images.linuxcontainers.org`）。它不像 Ubuntu 有官方最小 armhf base 包，
  `debootstrap` 在境外 runner 上又慢又易断。LXC 目录名本身就是快照号（`20261217_05:34` 这种），
  默认留空就**自动取目录列表里最新的那个**（主站抓不到时换 `sgp1mirror01` CDN 节点抓）；
  下载完用同目录 `SHA256SUMS` 校验，再用 `xz -t` 验一遍压缩包完整性。
  想让某次构建可复现，就把日志里打印的 `→ 最新快照 <值>` 填回 `debian_snapshot` 钉死。
* **Debian 的"瘦"跟 Ubuntu Base 对齐**：Ubuntu Base 天生不带 `ifupdown / cron / rsyslog / logrotate /
  man-db`，而 Debian 的 LXC 包是完整发行版裁出来的，这些都还在，连完整 `vim` + `vim-runtime`（40MB）
  和全世界的语言包（`/usr/share/locale` 44MB、`/usr/share/i18n` 17MB）都带着。构建时按发行版判断：
  Debian 会在装包后把这些卸掉（`dpkg-query` 确认装了才动，卸 `vim` 前先确认 `vim-tiny` 在位），
  语言数据只留 `en / en_GB / zh_CN / zh_TW`，再 `apt-get autoremove --purge` 清孤儿依赖；
  Ubuntu 侧打印"本就不带，跳过"。这样 5~19 段那套调优（networkd 接管网卡、journald 只放内存、zram、
  IRQ 亲和…）在两个发行版上跑的是同一个基线。
* **Ubuntu 不猜文件名**：先拉 `SHA256SUMS`，按里面真实存在的文件名选包，再用同一份文件里的哈希校验。
  只写 `22.04` 这种系列号时取该系列最大点版本；版本号写错（如 `22.04.9`）当场报"源里没有这个包"，不会静默退化成旧包。

## 身份与容量（也在页面上改）

| 输入 | 默认 | 说明 |
|---|---|---|
| `root_password` | `root123` | root 密码，串口与 SSH 直登用。4~32 位，不能含冒号（`chpasswd` 按 `user:pass` 切）与空格 |
| `mac_addr` | `02:ad:3e:31:88:01` | eth0 的 MAC，写进板级 DTS 的 `local-mac-address`。驱动 probe 时经 `of_get_mac_address` 读到，不改驱动、不加 udev 规则 |
| `rootfs_size` | `1G` | `rootfs.img` 大小，`1G` / `2G` / `1536M` 都行，下限 512M、上限 8G |

> 提醒：包内 `构建说明.txt`（以及 Releases 的说明正文）会写明 root 密码，方便刷完直接登。
> 仓库是公开的话，自定义密码等于公开——只是想换个好记的可以，别拿真口令。构建日志里只打位数，不打明文。

MAC 会被两层校验拦住：workflow 里先查格式；写 DTS 时那段 python 再查全零/广播/组播
（首字节 bit0=1 直接拒绝），并把首字节 bit1=0（非本地管理地址）的 MAC 打成警告——
这类地址可能撞真实厂商 OUI，同网段多台建议都用 `02:` 开头。写完还会在反编译的 dtb 里
断言 `local-mac-address = [02 ad 3e 31 88 01];` 真的落地了。

`rootfs.img` 装完会打印占用率：到 85% 提示调大，到 95% 直接失败并让你改 `rootfs_size`
（宁可构建失败，也别刷进去一个写满的根分区）。默认 1G 对「Ubuntu base + mesa + 全套工具」
是够的，实测口径见 `构建说明.txt` 里的 `rootfs` 一行。

## 五个编译开关（编译前在 Actions 页面勾选）

| 开关 | 默认 | 作用 | 实现方式 |
|---|---|---|---|
| `mali400` | 开 | Mali-400 GPU（lima） | `CONFIG_DRM_LIMA` + DTS `&gpu` |
| `hantro` | 开 | H.264 硬解（vpu） | `CONFIG_VIDEO_HANTRO=m` + `_ROCKCHIP=y`，模块 `hantro-vpu.ko` 烘进 rootfs 并开机加载 |
| `hdmi_stable` | 开 | ms7210 显示稳定性（CTS 判稳 + 四轮重试）+ 心跳降噪 | 是否打 `0002-hdmi-tx-stability.patch` 与 `0004-ms7210-quiet-heartbeat.patch` |
| `cpu_max_mhz` | `full` | CPU 最高档：full / 1608 / 1416 / 1200 / 1008 | 板级 DTS 里 `/delete-node/` 删 OPP 高档 |
| `cpu_governor` | `performance` | 调频策略：performance（性能版）/ ondemand（折中）/ powersave（省电版） | rootfs 写 `/etc/cpu-governor.conf` + `cpu-governor.service` |

性能版与省电版用的**是同一份内核**：三个 governor 在 `.config` 里都是 `=y`，产物差别只在 rootfs 里的一个配置文件和包名（`rk3188-linux-<发行版>-<版本>-<档位>-<策略>.zip`）。板上想临时换策略：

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
3. **硬解只能是 `VIDEO_HANTRO=m` + `VIDEO_HANTRO_ROCKCHIP=y`**。6.12 里前者是 tristate 且
   `depends on VIDEO_DEV`，而本 config 是 `MEDIA_SUPPORT=m` / `VIDEO_DEV=m`，把 HANTRO 写 `=y`
   会被 `olddefconfig` 降回 `m`（写 y 的断言过不了 CI）。模块 `hantro-vpu.ko` 由 rootfs 的
   `rk3188-modorder.service` 开机加载。
4. **boot.img 不带 ramdisk**（`ramdisk_size=0`），cmdline 由 `parameter.txt` 提供。
   老 loader 支持这个形态，教程也是这个形态。

## rootfs 构建：一个文件三段

`build_rootfs.sh` 是单文件，`--inner` 参数决定跑哪一段：

```
一层 公用层       环境变量、下载与 sha256 校验、建 ext4、qemu-arm-static、挂载、发货前审计
二层 --inner      chroot 内：apt 源与基础包、发行版精简、串口/网络/看门狗、
                  性能与内存十二项调优、首次开机自动扩盘、模块补装（按原厂时刻）、
                  音频出厂音量、U 盘自动挂载、SSH
三层 主流程       拉包 → 建镜像 → 挂载 → 进 chroot 跑自己（--inner）→ 装内核模块 →
                  写构建戳 → 容量检查 → 审计 → 卸载 → e2fsck
```

以前是 `build_rootfs.sh` + `rootfs/common.sh` + `rootfs/rootfs_inner.sh` 三个文件，
靠 `cp` 进 chroot 再执行；现在同一个脚本带 `--inner` 进 chroot 执行自己，参数只有一份，
不会出现"外层改了、内层没跟上"。chroot 内那段可以脱离 CI 单独验证：

```sh
TARGET_DIR=/tmp/rt DRY_RUN=1 bash build_rootfs.sh --inner   # 只写文件、不打 sudo
```

调优清单与撤销方法见 `docs/技术参考.md`。

下载这段也能单独验证（不建镜像、不挂载，一分钟）：

```sh
DISTRO=ubuntu UBUNTU_VERSION=22.04.5 bash build_rootfs.sh --fetch-only
DISTRO=debian DEBIAN_SUITE=bookworm DEBIAN_SNAPSHOT=latest \
  bash build_rootfs.sh --fetch-only
```

它打印解析出的包名、落地文件、sha256 结果，最后断言包类型可识别（`gz` / `xz`）。

### 包清单为什么分两组

`apt-get install a b c` 里只要有一个包名在索引里查不到，整条命令就失败、一个都不装。所以清单拆成：

- **核心 9 个**（systemd / systemd-sysv / dbus / udev / kmod / python3 / procps / util-linux / e2fsprogs / ca-certificates）：缺一个这镜像就没意义，失败重试一次再退出。
- **工具 15 个**（openssh-server / sudo / iproute2 / net-tools / ethtool / alsa-utils / i2c-tools / gpiod …）：先整批装，整批失败就逐个装，缺哪个告警跳过。

起因是 `systemd-resolved`：**jammy 里它还不是独立包**。它不是"armhf 没有"，是 22.04 整个版本都没拆包——`systemd_249.11-0ubuntu3_armhf.deb` 里就带着 `/lib/systemd/systemd-resolved` 和 `systemd-resolved.service`，到 24.04（noble）才拆出来单独发布。所以 jammy 的 amd64 / arm64 / armhf 三份索引里都搜不到这个包名，**换官方源也没用**（ports.ubuntu.com 的 `Packages.xz` 与镜像站的 sha256 完全一致）。而 `ubuntu-base` 又把这几个文件裁掉了，于是"systemd 已装、resolved 不存在"。它原来和 systemd 写在同一条命令里，于是「`E: Unable to locate package systemd-resolved`」把整个基础包安装拖挂。所以本版**不再尝试装它**，DNS 改用归档基线（`-开关版`）那套做法：自己维护 `/etc/resolv.conf`。

### DNS 是怎么落的（沿用归档基线方案）

`systemd-networkd` 收到 DHCP 的 option 6 之后，并不会自己写 `/etc/resolv.conf` —— 它是通过 D-Bus 调 `org.freedesktop.resolve1` 的 `SetLinkDNS` 把 DNS **交给 resolved**（jammy 的 `systemd-networkd` 二进制里就写着这些接口名）。没有 resolved，这一步断在半路，DNS 拿得到、用不上。

归档基线当年是自己跑 `dhclient`，成功就保留它写的 `nameserver`，失败才落公共 DNS。本版保留这个口径，只把"谁去取"换成 networkd：

| 组件 | 作用 |
| --- | --- |
| `20-wired.network` 里的 `[DHCPv4] UseDNS=yes` | 让 networkd 把 DHCP 的 DNS 记进 `/run/systemd/netif/links/<idx>` 的 `DNS=` 行 |
| `/usr/local/sbin/dns-sync.sh` | 解析那一行，写成 `/etc/resolv.conf`；一个都没拿到就写公共 DNS |
| `rk3188-dns-sync.timer` | 开机 5 秒后跑一次，之后每 30 秒一次（本板 link up 约 30 秒，第二轮就能拿到） |

两个细节：脚本**只在内容变化时写盘**（eMMC 写一次少一次）；`/etc/resolv.conf` 必须是普通文件，审计会拦住任何指向 `stub-resolv.conf` 的符号链接——那种链接一旦 resolved 没起，DNS 立刻全断。

开机时的兜底：镜像里先写死 `223.5.5.5 / 119.29.29.29`，保证没网也能解析；DHCP 一成功就被真实 DNS 覆盖，路由器给的 `xxx.lan`、管理页域名都能解析了。

**这一步必须在所有 apt 操作做完之后**——chroot 里没有 DNS 服务在跑，提前改成链接会让后面装 openssh 等包失去 DNS。

四个目标索引的实际核对结果：

| 目标 | 包清单 |
| --- | --- |
| Ubuntu 22.04 jammy armhf | 32 个包里只缺 `systemd-resolved`（jammy 未拆包，见上），其余全在 |
| Ubuntu 24.04 noble armhf | 全在，但 `gpiod` / `kmscube` / `mesa-utils` 在 **universe**（源已写四个组件） |
| Debian bookworm armhf | 33 个全在，含 `systemd-resolved` 与 `kmscube` |
| Debian trixie armhf | 全在 |


早先 CI 首跑就红的两条日志，都是这一层没走对，跑一遍预检就能提前拦住：

| 现象 | 真实原因 |
| --- | --- |
| `❌ 不认识的包类型：`（冒号后空） | `BASE_TARBALL` 空串 —— 赋值写在 `( cd ... )` 子 shell 里，出了子 shell 就丢 |
| `sha256sum: debian-...tar.xz: No such file` | `wget` 没写 `-O`，文件按 URL 末段存成 `rootfs.tar.xz`，脚本却按自定义名去找 |

两条规则现在写死在代码里：**下载一律 `wget -O <绝对路径>`**，**给调用者传值的变量不许在子 shell 里赋值**。
预检也是真下载（Ubuntu 27MB / Debian 79MB），缓存在 `cache/` 下，第二次跑零下载。

### 基础镜像自带的 /root/.ssh

Debian 的 LXC rootfs 里带一个 `/root/.ssh`（镜像构建方塞的公钥）。发货前审计要求
`/root` 只有 `.bashrc` / `.profile` / `.bash_logout` 三个骨架文件，所以构建时会把这个
目录删掉——无人值守设备不该留别人的公钥入口。删除在 `3b` 段（两个发行版都过一遍），
日志里能看到「删除基础镜像自带的 /root/.ssh」。要免密登录就开机后自己 `ssh-copy-id`，
别指望镜像里带着。

## 构建

Actions → `rk3188-linux` → Run workflow，选发行版（默认两个都出）与版本，勾选五个开关，等 20~40 分钟。
`both` 时是两个 job 并行，各自编一遍内核（每套 job 在自己的 runner 上，互不排队；代价是内核编两次）。
rootfs 默认 1G，占用超 85% 会提示、超 95% 会失败，遇到就调 `rootfs_size`。

下载 `rk3188-linux-<发行版>-<版本>-<档位>-<策略>.zip`，zip 里是
`boot.img`（1080p60）+ `boot-720p.img`（720p60）+ `rootfs.img`
+ `dtb-1080p.dtb` / `dtb-720p.dtb` + `parameter*.txt` + `构建说明.txt`。

两档显示只差一个文件：内核是同一份，编一次，只是后面拼的设备树不同。
想跑原厂那档 720p60 就刷 `boot-720p.img`，想要更清晰就刷 `boot.img`；
`rootfs.img` 完全通用，换档不用重刷系统。

两套对照的最省事打法：同样的 mali400/hantro/hdmi_stable，只改 `cpu_governor` 跑两次，
产物文件名自带 `-performance` / `-powersave`，刷完 `cat /etc/rk3188-build` 可核对（这一行带 distro 与内核版本）。

## 产物在哪（Artifacts 与 Releases 都有）

一次成功构建会产出两处同样内容的 zip：

| 位置 | 名称 | 能留多久 |
|---|---|---|
| Actions → 本次 run 页面底部 Artifacts | `rk3188-linux-<发行版>-<版本>-<档位>-<策略>-r<run编号>` | 默认 90 天后过期 |
| 仓库 **Releases** 页 | tag `rk3188-<发行版>-<版本>-<档位>-<策略>-r<run编号>` | 永久 |

Releases 的说明正文就是包内那份 `构建说明.txt` 再加 `sha256 / 大小 / commit`，
落地后可以 `sha256sum rk3188-linux-<发行版>-<版本>-<档位>-<策略>.zip` 跟页面上的值对比，确认没下坏。

同一个 run 重跑（Re-run）会先删掉同名 release 再重建，不会因资产重名失败。
新建的 release 默认会被 GitHub 标成 latest，手上只会有一套包时正好；
同时挂多档位对照包时，想要哪一套当"推荐版"在页面上手动点一下即可。

## v18 新增（相对 v17）

| 项 | 做法 | 板上怎么验 |
|---|---|---|
| 看门狗真正生效 | `50-watchdog.conf` 键名从 `*USec` 改成 `*Sec`（旧写法被 systemd 静默忽略）；同时 `CONFIG_WATCHDOG_SYSFS=y` | `systemctl show -p RuntimeWatchdogUSec` 不是 0；`cat /sys/class/watchdog/watchdog0/state` 为 `active` |
| modorder 去掉空转模块 | 本板以太网是内建 arc emac，`dwmac-rk` 是 stmmac 的 glue（给 rk3288），绑不上任何设备 | `dmesg` 里搜 `rk3188-modorder`，不再出现 `dwmac-rk` |
| 补上 PMIC 自带的 RTC | `CONFIG_RTC_DRV_RK808`，模块名以 Kconfig 为准是 `rk808-rtc.ko`，紧跟 `rk808` 加载 | `ls /dev/rtc*`，应有 `rtc0`(hym8563) 与 `rtc1`(rk808) |
| U 盘自动挂载 | udev 只发 `SYSTEMD_WANTS`，真正挂载在 `rk3188-usb-mount@.service` 里做；挂到 `/media/<卷标>`，拔盘自动卸载 | 插盘后 `ls /media`；拔掉后目录消失 |
| NTFS 可读写 | `CONFIG_NTFS3_FS=y` + `CONFIG_NLS_UTF8=y`（6.12 的 `CONFIG_NTFS_FS` 已退化成 select ntfs3 的兼容壳） | `mount` 输出里该分区显示 `type ntfs3` |
| 音频出厂音量 | 首启设 90% 并 `alsactl store`，之后每次开机 restore；用户自己 `alsactl store` 后以用户值为准 | `amixer -c 0 sget Headphone` 不是 0%；`ls /var/lib/alsa/asound.state` |

看门狗和音频都挂在 `multi-user.target` 之前、`rk3188-modorder.service` 之后，
与原厂"供电(rk808 0.71s) → 时钟/显示 → 存储 → 音频(2.88s) → GPU(4.89s)"的先后一致；
`=y` 那批（dw-mci、8250、i2c-rk3x、rk808、dw_wdt、drm/vop、emac）仍由内核 initcall 层级决定，改动不了也不需要改。

## 刷写

1. 进 loader 模式（按住 reset 上电，或短接），用 `RKDevTool` / `upgrade_tool`；
2. `boot.img` 或 `boot-720p.img` → boot 分区（0x00008000@0x00002000），二选一；
3. `rootfs.img` → rootfs 分区（从 24MB 起，`blkdevparts=mmcblk1:-@24M(rootfs)`）；
   `rootfs.img` 只有 1G，而分区是"从 24MB 起到盘尾"（约 3.9G）：**首次启动会自动扩一次**，
   `rk3188-growfs.service` 在启动中期 `resize2fs` 到分区尾，扩完写 `/var/lib/rk3188/rootfs-grown`，
   之后每次开机都跳过。不想等自动的可以手动 `grow-rootfs`（无参数=强制再试一次）。
4. `parameter.txt` → parameter（loader 读 CMDLINE）。
   系统起不来时换成 `parameter-shell.txt`（`init=/bin/sh`），串口直接进 shell 修。

串口：UART2，115200 8N1，物理口就是板上的 TTL 排针。root 密码默认 `root123`（页面可改），SSH 走 eth0；
刷完 `cat /etc/rk3188-build` 能看到这次的 distro / 内核 / rootfs 大小 / MAC / 密码策略来源。

## 已知事项

- 看门狗 `dw_wdt` 在 DTS 里打开，systemd 按 `RuntimeWatchdogSec=30s` 喂狗；串口会有一行
  `dw_wdt 2004c000.watchdog: No valid TOPs array specified`，这是该 IP 无 TOP 表的常规告警，
  驱动会自动 fallback 到 2 的幂档，实际超时通常落到 **44.7s**（`cat /sys/class/watchdog/watchdog0/timeout` 可读回），
  不影响计数与复位。
- 1.6GHz 档在原厂是 `suspend freq`，对多数片子属边缘档。若遇到开机初期重负载下卡死，
  先把 `cpu_max_mhz` 设成 `1416` 出一版对照。
