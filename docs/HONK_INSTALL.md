# 装 honk（含 doona 网页界面）

> honk 是 dae 的后继引擎，内置 doona 网页 UI。
> 官方文档：<https://openwrt.daeuniverse.org/>

## 一条命令

```sh
ssh root@10.0.0.1 '/usr/libexec/honk-install.sh'
```

这个脚本是固件的一部分（`overlay/usr/libexec/honk-install.sh`），刷完机就有。

## 前置条件（编译期已满足）

honk 是 eBPF 程序，靠 **BTF** 读内核类型信息。内核没 BTF 就跑不起来。

我们的固件已经带好了 —— `configs/pt1570-h10-cu-2p5g.config` 里：

```conf
CONFIG_KERNEL_DEBUG_INFO_BTF=y
# CONFIG_KERNEL_DEBUG_INFO_REDUCED is not set
```

> ★ 第二行是关键 ★
> `KERNEL_DEBUG_INFO_BTF` 依赖 `!KERNEL_DEBUG_INFO_REDUCED`。
> `REDUCED` 对不在白名单里的 target 默认 `y`，
> `make defconfig` 会把 BTF 悄悄丢掉。
> 显式写 `# CONFIG_KERNEL_DEBUG_INFO_REDUCED is not set` 才能留住。

验证：

```sh
ls -la /sys/kernel/btf/vmlinux
# -r--r--r-- 1 root root 3637697 ... /sys/kernel/btf/vmlinux   ← 有这个才行
```

## 脚本做了什么

| 步骤 | 内容 |
|---|---|
| 1/6 | 检查 `/sys/kernel/btf/vmlinux`，没有就直接退出 |
| 2/6 | 装 daeuniverse 公钥、加软件源、`apk update` |
| 3/6 | 处理缺依赖（见下面） |
| 4/6 | `apk add honk@daeuniverse ...` |
| 5/6 | 关掉 nfqueue（我们内核没编那个模块） |
| 6/6 | `uci set honk.config.enabled=1`、启动、开机自启 |

## 缺依赖的问题

`apk add honk@daeuniverse ...` 会失败：

```
ERROR: unable to select packages:
  kmod-nfnetlink-queue (no such package)
  kmod-nft-queue (no such package)
  libstdcpp6 (no such package)
```

原因：`honk` 的依赖是按 **OpenWrt 25.12** 那套源算的。
我们跑的是 **ImmortalWrt SNAPSHOT**，源里没有这三个包。

### 两个 kmod（空虚拟包顶掉）

```sh
apk add --virtual kmod-nft-queue
apk add --virtual kmod-nfnetlink-queue
```

这俩是**内核模块**，我们内核确实没有（见第 4 节），
但默认配置不开 nfqueue 就用不到，所以空包顶掉是安全的。

### libstdcpp（已经编进固件了）

honk-core 是 C++ 程序，动态链接 `libstdc++.so.6`。
用虚拟包顶会直接跑不起来：

```
Error loading shared library libstdc++.so.6: No such file or directory
Error relocating /usr/bin/honk-core: __cxa_begin_catch: symbol not found
```

**我们的固件里已经带了这个库** —— `configs/pt1570-h10-cu-2p5g.config` 里：

```conf
CONFIG_PACKAGE_libstdcpp=y
```

> ★ 包名是 `libstdcpp`，不是 `libstdcpp6` ★
> `libstdcpp6` 是别的 target feed 里的**发布产物名**，
> OpenWrt 内部的包名是 `libstdcpp` —— 定义它的是 `define Package/libstdcpp`，
> 产出的文件才叫 `libstdcpp6-*.apk`。

> 旧仓库的做法是运行时从 `mediatek/filogic` 的 target feed 手动拷
> `.apk`（还得 `--allow-untrusted`），特别脆。现在直接编进固件了。

如果还是报缺（换了别的固件），手动补：

```sh
uclient-fetch -q -O /tmp/libstdcpp6.apk --timeout=60 \
    https://downloads.immortalwrt.org/snapshots/targets/mediatek/filogic/packages/libstdcpp6-14.4.0-r5.apk
apk add --allow-untrusted /tmp/libstdcpp6.apk
```

