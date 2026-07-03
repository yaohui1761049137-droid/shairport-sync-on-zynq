# Shairport Sync on Zynq-7010

基于 Zynq-7010 (XC7Z010) 的 AirPlay 无线音频接收器原型验证。

## 硬件

| 组件 | 型号 |
|------|------|
| FPGA | Zynq-7010 (XC7Z010-CLG400) |
| USB 声卡 | C-Media Electronics USB Audio (0d8c:0012) |
| 网络 | PS 千兆以太网 (GEM0) |

## 软件栈

| 层 | 版本 |
|-----|------|
| PetaLinux | 2018.3 |
| Kernel | 4.14.0-xilinx-v2018.3 |
| shairport-sync | 5.0.4 (classic AirPlay) |
| Avahi | 0.6.32 |
| ALSA | 1.1.4 |
| OpenSSL | 1.0.2o |

## 关键修复

### USB 设备树 (system-user.dtsi)

Zynq-7000 内核 dtsi 中 USB 默认 `status = "disabled"`，且缺少 `usb_phy0` ULPI viewport PHY 节点。必须添加：

```dts
&usb0 {
    status = "okay";
    dr_mode = "host";
    usb-phy = <&usb_phy0>;
};
```

### OpenSSL 1.0 兼容

shairport-sync 5.0.4 使用 OpenSSL 1.1 API (`EVP_MD_CTX_new/free`)，PetaLinux 2018.3 自带 OpenSSL 1.0.2。需要在 `rtsp.c`、`shairport.c`、`metadata_hub.c` 头部添加兼容宏。

### 交叉编译依赖

需要手动交叉编译 `libconfig`（PetaLinux 默认 recipe 下载 URL 已失效）。

## 构建配置

```bash
./configure \
  --host=arm-linux-gnueabihf \
  --with-alsa \
  --with-avahi \
  --with-ssl=openssl \
  --with-metadata
```

## 运行

```bash
/usr/local/bin/shairport-sync -v -o alsa -- -d hw:0,0
```

## 文档

- [原型验证方案](docs/原型验证方案.md)
- [Zynq-7010 可行性分析](docs/Zynq7010-可行性分析.md)
- [第二阶段 PL I2S + WiFi 方案](docs/第二阶段-PL-I2S-WiFi方案.md)

## 原型验证结果

iPad (WiFi) → 路由器 → Zynq (以太网) → USB 声卡 → 耳机 ✅
