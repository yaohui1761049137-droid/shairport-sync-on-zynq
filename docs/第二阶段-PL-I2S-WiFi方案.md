# 第二阶段：PL I2S + 外部 DAC + USB WiFi 方案

## 硬件约束

经确认，本板子的实际情况：

- **SDIO1 → SD 卡槽（唯一引出）**：市面上不存在 SD 卡形状的开发用 SDIO WiFi 模组，此接口无法用于 WiFi
- **剩余 34 个可用的 I/O → 全是 PL 端引脚**：可做 I2S、GPIO 等，但无法给 PS 端 SDIO 控制器用
- **USB 口**：PS 端自带 USB 控制器

因此 WiFi 方案改为 **USB WiFi**，PL 端 I2S + 外部 DAC 方案不变。

## 目标

1. **无线化**：用 USB WiFi 替代网线，让 Zynq 完全无线工作
2. **高精度音频**：PL 端实现 I2S 发送器 + 外部 DAC，走 ALSA 获得精确时钟同步

## 网络拓扑

```
                    ┌─────────────┐
                    │   路由器     │
                    │  SSID: 506  │
                    └── WiFi ─────┘
                         │
                    [iPad] (无线 5GHz)
                         │
                    [USB WiFi 网卡]
                         │
                    ┌────┴──────┐
                    │  Zynq-7010 │
                    │            │
                    │ PS: Linux  │
                    │  Shairport  │
                    │  Sync      │
                    │  ALSA      │
                    │   ↓        │
                    │ PL: I2S TX │
                    └────┬───────┘
                         │ I2S (MCLK/BCLK/LRCLK/DATA)
                    ┌────┴───────┐
                    │  DAC 芯片   │  (PCM5102A / PCM5122)
                    └────┬───────┘
                         │ 模拟音频
                    ┌────┴───────┐
                    │   功放/音箱  │
                    └────────────┘
```

---

## 第一部分：USB WiFi

### 为什么 USB 方案可行

之前担心 USB 总线留给 USB 声卡会和 WiFi 抢带宽。但：

- AirPlay ALAC 码率大约 1-2 Mbps
- USB 2.0 带宽 480 Mbps，USB 声卡（等时传输）只吃几百 KB/s
- 两者共享 USB 2.0 总线绰绰有余

如果板子只有一个 USB 口，加一个 USB Hub 即可分出网卡 + 调试用声卡。

### 芯片选型

| 芯片 | 频段 | 接口 | Linux 驱动 | 推荐度 | 备注 |
|------|------|------|-----------|--------|------|
| **MT7612U** | 双频 2.4G+5G | USB 3.0 | `mt76`（主线） | ⭐⭐⭐ | AC 867Mbps，驱动在主线内核，无需编译外部模块 |
| **RTL8812AU** | 双频 2.4G+5G | USB 3.0 | `rtl8812au`（第三方 dkms） | ⭐⭐⭐ | AC 1200Mbps，驱动需自行编译 |
| **RTL8821CU** | 双频 2.4G+5G | USB 2.0 | `rtl8821cu`（第三方） | ⭐⭐ | 便宜，但 USB 2.0 上限 480Mbps |
| **RTL8188EUS** | 单频 2.4G | USB 2.0 | `r8188eu`（主线 staging） | — | 不推荐，无 5GHz |

**首选 MT7612U**：驱动在主线内核，Petaliunx 直接勾选 `CONFIG_MT76x2U` 即可，最省事。

### 硬件连接

```
Zynq USB 口 → USB Hub（如需要）→ USB WiFi 网卡
                               → USB 声卡（调试用）
```

### 内核配置

Petalinux `menuconfig` 中启用：

```
Device Drivers →
  Network device support →
    Wireless LAN →
      MediaTek devices →
        <*> MediaTek MT76x2U (USB) support
```

### 网络配置

```bash
# /etc/wpa_supplicant/wpa_supplicant.conf
ctrl_interface=/var/run/wpa_supplicant
network={
    ssid="506"
    psk="your_password"
    freq_list=5000
}
```

### USB WiFi 验证步骤

```bash
# 1. 确认内核识别到 USB 设备
dmesg | grep -i mt76
lsusb

# 2. 确认网卡出现
ip link show

# 3. 关联 WiFi
wpa_supplicant -B -i wlan0 -c /etc/wpa_supplicant/wpa_supplicant.conf
dhclient wlan0

# 4. 验证
ping -c 3 192.168.1.1
```

---

## 第二部分：PL 端 I2S

### 为什么不直接用 Xilinx AXI I2S IP

