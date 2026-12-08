# LAN 管理地址为什么是 10.0.0.1

上游默认是 `192.168.1.1`。我们改成 `10.0.0.1`。

## 三个开关必须同时打开

在 `package/base-files/Makefile` 里：

| 符号 | 作用 |
|---|---|
| `CONFIG_IMAGEOPT=y` | 打开"Image configuration"菜单 —— 不开的话下面那些都是 hidden |
| `CONFIG_PREINITOPT=y` | 打开 preinit 选项 —— `TARGET_PREINIT_IP` 在它下面 |
| `CONFIG_TARGET_DEFAULT_LAN_IP_FROM_PREINIT=y` | ★ 这个才是关键 ★ |

`CONFIG_TARGET_DEFAULT_LAN_IP_FROM_PREINIT=y` 才会让 base-files 生成
`/etc/board.d/99-lan-ip` —— 真正把 `ipaddr`/`netmask` 写进 LAN 网络配置
的就是它。

`TARGET_PREINIT_IP` 另外还会进 `/lib/preinit/00_preinit.conf` 里的 `pi_ip`，
所以 failsafe 的 preinit 网页界面和 preinit 广播消息也用 `10.0.0.1`。

## 配置

`configs/pt1570-h10-cu-2p5g.config`：

```conf
CONFIG_IMAGEOPT=y
CONFIG_PREINITOPT=y
CONFIG_TARGET_DEFAULT_LAN_IP_FROM_PREINIT=y
CONFIG_TARGET_PREINIT_IP="10.0.0.1"
CONFIG_TARGET_PREINIT_NETMASK="255.255.255.0"
```

## 为什么改完之后没被覆盖

`target/linux/rtl9617c/base-files/etc/board.d/` 里的板级脚本只设置
LAN 设备和协议，**从不碰地址** —— 所以 preinit 写的地址就是最终地址。

## 验证

```sh
uci get network.lan.ipaddr      # 10.0.0.1
uci get network.lan.netmask     # 255.255.255.0
ip addr show br-lan
```

## 改回 192.168.1.1

编辑 `configs/pt1570-h10-cu-2p5g.config`：

```conf
CONFIG_TARGET_PREINIT_IP="192.168.1.1"
CONFIG_TARGET_PREINIT_NETMASK="255.255.255.0"
```

然后重新构建。

> 注意：改完刷机后，如果你之前用 `10.0.0.1` 连过，
> 刷完要改用 `192.168.1.1` 连。

## 相关

* 刷机时如果连不上（地址不对），可以用 failsafe 模式：
  启动时按住 reset，设备会起一个 `192.168.1.1` 的 failsafe 网络。
* honk 的 doona 界面在 `http://10.0.0.1:9527/` —— 地址变了这里也要跟着改。
