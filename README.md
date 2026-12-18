# RK3188 瘦终端 Linux 移植（aDesk-STD-200H-s / WI3310A_V20）

把一台 RK3188 瘦终端（1GB DDR3 / 4GB eMMC / 无 WiFi 贴片）刷成能跑 CWNAS 的
Ubuntu 22.04 系统：内核 **6.12.116 armhf** + Ubuntu Base 22.04 armhf，
由 GitHub Actions 在线构建。

**设计原则**：板级差异全部落在 **DTS**，需要驱动配合的落在 **`kernel/patches/`**，
rootfs 里不放任何硬件相关脚本。

> **本包 = 归档基线 + 三个开关（`mali400` / `hantro` / `hdmi_stable`）**
>
> 基线是 `性能收口-稳定增强-验收归档.zip` 那一套（eMMC 中断已真正绑到 CPU2）。
> 三个开关**全关**时，编出来的 `boot.img` / `rootfs.img` 与基线包一致：
> 内核配置、DTS、三份 parameter、rootfs 内容、ms7210 驱动都不变 —— 开关是
> "只加不减"的增量注入（内核配置只替换那一行 `is not set`、`&gpu` 只追加到
> 内核树里的 DTS 副本、Mesa 只在 chroot 里按开关装、ms7210 的时序修复是
> 编号 0007 的独立补丁，关掉就根本不打）。构建期有双向断言，跑完看日志即可。
>
> `hdmi_stable` 这条是 **2026-12-18** 新加的：v2 那个包（b32）5 次冷启动全部
> 进了 login，但 HDMI 有 2/5 次不对（一次黑屏 20s，一次每 5s 黑一下），
> 定位在 MS7210 的 CTS 判稳时机上，详见 `docs/版本记录-归档开关版.md` 的 v3 段。

---

## 目录

```
.
├── .github/workflows/build.yml   Actions 主流程（取内核 → 打补丁 → 编内核 → boot.img → rootfs.img → 自检）
├── build_rootfs.sh               rootfs 构建入口（薄壳，调 rootfs/common.sh）
├── kernel/
│   ├── configs/rk3188_defconfig  内核配置（HZ=250 + PREEMPT、SMP 四核、governor=performance、CMA 64M …）
│   ├── dts/rk3188-adesk-std.dts  板级 DTS（唯一真源）
│   └── patches/                  三个主补丁（一驱动一份）+ 0007 ms7210 时序修复（hdmi_stable 控制）
├── rootfs/
│   ├── common.sh                 下载 Ubuntu Base → chroot → 审计
│   └── rootfs_inner.sh           chroot 内脚本（用户、服务、zram、中断亲和、瘦身）
├── flash/
│   ├── parameter.txt             主刷（init=/sbin/init）
│   ├── parameter-shell.txt       救援（init=/bin/sh，串口进 shell）
│   └── parameter-1cpu.txt        单核对照（主参数 + maxcpus=1）
├── tools/
│   ├── mkinitramfs.py            造/校验救援 initramfs
│   ├── inspect_rk_img.sh         镜像体检（ANDROID! 头、CMDLINE、分区）
│   └── gpu-check.sh              板上自查（GPU/硬解/eMMC 中断绑核；mali400 开时才入盘）
└── docs/
    ├── 移植总纲.md               原厂取证、上电时序、各硬件方案、构建与刷机
    ├── 验收与问题.md             逐项验收命令 + 已知问题与结论
    ├── 版本记录-归档开关版.md     这一支的版本台账（v1 起）
    ├── 试验-图形与硬解.md         三个开关的用法、验收与回退
    └── 参考/                     PCB 标注图、RK808 引脚参考图
```

---

## 三个主补丁（+ 可选的 0007）