- AXI I2S IP 需要 License（虽然免费但要走申请）
- 配套驱动（`xlnx-i2s`）笨重，定制不灵活
- 立体声 I2S TX 逻辑非常轻量，自己写更可控

### I2S 协议要点（立体声输出，PCM5102A 为例）

```
MCLK  = 256 × fs    示例: 12.288MHz @ 48kHz
BCLK  = 64 × fs     示例: 3.072MHz @ 48kHz  (32-bit × 2ch)
LRCLK = fs          示例: 48kHz
DATA  = 串行，MSB first，32-bit 帧内左对齐

波形示意:
LRCLK  ─┐            ┌────────────┐            ┌────────────
        │  左声道     │   右声道    │  左声道     │
        └────────────┘            └────────────┘
BCLK    _/‾\_/‾\_/‾\_/‾\_/‾\_/‾\_/‾\_/‾\_/‾\_/‾\_
DATA    --[31][30]...[0]---[31][30]...[0]---
```

### FPGA 逻辑设计

```
           ┌──────────────┐     ┌───────────┐     ┌─────────┐
AXI-Lite ←→│ 寄存器映射    │ ←→  │ 异步 FIFO  │ ←→  │ I2S TX  │──→ MCLK/BCLK/LRCLK/DATA
           │ (控制+状态)   │     │ 1024×32bit │     │ 格式化器  │
           └──────────────┘     └───────────┘     └─────────┘
                                                      ↑
                                               ┌──────┴──────┐
                                               │ 时钟分频器   │
                                               │ (来自 MMCM)  │
                                               └─────────────┘
```

**PL 资源消耗**：< 500 LUT + < 200 FF + 1 BRAM（FIFO），对 7010 的 28K 逻辑单元来说不到 3%。

#### AXI-Lite 寄存器定义

| 偏移 | 方向 | 含义 |
|------|------|------|
| `0x00` | W | 控制寄存器：bit0 = 使能，bit1 = 复位 |
| `0x04` | W | 采样率选择：0=44.1k, 1=48k, 2=96k |
| `0x08` | W | 32-bit 音频数据写入（FIFO 入口） |
| `0x0C` | R | 状态寄存器：bit0=忙，bit16-31=FIFO 可用空间 |

#### FIFO 跨时钟域

I2S 端时钟域（MCLK 分频而来的 BCLK/LRCLK）和 AXI 总线时钟域（PS 端时钟）是两个独立时钟域，FIFO 必须做跨时钟域处理。用 Xilinx 的 `xpm_fifo_async` 原语或者手写双端口 BRAM + 格雷码指针。

### 时钟方案

| 方案 | 做法 | 精度 | 复杂度 |
|------|------|------|--------|
| **PL MMCM 合成** | MMCM 从 PS 主时钟生成 MCLK | 几十 ppm 误差 | 低，零额外硬件 |
| **外部 TCXO** | 板上 24.576MHz TCXO，PL 内整数分频 | < 1 ppm | 中等，多一颗料 |

原型阶段用 MMCM。48kHz 系（12.288MHz MCLK）和 44.1kHz 系（11.2896MHz MCLK）用 MMCM 的 Fractional 模式可以做到 10-50ppm 误差，不影响出声。后续如果有同频精度要求，可升级到外部晶振。

### DAC 芯片选择

| 芯片 | 分辨率 | SNR | 接口 | 特点 | 参考价 |
|------|--------|-----|------|------|--------|
| **PCM5102A** | 32-bit / 384kHz | 112dB | 3 线 I2S | **无 I2C**，硬件模式上电即用，内置电荷泵免输出电容 | ~¥5-8 |
| PCM5122 | 32-bit / 384kHz | 112dB | I2S + I2C | I2C 配置，硬件数字音量，PLL 可锁定任意 MCLK | ~¥15-20 |
| ES9023 | 24-bit / 192kHz | 112dB | I2S | Sabre DAC，音质好 | ~¥10-15 |

**原型首推 PCM5102A**：不需要 I2C 配置，Vcc + GND + 3 线 I2S 接好就出声。音质也够好（112dB SNR 已经超出绝大多数功放和环境的动态范围）。

---

## 第三部分：ALSA 驱动

### 关键：时间戳回调

Shairport Sync 的精确同步依赖 ALSA 驱动提供准确的播放位置信息。这是整个项目的核心精度保证点。

