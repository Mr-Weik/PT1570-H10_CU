# PT1570-H10-CU 固件仓库

Youhua **PT1570-H10-CU**（2.5G / 10G-EPON / Wi-Fi 6）专用固件。

* 硬件：RTL9617C（AArch64 Cortex-A53）
* 设备树：`rtl9617c-pt1570-h10-cu.dts`
* 上游：<https://github.com/crysister/rtl9617c-immortalwrt>

---

## 这个仓库做什么

本仓库**不含** OpenWrt 源码。它做三件事：

1. **每 8 小时自动拉取上游最新代码并构建**（GitHub Actions cron）
2. **把我们的配置打进去**（Argon 主题、LAN 地址 `10.0.0.1`、USB、SFTP、BTF）
3. **只看不动**：面板按键映射、`lights_toggle` 的 USB 灯、`image/Makefile` 包名，
   上游 2026-12 已全部自己修好 —— 我们不再打补丁，只在 CI 里断言没被改回去

我们**不管**上游什么时候修什么 —— 上游推了新 commit，最多 8 小时后我们的固件里就有了。

### 我们钉住的东西

| 项目 | 在哪 | 说明 |
|---|---|---|
| 面板按键映射（上游已修） | CI step `Verify upstream board defaults` | 断言关灯键仍是 `KEY_LIGHTS_TOGGLE`、bit3 仍是有效键，不再打补丁 |
| 关灯后 USB 灯能恢复（上游已修） | 同上 | 断言 `lights_toggle` 仍覆盖 `LED_USB0`，不再打补丁 |
| LAN 地址 `10.0.0.1` | `configs/pt1570-h10-cu-2p5g.config` | |
| Argon 主题 + 简体中文 | `configs/pt1570-h10-cu-2p5g.config` | |
| USB 全套 + adb | `configs/pt1570-h10-cu-2p5g.config` | |
| SFTP | `configs/pt1570-h10-cu-2p5g.config` | `openssh-sftp-server` |
| BTF（honk 的前提） | `configs/pt1570-h10-cu-2p5g.config` | |
| libstdcpp（honk 的前提） | `configs/pt1570-h10-cu-2p5g.config` | `honk-core` 动态链接 `libstdc++.so.6` |
| honk 一键安装脚本 | `overlay/usr/libexec/honk-install.sh` | 刷完直接跑 |
| USB/adb 检查脚本 | `overlay/usr/libexec/usb-adb-helper.sh` | 插上手机后跑一下 |

---

## 目录结构

```
configs/
  pt1570-h10-cu-2p5g.config   ← 固件配置种子（所有选中的包都在这）
  upstream-tracking.conf       ← 上游跟踪设置（分支 / 可选锁定）
scripts/
  build.sh          ← 本地构建
  prepare_feeds.sh  ← feed 锁定（每次构建内自洽）
overlay/            ← 直接刷进设备的文件
  etc/apk/keys/daeuniverse.pem
  etc/apk/repositories.d/daeuniverse.list
  usr/libexec/honk-install.sh
  usr/libexec/usb-adb-helper.sh
docs/
.github/workflows/
  build-pt1570-h10-cu.yml    ← 每 8 小时自动构建
```

---

## 自动构建

GitHub Actions **每 8 小时**跑一次（`37 */8 * * *` → UTC 00:37 / 08:37 / 16:37，即北京时间 08:37 / 16:37 / 次日 00:37）：

| | |
|---|---|
| cron | `37 */8 * * *`（错开整点，避开 GitHub 调度高峰） |
| 产物 | `pt1570-h10-cu-sysupgrade-<时间戳>.itb` / `...recovery-...itb` |
| Release | 每次构建打一个带时间戳的 tag，`--latest` |
| 失败日志 | 推到 `ci-logs` 分支，<https://raw.githubusercontent.com/Mr-Weik/PT1570-H10_CU/ci-logs/build.log> |

手动触发：Actions → **Build PT1570-H10-CU Firmware** → Run workflow。

> 第一次跑要 ~1 小时（编工具链 + 内核）。有 ccache 缓存之后会快很多。

---

## 本地构建

```sh
git clone https://github.com/Mr-Weik/PT1570-H10_CU.git
cd PT1570-H10_CU
bash scripts/build.sh
```

依赖（Debian/Ubuntu）：

```sh
sudo apt-get install -y git python3 build-essential flex bison gawk \
    libncurses-dev python3-setuptools rsync ccache gettext \
    unzip libelf-dev libssl-dev python3-pip python3-ply \
    device-tree-compiler cmake libelf-dev dwarves
```

Rust —— `rtl9617c-pon-control` 要用它交叉编译 OMCI 静态库：

```sh
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal
source "$HOME/.cargo/env"
rustup target add aarch64-unknown-linux-musl
```

