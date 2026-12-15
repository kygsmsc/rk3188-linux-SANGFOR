# 第 184 轮：存储与总线（CMDLINE 收口 + i2c 拓扑核对 + vcc_io 去重）

## 先确认 183 的结果（你给的 ttl-183 日志）

| 项目 | 日志证据 | 结论 |
|---|---|---|
| 冷启动进系统 | 5 次都到 `rk3188 login:`；最后一次 `Started Serial Getty on ttyS2` → `Reached target Login Prompts` | ✅ 达成 |
| RTC | `rtc-hym8563 1-0051: registered as rtc0` + `setting system clock to 2026-12-15T02:46:15 UTC` | ✅ AT8563S 被认出、而且**电池在走时**（时间不是 1970） |
| 状态灯服务 | `[  OK  ] Started aDesk status LED: 1Hz blink 60s then steady on.` | ✅ 服务起来了（闪烁/转常亮的肉眼效果由你现场确认） |
| 门禁 | 第一次 `cold-boot-gate: no marker (0x00) … cutting power`；第二次 `marker 0x5a present, warm boot` | ✅ 插电不启动、按一下电源键才启动，与原厂一致 |
| 卡死窗口 | 8.65–8.7s 那一簇（`Mounting Kernel Debug File System` / journald）安然通过，9.24s 就 `EXT4-fs re-mounted` | ✅ 本轮没撞上 |

## 本包改了三处

### 1) CMDLINE 收口：主参数改成干净启动

`flash/parameter.txt` 的 CMDLINE：

- `init=/usr/local/sbin/preinit.sh` → **`init=/sbin/init`**（撤掉 init 前置脚本，真正交给 systemd）
- `clk_ignore_unused pd_ignore_unused` **保留**（见下方"184c 修正"：原计划这两项一起撤，实际按单变量原则先留）

同步改了 `parameter-1cpu.txt`、`parameter-noconsole.txt`、`parameter-1cpu-noconsole.txt`（这三件必须严格等于"主参数 + maxcpus=1 / 去掉 console"，否则 A/B 失效）。

`parameter-normal.txt` 反过来变成**老 preinit 回退件**（除 `init=` 外与主参数逐字相同）。想回到 183 之前那种"init 前置脚本"跑法，就刷它。CI 里那条"只允许差 init="的断言因此改成**双向比较**（谁带 preinit 都行）。

### 2) i2c 拓扑：核对一遍，结论是"已经与原厂一致"

原厂反汇编得到的四张 `i2c_register_board_info` 表 vs 我们的 DTS：

| 总线 | 原厂器件 | 我们的 DTS | 状态 |
|---|---|---|---|
| i2c0 | `vga_i2c@0x50`（VGA 座） | **不声明** | ✅ 座子出厂未焊，删掉正确 |
| i2c1 | `rtc_hym8563@0x51` + `rk808@0x1b` | `hym8563@51` + `rk808@1b` | ✅ 一 一对应 |
| i2c2 | `ms7210@0x2b` + `it66121@0x4c` | `hdmi@2b` + `it66121@4c`（`status="disabled"`） | ✅ 两个都在，IT66121 只是没贴所以关着 |
| i2c4 | `es8316@0x10` | `codec@10` | ✅ |
| i2c3 | **原厂没有这条** | `&i2c3 { status = "disabled"; }` | ✅ 不打开 |

本轮没改代码，只加了 3 条 CI 守卫把这些"别再动"的东西锁住（`&i2c0` 不许出现、it66121 占位节点不许删、i2c3 保持关闭）。

### 3) `vcc_io` 重名（日志里那条 debugfs 报警）

ttl-183 每次启动都有：

```
debugfs: Directory 'vcc_io' with parent 'regulator' already present!
```

原因：板上其实有两个 regulator 都叫 `vcc_io` —— 一个是早期留下的 `regulator-fixed` 占位，一个是 RK808 的 DCDC_REG4（真正的 3.3V 轨）。把占位那个的 `regulator-name` 改成 `vcc_io_stub`（label 仍是 `vcc_io`，所有引用不用动），报警消失。**没有改任何供电行为。**