```c
static struct snd_pcm_ops my_i2s_ops = {
    .open      = my_i2s_open,
    .close     = my_i2s_close,
    .ioctl     = snd_pcm_lib_ioctl,
    .hw_params = my_i2s_hw_params,
    .hw_free   = my_i2s_hw_free,
    .prepare   = my_i2s_prepare,
    .trigger   = my_i2s_trigger,
    .pointer   = my_i2s_pointer,       // ★ 必须实现
    .htimestamp = my_i2s_htimestamp,    // ★ 强烈推荐
};

// 返回当前 DMA 已传输的帧数
static snd_pcm_uframes_t my_i2s_pointer(struct snd_pcm_substream *ss) {
    struct my_i2s *chip = snd_pcm_substream_chip(ss);
    unsigned int pos = ioread32(chip->regs + I2S_REG_POSITION);
    return bytes_to_frames(ss->runtime, pos);
}

// 返回高精度播放位置 + 对应时间戳
static int my_i2s_htimestamp(struct snd_pcm_substream *ss,
                              snd_pcm_uframes_t *pos,
                              ktime_t *tstamp) {
    // 用 PS 的 global timer 打时间戳，精度远高于 kernel jiffies
    *pos = my_i2s_pointer(ss);
    *tstamp = ktime_get();  // 或用更精确的 clock 源
    return 0;
}
```

**为什么 `htimestamp` 重要**：`pointer` 只给了播放位置，但没有告诉 Shairport Sync "这个位置是在什么时间点读取的"。`htimestamp` 同时返回位置和时间戳，Shairport Sync 就能精确计算出 DAC 的真实播放速率，从而精确补偿时钟漂移。没这个回调也能工作，但同步精度降一档。

### 驱动架构

```
user space:  aplay / Shairport Sync
                ↓  write()
kernel:     ALSA PCM core
                ↓
            ASoC platform driver (my_i2s_pcm)
                ↓  DMA descriptor
            AXI DMA (PL 端，scatter-gather 模式)
                ↓  写入总线地址
            AXI-Lite → I2S FIFO → I2S TX
```

> 可以复用 Xilinx 的 VDMA/AXI DMA 驱动框架（`xilinx_dma.c`），在其上挂载自定义的 ASoC codec driver。

---

## 第四部分：实施步骤

```
阶段 2A：USB WiFi 先跑通（1-2 天）
  → 买 MT7612U 或 RTL8812AU USB 网卡
  → Petalinux 内核勾选对应驱动
  → wpa_supplicant 连上路由器
  → 断开网线，iPad 无线投送能正常出声（此时仍用 USB 声卡）
  → ✓ 验证点：无线链路稳定，音乐不卡顿

阶段 2B：PL I2S + DAC 逻辑（3-5 天）
  → Vivado Block Design 搭框架
  → 写 I2S TX IP 核 + AXI-Lite 寄存器映射
  → FIFO 跨时钟域处理
  → 综合、布局布线，生成 bitstream + .xsa
  → ILA 抓信号验证 I2S 波形正确
  → ✓ 验证点：逻辑分析仪看到 I2S 时钟和数据正常

阶段 2C：ALSA 驱动整合（3-7 天）
  → 写 ASoC platform/codec driver
  → 确保 pointer/htimestamp 回调正确
  → aplay 本地播放 WAV 文件验证
  → Shairport Sync 切换到 I2S DAC
  → ✓ 验证点：iPad 投送音频无卡顿，长时间同步稳定

阶段 2D：整体验证（1-2 天）
  → iPad → 5G WiFi → USB 网卡 → Zynq → I2S → DAC → 出声
  → 长时间播放测试（1 小时+）
  → ✓ 验证点：零卡顿、零断连、音质正常
```

---

## 关键风险

| 风险 | 影响 | 缓解 |
|------|------|------|
| **USB Hub 供电不足** | WiFi 网卡或声卡掉线 | 用带外接供电的 USB Hub，或检查板子 USB 口供电能力 |
| **USB WiFi 驱动兼容性** | 网卡不认或掉线 | 首选 MT7612U（主线驱动），买前确认芯片型号 |
| **FIFO 跨时钟域 bug** | 音频出现周期性杂音 | 用 Xilinx XPM FIFO 原语（经过充分验证），仿真阶段重点测边界条件 |
| **MMCM 频率偏差** | 无法同时完美支持 48k 和 44.1k 系 | 原型阶段接受几十 ppm 误差；后续升级外部双晶振 |
| **I2S 时序 AC 参数** | PCB 布线过长导致时钟/数据偏移 | SCK/BCLK 控制在 10cm 以内，DATA 适当宽松；如果线长加串联电阻匹配阻抗 |