> ⚠ 本地第一次编之前先改一行：OpenWrt 自己的 host rust 会去
> `ci-artifacts.rust-lang.org` 拉预编译 LLVM，rust 1.96.1 那批产物已经过了
> 保留期（404，`ERROR: failed to download llvm from ci`）。改成从源码编：
>
> ```sh
> sed -i 's/llvm\.download-ci-llvm=true/llvm.download-ci-llvm=false/' \
>     build/wrt/feeds/packages/lang/rust/Makefile
> ```
>
> 代价是 LLVM 从源码编，多 1~2 小时。上游 `immortalwrt/packages` 的 master
> 已经改成 `false` 了，等上游树更新 `feeds.conf.default` 里那条 pin 之后
> 这句 sed 就匹配不到东西，可以删掉。CI 里这段在
> `Fix rust LLVM download` 步骤，逻辑相同。

产物在 `build/wrt/bin/targets/taurus/generic/`。

### 临时锁定上游

上游刚推了个坏 commit，想躲几天 —— 编辑 `configs/upstream-tracking.conf`：

```sh
TREE_COMMIT="<40 位 sha>"
FEED_COMMIT="<40 位 sha>"
```

留空 = 跟随分支最新（默认）。

---

## 刷机

```sh
# 从已有的 ImmortalWrt/OpenWrt
scp *sysupgrade.itb root@10.0.0.1:/tmp/
ssh root@10.0.0.1 'sysupgrade -n /tmp/*pt1570_h10_cu_2p5g*sysupgrade.itb'
```

刷完：

| 地址 | 说明 |
|---|---|
| `http://10.0.0.1/` | LuCI（Argon 主题，简体中文） |
| `ssh root@10.0.0.1` | dropbear（无密码） |

---

## 装 honk（透明代理）

刷完直接跑：

```sh
ssh root@10.0.0.1 '/usr/libexec/honk-install.sh'
```

然后浏览器打开 **<http://10.0.0.1:9527/>**（必须用 IP，honk 拒绝主机名）。

详见 [docs/HONK_INSTALL.md](docs/HONK_INSTALL.md)。

---

## USB / adb

固件里已经带了 adb 和 USB 全套 kmod。插上手机后：

```sh
ssh root@10.0.0.1 '/usr/libexec/usb-adb-helper.sh'
```

详见 [docs/USB_AND_ADB.md](docs/USB_AND_ADB.md)。

---

## 文档

| 文档 | 内容 |
|---|---|
| [docs/HONK_INSTALL.md](docs/HONK_INSTALL.md) | honk 安装全流程 + 常见问题 |
| [docs/USB_AND_ADB.md](docs/USB_AND_ADB.md) | USB / adb 接入手机 |
| [docs/LED_BUTTON.md](docs/LED_BUTTON.md) | 面板按键与关灯 |
| [docs/SFTP.md](docs/SFTP.md) | SFTP 文件传输 |
| [docs/LAN_IP.md](docs/LAN_IP.md) | LAN 地址为什么是 10.0.0.1 |
| [docs/BUILD_NOTES.md](docs/BUILD_NOTES.md) | 构建里那些"看起来奇怪"的地方为什么那么写 |

---

## 设计取舍

### 为什么是「跟随」而不是「锁定」

上游修了东西我们要能第一时间拿到。每 8 小时 CI 拉一次最新，上游推了新 commit，
最多 8 小时后我们的固件里就有了。

代价是稳定性不再由锁线保证 —— 所以**所有补丁必须能自我退休**：
上游哪天自己修好了，补丁要能安静退出，而不是把构建干掉。

feed 的锁定只保证「单次构建内部自洽」：每次构建开始时解析一次 sha，
整个构建过程锁死在那个点上，下次构建重新解析。
这样避免了构建中途上游改动导致产出「新旧混合」的固件。

### 为什么 USB 驱动要改内核 config 而不是 `.config`

这台板子的 USB 控制器是 **DWC3**（`compatible = "snps,dwc3"`），xHCI 用不上。

内核侧的 `CONFIG_USB_*` 全是 `=y`（内建），编译出来直接进内核镜像，
**没有 `.ko`** —— 所以 OpenWrt 这边不存在能选它们的包，
写进 `.config` 会被 `make defconfig` 静默丢掉。

真正需要写进 `.config` 的是用户态的部分：`kmod-usb-storage`、
`kmod-usb-hid`、`usbutils`、`adb` 这些。

详见 [docs/BUILD_NOTES.md](docs/BUILD_NOTES.md)。

---

## 致谢

* 上游固件：<https://github.com/crysister/rtl9617c-immortalwrt>
* 上游软件包：<https://github.com/crysister/rtl9617c-packages>
* honk / dae：<https://openwrt.daeuniverse.org/>