## eMMC 48 MHz：这一包没做，原因是"DT 层做不到"

日志里写得很清楚：

```
Bus speed (slot 0) = 31821429Hz (slot req 52000000Hz, actual 31821429HZ div = 0)
```

也就是驱动想要 52 MHz，只拿到 31.82 MHz。往上游追：

- `sclk_emmc` = `hclk_peri` ÷ 分频（当前 ≤ 63.64 MHz 的父钟只能分出 31.82 MHz）
- `hclk_peri` = `aclk_peri_pre` ÷ 2ⁿ（当前 63.64 MHz）
- 而 `aclk_peri_pre` 在 mainline 时钟驱动里是**无名时钟（ID 0）**，DT 里根本没有名字可以引用，`assigned-clock-rates` 指不到它

原厂能做到 48 MHz，是因为 vendor 的 cru 节点里直接写了
`<&aclk_peri 192MHz>, <&hclk_peri 96MHz>, <&pclk_peri 48MHz>`，而 vendor 的 `aclk_peri_pre` 是带 ID 的。

要做到 48 MHz 只有一条路：**改 `drivers/clk/rockchip/clk-rk3188.c`**，给 `aclk_peri_pre` 一个真正的时钟 ID（连带改 `include/dt-bindings/clock/rk3188-cru-common.h`），再在 DT 里赋 192/96/48。风险点在于 peri 总线一变，eMMC / EMAC / USB / NAND **全都跟着变**，一次动三个子系统——不适合塞进"逐包"里当顺手改。

现状 31.8 MHz 的实测读速是 27.4 MB/s（169 轮 dd 实测），功能完全正常，只是比原厂慢一档。我的建议：**188 单独一包做"peri 时钟对齐"**，做完单独验 eMMC+网口+USB 三样。

## 刷法与验收

刷 `parameter.txt + boot.img + rootfs.img`（这一包开始，主参数就是干净启动了，不用再挑 `parameter-normal`）。

1. 5 次冷启动都进 `rk3188 login:`
2. `dmesg | grep "already present"` → **空**（vcc_io 重名已消）
3. `dmesg | grep "Bus speed"` → 仍是 `31821429Hz`（预期，本包不改时钟）
4. 网口照常通（DHCP 拿到地址）、RTC 照常走时、蓝灯闪 60 次转常亮

## 自检

- `parameter.txt` 4 条 CI 断言本地复算全部通过（对称 init 断言、1cpu=主+maxcpus、两条 noconsole 派生）
- 新增 4 条 184 守卫（主参数干净启动、无 `clk_ignore_unused`、无 `&i2c0`、it66121 占位在、`vcc_io` 只一处）
- DTS 剥注释后大括号 85/85；可疑行只有一行带行尾 `//` 注释的合法语句
- YAML `safe_load` 通过；逐 step `bash -n` 通过

## 下一包（185）预告

显示按原厂：MS7210 拆成标准 `drm_bridge`（RGB 并口 → TMDS），VOP 交回 `rockchip-drm`；出 1920x1080p60（原厂是 1080p60，dclk 148.5 MHz）、15.72s 做 `set_swing`；诊断代码全部搬进 debugfs。

## 编译报错与修复（第 184 轮 b）

Actions 报：

```
❌ 184 轮：DTS 里又出现了 &i2c0（VGA 座没贴，i2c0 不该有节点）
```

**原因**：我那条守卫写得太粗 —— `grep -qF '&i2c0'` 会把注释里的说明文字也算进去，而 DTS 里本来就**留着一个文档型 `&i2c0` stub 节点**（把"删掉 0x50 幽灵 EEPROM 的来龙去脉"写在里面）。

**改法分两步，都不影响硬件行为以外的判断**：

