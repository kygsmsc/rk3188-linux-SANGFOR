> **本仓库是"图形与硬解开关版"：默认打开，可在 Actions 面板一键关掉。**
> 两个勾选（`mali400` / `hantro`）默认 `yes`，一次构建就把三处一起带上：
> `CONFIG_DRM_LIMA=y`（或 `VIDEO_HANTRO(_ROCKCHIP)=m`）、板级 DTS 的
> `&gpu { status = "okay"; }`、以及 rootfs 里烘进 Mesa 五包（约 25MB，
> `libgl1-mesa-dri/libegl1/libegl-mesa0/libgles2/libgbm1`）。
> 关掉任一项，对应部分在构建期就不出现，产物回到"性能收口·稳定增强"版形态，
> CI 会按开关做双向断言（开=必须编进去，关=必须真的没有）。
> 测试步骤与回退方法见 `docs/试验-图形与硬解.md`。
>
> **版本：v6（2026-12-17）** —— 包名带版本号，改动记录见 `docs/版本记录-开关版.md`；
> 机器可读的本版号在根目录 `VERSION`。
>
> **v6 把 CPU 工作点压回原厂常态档**：`cpu_max_mhz` 默认 1200（删掉 1.416G/1.608G 两档 opp
> + `&cpu0` 兜底限频）。原厂 Android 是 DVFS（BUCK1 起步 1.10V、忙才升档），我们之前是
> performance governor 把 4 核永久钉在 1.608GHz@1.35V —— 这块板的供电余量未必撑得住，
> 而卡死只在 4 核满载时出现。
>
> **v5 只加一个开关**：`ramoops`（默认开）。关掉后 DTB 里没有 ramoops 节点、pstore console
> 不注册，配合已有的 `mali400` 开关就能二分冷启动卡死——b23（全绿）到 v4 之间实质只差
> lima、hantro、ramoops、consoleblank 四项。
>
> **v4 只加取证，不改行为**：v3 刷入后冷启动 4/5 卡死，TTL 停在 `Run /sbin/init` 之后零输出。
> 判读：同一内核有一次整程成功，systemd 首条日志出现在 handoff 后 317ms，而卡死那两次
> `systemd[1]` 计数为 0 —— 卡在 systemd 前 300ms 的读库/读 unit 阶段。所以这一版开
> `DETECT_HUNG_TASK`（卡 120s 自动打栈）、systemd 日志改走 kmsg（串口能看到它的轨迹）、
> 并把 `krel-check` 从开机主链上摘下来。
>
> **v3 只修一处**：CI 里还有一条 v1 时代的断言写着 `RuntimeWatchdogSec=30s`，
> rootfs 已经是 60s，于是构建在最后一步 `❌ 缺少 RuntimeWatchdogSec=30s` 直接失败。
> 断言改成 60s（并顺手把 `kmscube` 钉进 Mesa 包清单），源码本身没有别的改动。
>
> **v2 修的是"开关打开了但没生效"**：v1 把 `true` 透传给只认 `yes` 的脚本，
> Mesa 五包一个都没进 rootfs。现在连 `kmscube` 一起烘进镜像，板上验证不需要 apt。
> 另加：`consoleblank=0`（十分钟不动键盘不再黑屏）、看门狗 30s→60s（少一次误复位）、
> 开机自检 `boot.img`/`rootfs.img` 版本是否成套、`ramoops` 2MiB 留死机现场。
> **刷机必须成套刷 `boot.img` + `rootfs.img`**（模块树在 rootfs 里）。

# RK3188 瘦终端 Linux 移植（aDesk-STD-200H-s / WI3310A_V20）

把一台 RK3188 瘦终端（1GB DDR3 / 4GB eMMC / 无 WiFi 贴片）刷成能跑 CWNAS 的
Ubuntu 22.04 系统：内核 **6.12.116 armhf** + Ubuntu Base 22.04 armhf，
由 GitHub Actions 在线构建。

**设计原则**：板级差异全部落在 **DTS**，需要驱动配合的落在 **`kernel/patches/`**，
rootfs 里不放任何硬件相关脚本。

---

## 目录

```
.
├── .github/workflows/build.yml   Actions 主流程（取内核 → 打补丁 → 编内核 → boot.img → rootfs.img → 自检）
├── build_rootfs.sh               rootfs 构建入口（薄壳，调 rootfs/common.sh）
├── kernel/
│   ├── configs/rk3188_defconfig  内核配置（HZ=250 + PREEMPT、SMP 四核、governor=performance、CMA 64M …）
│   ├── dts/rk3188-adesk-std.dts  板级 DTS（唯一真源）
│   └── patches/                  三个补丁（一驱动一份）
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
│   └── gpu-check.sh              板上自查：/dev/dri、lima 日志、Mesa、硬解节点
└── docs/
    ├── 移植总纲.md               原厂取证、上电时序、各硬件方案、构建与刷机
    ├── 验收与问题.md             逐项验收命令 + 已知问题与结论
    └── 参考/                     PCB 标注图、RK808 引脚参考图
```

---

## 三个补丁

| 文件 | 内容 |
|---|---|
| `0001-board-platform.patch` | 板级平台：① RTL8201F 的 RMII 主从 + rx 相位（probe 写一次、up 按需补写，不做 BMCR 复位）；② rk8xx 注册真正的 `POWER_OFF`（`DEV_OFF`）+ 冷启动门禁（RK808 RTC 域 `0x13` 写标记）；③ dwc2 host 初始化按 DT 延时，规避 FE2.1 hub 上电抖动 |
| `0002-audio-es8316-i2s.patch` | 音频：① ES8316 板级支持（HPMIX DAC、DT 默认音量、MCLK 倍数退档、掉电后按 regmap 缓存补回音量）；② rockchip I2S 预热 `sclk_i2s0` + 同一套 MCLK 退档 |
| `0003-hdmi-ms7210-optional.patch` | `drivers/video/ms7210/`：MS7210 只做 I2C 配置，DRM 侧走主线 VOP + `rockchip_rgb` + `panel-dpi`，1920x1080@60 |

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
| 硬件看门狗 | 正常 | DTS `&wdt` + systemd `RuntimeWatchdogSec=60s`（不另设日志打点） |

已知未解项（极少数冷启动卡死、性能偏弱）见
`docs/验收与问题.md`。