| 文件 | 内容 |
|---|---|
| `0001-board-platform.patch` | 板级平台：① RTL8201F 的 RMII 主从 + rx 相位（probe 写一次、up 按需补写，不做 BMCR 复位）；② rk8xx 注册真正的 `POWER_OFF`（`DEV_OFF`）+ 冷启动门禁（RK808 RTC 域 `0x13` 写标记）；③ dwc2 host 初始化按 DT 延时，规避 FE2.1 hub 上电抖动 |
| `0002-audio-es8316-i2s.patch` | 音频：① ES8316 板级支持（HPMIX DAC、DT 默认音量、MCLK 倍数退档、掉电后按 regmap 缓存补回音量）；② rockchip I2S 预热 `sclk_i2s0` + 同一套 MCLK 退档 |
| `0003-hdmi-ms7210-optional.patch` | `drivers/video/ms7210/`：MS7210 只做 I2C 配置，DRM 侧走主线 VOP + `rockchip_rgb` + `panel-dpi`，1920x1080@60 |
| `0007-hdmi-tx-stability.patch` | MS7210 输出稳定性：CTS 连续两次判稳 + 第二遍 program 掉锁当场补救 + 点亮后 60s TX 状态监视。**只在 `hdmi_stable=yes` 时打**，关掉则 `ms7210.c` 与归档基线逐字节一致 |

---

## 构建与刷机

1. 把整个仓库推到 GitHub，跑 `Build` workflow（`workflow_dispatch`）。
2. 产物里有 `boot.img`（1080p60）/ `boot-720p.img`（720p60）/ `rootfs.img` /
   `parameter.txt` / `boot-rescue.img`。两套 boot 用的是同一份内核与同一份
   CMDLINE，只有 DTB 里的显示时序不同；`parameter.txt` 里没有分辨率开关。
3. 用 RKDevTool（loader 模式）按 `parameter.txt` 的布局刷：`boot` 区刷 `boot.img`，
   `rootfs` 区刷 `rootfs.img`；第一次或改过分区时 `rootfs.img` 必须整段重刷。
4. 救砖/进 shell：同一个 `boot.img` + `parameter-shell.txt`（`init=/bin/sh`）。
5. 屏幕上出不来画面（电视/显示器不认 1080p）：把 `boot` 区换成 `boot-720p.img`
   重刷这一行，其余不动。
5. 完整步骤与校验点在 `docs/移植总纲.md`，刷完逐项验收看 `docs/验收与问题.md`。

---

## 当前状态

| 功能 | 状态 | 关键实现 |
|---|---|---|
| eMMC 启动 / 串口 / 四核调频 | 正常 | DTS + defconfig（1608MHz ×4，performance） |
| 网口（RTL8201FN 百兆） | 正常 | DTS `realtek,rmii-*` + `0001` |
| USB 5V 供电 / FE2.1 七口 hub / OTG 直连 | 正常 | DTS `usb_5v`、`snps,host-init-delay-ms` + `0001` |
| `poweroff` 写 `DEV_OFF` | 正常（板子在时保持断电，短按才回来） | `0001` 的 `SYS_OFF_MODE_POWER_OFF` |
| 电源键冷启动门禁 | 正常 | `0001` + DTS `adesk,cold-boot-gate` |
| 电源键进系统后可用 | 正常：短按无动作 / 1.5s 内双击关机 / 按住 ≈10s 由 PMIC 硬件关机 | `0001` 的 `adesk-pwrkey` cell + `drivers/input/misc/adesk-pwrkey.c` + `powerkeyd.sh` |
| ES8316 音频 | 正常（8k～48k 全通，48k/16k 实测出声） | `0002` + DTS |
| MS7210 HDMI | 正常：1080p60 / 148.5MHz，8.5s 亮屏，屏上是启动日志 + 登录口 | 主线 VOP + `rockchip_rgb` + `panel-dpi` + `0003` |
| 硬件看门狗 | 正常（实机已验证 30s） | DTS `&wdt` + systemd `RuntimeWatchdogSec=30s`（不另设日志打点） |

已知未解项（极少数冷启动卡死、性能偏弱）见
`docs/验收与问题.md`。