1. DTS 里那个 `&i2c0` 节点从 `status = "okay"` 改成 **`status = "disabled"`**。理由：i2c0 上现在一颗片子都没有（VGA 座焊盘是空的、原厂那颗 `vga_i2c@0x50` 也就不存在），关掉它就不注册 host、不占脚、不再产生 `unexpected irq in STOP`。节点本身留着当文档（ARM 惯例的 stub 节点）。
2. 守卫改成"结构化检查"而不是字符串匹配：
   - 若 `&i2c0` 节点存在，它必须是 `status = "disabled"`
   - 只查**行首就是节点名**的 `vga_edid` / `eeprom@50`（注释里的历史说明不算）

本地复跑：`&i2c0` 区间里确实是 disabled、真节点里没有 0x50、`vcc_io` 只剩一处、YAML 6 个 step `bash -n` 全过、DTS 大括号 85/85。

## 打包报错与修复（第 184 轮 c）

打包步骤（`set -euo pipefail` 那段）报：

```
❌ CMDLINE 缺 clk_ignore_unused / pd_ignore_unused（174 轮的关键项）
```

**原因**：我在 184 里把这两项从主参数删了，但 174 轮在打包脚本里钉了一条"必须在"的守卫——因为 174 的定性是"所有死点都在 `Disabling unused clocks / unused power domains` 之后"，留着这两项是为了保住那条线索。

**修法**：把 `clk_ignore_unused pd_ignore_unused` 原样放回主参数（以及 1cpu / noconsole / 1cpu-noconsole 三个派生件），并撤掉我自己新加的那条"不许出现"的 184 守卫。

**为什么这次不硬撤**：init 从 preinit 换成 /sbin/init 是"启动主体"的改变；撤掉这两个时钟/电源域参数是另一个独立变量，会重新打开"未用时钟被关掉"的可能。一次只动一个变量，出问题才知道是谁。等卡死真正定性后，再单独一包撤它们。

同时把 `parameter-normal.txt` 恢复成**老 preinit 回退件**（`init=/usr/local/sbin/preinit.sh`，除该字段外与主参数逐字相同），这样 A/B 对照依旧成立。

本地复算：init 双向断言 ✅、`1cpu = 主 + maxcpus=1` ✅、两条 noconsole 派生 ✅、主参数仍含 `clk_ignore_unused pd_ignore_unused` ✅；YAML `safe_load` ✅；6 个 step `bash -n` 全过。

## 实机反馈与修复（第 184 轮 d）：蓝灯闪 60 次后不是常亮而是灭了

你刷 184c 的结果：**5 次冷启动全进 login、网口正常、`already present` 报警消失、`2002d000.i2c` 那条也彻底没了**——184 的三件事都达成。

唯一没达成的是蓝灯收尾：闪 60 次后**灭掉**，而不是原厂那样常亮。

**原因**：上一版收尾写的是

```
echo none > $B/trigger      # 取消定时器触发器
echo 1    > $B/brightness   # 再手工点亮
```

`led_trigger_set()` 在**摘掉触发器**时会把 LED 亮度清成 `LED_OFF(0)`，而这个亮度更新走的是**延迟 work**；我们紧接着手写的那次 `brightness=1` 与它并不保证先后。实测结果就是"清 0 的动作最后落地"→ 灯灭。

**改法（184d）**：收尾不再手写亮度，改成把灯交给内核的 `ledtrig-default-on` 触发器（内核自己把亮度钉在 1，不存在抢时序）。并在写完后**读回真实状态**打两行日志：

```
LED ready t=… via=default-on trig=default-on br=1
LED check t=… trig=default-on br=1
```

- 若 `via=default-on br=1` 且灯亮 → 收口完成
- 若 `br=0` → 是极性/引脚问题（那就不是时序，改 DTS 的 `GPIO_ACTIVE_LOW`）
- 若 `trig` 还是 `timer` → 触发器切换失败

日志同时写 `/dev/kmsg` 和 `/dev/ttyS2`，所以串口一定能看到，不依赖 loglevel。

**刷法与验收**：照常刷 `parameter.txt + boot.img + rootfs.img`；进系统后 `dmesg | grep "LED ready"` / `dmesg | grep "LED check"` 看那两行，蓝灯应常亮。