## 关掉 nfqueue

我们内核**没有** `nfnetlink_queue` / `nft_queue` 模块
（`/proc/kallsyms` 里查不到，modprobe 也没用）。
但默认配置开了：

```sh
cp /etc/honk/config.dae /etc/honk/config.dae.orig
sed -i 's/^    nfqueue_enable: true/    nfqueue_enable: false/' /etc/honk/config.dae
```

> `nfqueue_enable` 的作用是「把 LAN 侧有歧义的首个 UDP 包扣在 NFQUEUE 里等判定」。
> 关掉它不影响常规 TCP/UDP 代理，只是 UDP 首包不再走 NFQUEUE。
>
> 想开的话得编译内核，加 `CONFIG_NFQUEUE` + `CONFIG_NFT_QUEUE`，
> 然后装对应的 kmod（我们目前的固件没编进去）。

安装脚本会自动做这一步。

## 启动 + 开机自启

```sh
uci set honk.config.enabled=1
uci commit honk
/etc/init.d/honk start
```

> `enabled` 决定**开机**是否自动启动。
> 包本身不带这个选项，是它的 uci-defaults 脚本在首次安装时设成 `0`。
> `rc.d` 链接一直都在（`S99honk`），开机总会跑，脚本内部再看这个选项。

验证：

```sh
/etc/init.d/honk status     # running
ps w | grep honk-core
logread | grep honk
```

正常启动的日志长这样：

```
INFO honk_core: honk-core v0.1.0-beta.7 starting
INFO honk_core::daens: Created dae0/dae0peer link pair kind=Netkit
INFO honk_core::ebpf::real::attach: Kernel 6.18.64 supports bpf_redirect_peer, enabling
INFO honk_core::ebpf::real::attach: Attached 6 required cgroup programs to /sys/fs/cgroup
INFO honk_core::ebpf::real::attach: eBPF loaded and attached
INFO honk_core::ebpf::real: dae0_ingress attached and link held
INFO honk_core: Using eBPF TC redirect datapath (tproxy_mark=0x8000000)
INFO honk_core: DNS forwarder ready
INFO honk_core: listen=0.0.0.0:9527 native API listener ready
INFO honk_core::clash_api: clash API listening on http://127.0.0.1:9090
INFO honk_core: honk-core is running.
INFO honk_core::control::lifecycle: Control plane listening for TPROXY TCPv4 on 0.0.0.0:12345
```

## 用 doona

浏览器打开（**用 IP，不要用域名** —— honk 会拒绝 `openwrt.lan` 这类主机名）：

```
http://10.0.0.1:9527/
```

- 根路径会 **307 跳转**到 `/ui/`，是正常的。
- 首次访问创建管理员账户。
- 之后就能加节点/订阅、配路由规则。

端口 9527 在 LAN 侧开放（`input_lan` 默认放行），WAN 侧不开（fw4 默认 drop）。

> LuCI 里也有「服务 → dae honk」页面，可以启停、看日志。
> 但配置编辑在 doona 网页界面里做。

## 常见问题

| 现象 | 原因 | 怎么办 |
|---|---|---|
| `invalid preprocessing directive` | DTS 里有 `#` 开头的注释 | 见 `docs/BUILD_NOTES.md`，`#` 要改成 `//` |
| `This kernel has no BTF of its own` | 内核没 BTF | 编译时开 `CONFIG_KERNEL_DEBUG_INFO_BTF=y` |
| `libstdc++.so.6: No such file` | 没编 `libstdcpp` | 见上面「libstdcpp」一节 |
| `kmod-nft-queue (no such package)` | 源里没有 | 建空虚拟包（脚本自动做） |
| 9527 打不开 | 用了域名 | 换成 IP |
| 9527 返回 307 | 正常跳转 | 跟到 `/ui/` 就行 |
| `honk-core is running` 但不走代理 | 没配节点 | doona 里加节点，默认全直连 |
