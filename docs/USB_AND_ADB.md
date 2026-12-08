# USB / adb —— 接手机

用途：手机 USB 直连这台机器，adb 跑在机器上读手机的短信
（Android_bark_message 项目）。

## 固件里已经有什么

| 部分 | 包 | 说明 |
|---|---|---|
| adb | `adb` | ★ 就在 immortalwrt 的 base feed 里 ★ |
| USB 核心 | `kmod-usb-core` `kmod-usb-dwc3` | |
| USB 存储 | `kmod-usb-storage` `kmod-usb-storage-uas` | U 盘 / 移动硬盘 |
| USB 串口 | `kmod-usb-serial*` | 调试串口 / Modem |
| USB 网卡 | `kmod-usb-net*` | RNDIS / CDC-ECM（手机 USB 网络模式） |
| USB HID | `kmod-usb-hid` | ★ Android 的 adb 接口走 HID ★ |
| 文件系统 | `kmod-fs-ext4` `kmod-fs-vfat` `kmod-fs-exfat` `kmod-fs-ntfs3` | |
| 设备节点 | `usbutils` | adb/usbmuxd 需要 |

> ★ adb 其实在官方源里 ★
> 旧仓库以为"官方源没有 adb，只能运行时装" —— 那是看 opkg 的包列表看的，
> 这个树已经全面转 apk。实测：
>
> ```
> https://downloads.immortalwrt.org/snapshots/packages/aarch64_cortex-a53/base/
>   adb-5.0.2~6fe92d1a-r3.apk
> ```
>
> 依赖是 `+zlib +libopenssl +libpthread`，都是 base feed 里的标准包。
> 所以 adb 直接编进固件了。

## 内核侧不用改

`target/linux/rtl9617c/config-6.18` 里本来就是：

```
CONFIG_USB_DWC3=y
CONFIG_USB_DWC3_HOST=y
CONFIG_USB_STORAGE=y
CONFIG_USB_UAS=y
CONFIG_USB_LEDS_TRIGGER_USBPORT=y
```

DTS 里 `&usb3 { status = "okay"; }`、`&usb_ssphy` 的 VBUS GPIO 也都配好了。

> ★ 这些 USB 驱动全部是**内核内建**（`=y`），不是 `.ko` ★
>
> 内核 config 里 `CONFIG_USB_*` 全是 `y`，编译出来直接进内核镜像，
> 没有对应的 `.ko` 文件 —— 所以 OpenWrt 这边**不存在**能选它们的包，
> 写进 `.config` 也是无效的（`make defconfig` 会直接丢掉）。
>
> 这台板子的 USB 控制器是 DWC3：
>
> ```
> usb3: usb@f0200000 {
>     compatible = "snps,dwc3";
>     dr_mode = "host";
> ```
>
> xHCI 是别的平台的控制器，本机用不上。

## 快速检查

插上手机后：

```sh
ssh root@10.0.0.1 '/usr/libexec/usb-adb-helper.sh'
```

它会检查：控制器、枚举到的设备、adb 状态、adb 服务、文件系统支持、挂载点。

## 手动来一遍

```sh
# 1. 插上 USB 线
# 2. 看枚举到了什么
dmesg | tail -20
ls /sys/bus/usb/devices/
ls /dev/sd* 2>/dev/null

# 3. adb
adb version
adb devices
```

手机没列出来时：

```sh
adb kill-server && adb start-server
adb devices
```

手机的「USB 调试」要开着，授权弹窗要点「允许」。

### 用 USB 网卡模式（RNDIS）

手机（Android）支持 USB 网络模式的话：

```sh
# 手机上选「USB 网络共享 / RNDIS」
ifconfig usb0        # 看看有没有
```

固件里已经有 `kmod-usb-net` / `kmod-usb-net-rndis` / `kmod-usb-net-cdc-ether`。

## 挂载 U 盘

```sh
mkdir -p /mnt/usb
# 设备名看 dmesg，可能是 sda1 / sdb1
mount /dev/sda1 /mnt/usb
ls /mnt/usb
umount /mnt/usb
```

自动挂载的话用 `block-mount` + fstab：

```sh
block detect      # 生成 /etc/config/fstab
block mount
```

## 常见问题

| 现象 | 原因 | 怎么办 |
|---|---|---|
| 插上没反应 | USB 供电/线的问题 | 换线（必须支持数据传输）、换口 |
| `adb devices` 空 | 手机没开 USB 调试 / 没授权 | 手机设置里开，重插数据线 |
| 挂载失败 | 文件系统不支持 | 换 ext4 或 exfat（固件里都有） |
| `/dev/sda1` 不存在 | 没识别到 | `dmesg \| tail` 看报错 |
| adb 报 `device unauthorized` | 没点"允许" | 手机上点允许，或 `adb kill-server` 重来 |

## 没有的东西（以及为什么）

**没有 `kmod-usb-audio`**

USB 音频驱动在这个树里编不出来：

* `target/linux/rtl9617c/config-6.18` 里一个 `CONFIG_SND` 都没有 —— 整个音频栈没编；
* `generic/config-6.18` 里也是 `# CONFIG_SND_USB_AUDIO is not set`；
* 而且 `kmod-usb-audio` 依赖 `AddDepends/sound` → `+kmod-sound-core`，
  那个包在 `rtl9617c` 上不存在。

手机 ADB 转发用不到 USB 音频。

**没有 `kmod-fs-fuse`**

FUSE 的包名是 `kmod-fuse`（`define KernelPackage/fuse`），不是 `kmod-fs-fuse`。
而且 `CONFIG_FUSE_FS` 在 `generic/config-6.18` 里是
`# CONFIG_FUSE_FS is not set` —— 内核侧没编，编不出 `.ko`。
这个 target 用不到 FUSE（adb 直连走的是 `adbd`/`usbfs`，不是 FUSE）。
