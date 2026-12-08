# 构建笔记

这份文档记录构建里那些"看起来奇怪"的地方为什么那么写 —— 免得以后有人
（包括未来的我）"顺手优化"掉，然后踩同一个坑。

---

## 1. DTS 里的注释只能用 `//`，不能用 `#`

### 现象

补丁插的标记行写成：

```
	# PT1570-H10: map the panel buttons the way the stock DTB does
```

编译到 `target/linux install` 阶段才炸：

```
make[3] -C target/linux install
    ERROR: target/linux failed to build.
```

前面白跑一小时。

### 原因

OpenWrt 编译设备树走的是 `include/image.mk` 里的 `Image/BuildDTB/sub`：

```makefile
$(TARGET_CROSS)cpp -nostdinc -x assembler-with-cpp $(DTS_CPPFLAGS) ... -o $(2).tmp $(1)
$(LINUX_DIR)/scripts/dtc/dtc -O dtb -i$(dir $(1)) ... -o $(2) $(2).tmp
```

第一步是 `cpp`。在 `cpp -x assembler-with-cpp` 里，任何以 `#` 开头
**非合法指令**的行都是预处理错误：

```
Error: invalid preprocessing directive #PT1570-H10
```

第二步的 `dtc` 也一样 —— `scripts/dtc/dtc-lexer.l` 里注释严格定义成：

```
COMMENT  "/*"([^*]|\*+[^*/])*\*+"/"
LINECOMMENT "//".*\n
```

只有 `/* */` 和 `//` 两种。

### 修法

用 `//`。上游 DTS 用的也是 `//`（比如文件头的 SPDX 那行）。

合法的 `#` 行只有这些：

* `#include "..."` / `#define ...` 等 cpp 指令
* `#address-cells = <1>;` —— 这是**属性名**，不是行首注释

### 怎么防止再犯

* 补丁脚本 `004-*` 里插标记用 `//`，并留了向后兼容：
  检测到旧的 `#` 标记会自动换成 `//`。
* `scripts/build.sh` 和 CI 里都有一个检查：DTS 里不能有
  `^[[:space:]]*#[[:space:]]` 开头的行（排除 cpp 指令和属性名）。
  这个检查在**打补丁之后、编译之前**跑，所以几分钟就能发现问题，
  而不是编译一小时之后。

---

## 1b. CI 里的路径：`working-directory` 与路径前缀

### 现象

CI 的 **Configure** 步骤失败（前面 15 个步骤全过）：

```
awk: fatal: cannot open file `wrt/target/linux/rtl9617c/dts/rtl9617c-pt1570-h10-cu.dts'
      for reading: No such file or directory
```

### 原因

这个步骤已经有：

```yaml
      - name: Configure
        working-directory: wrt
```

但脚本里的路径又带了 `wrt/` 前缀：

```bash
KCFG="wrt/target/linux/rtl9617c/config-6.18"
DTSI="wrt/target/linux/rtl9617c/dts/rtk-taurus.dtsi"
```

实际就在找 `wrt/wrt/target/...` —— 自然找不到。

同一个步骤里还有两个错：

| 错误 | 说明 |
|---|---|
| `$DTS` 变量从未定义 | 它只在另一个 step（“Verify the patches really landed”）里定义过 —— 不同 step 不共享 shell 变量 |
| `$DTSI` 查错了文件 | `&usb3` 节点在板级 `rtl9617c-pt1570-h10-cu.dts` 里，不在 `rtk-taurus.dtsi` 里 |

### 两个文件的职责分工

| 文件 | 里面有什么 |
|---|---|
| `rtk-taurus.dtsi` | 公共的超级中断控制器定义，包含 `compatible = "snps,dwc3"` |
| `rtl9617c-pt1570-h10-cu.dts` | 板级配置，`&usb3` 节点在这里（含 `status = "okay"`） |

### 修法

1. 路径去掉 `wrt/` 前缀（步骤已在 `wrt/` 里）；
2. 显式定义 `$DTS`；
3. **步骤开头加一个预检** —— 把所有引用的文件一次性验一遍：

```bash
for f in \
  target/linux/rtl9617c/config-6.18 \
  target/linux/rtl9617c/dts/rtk-taurus.dtsi \
  target/linux/rtl9617c/dts/rtl9617c-pt1570-h10-cu.dts \
  ...
do
  [ -f "$f" ] || { echo "MISS $f"; MISSING="$MISSING $f"; }
done
```

失败时直接点名哪个文件缺失，并提示“本步骤的 working-directory 是 wrt，
路径里不要再加 wrt/ 前缀”——而不是让你在一堆 make 输出里挖。

### 一个快捷的自检脚本

把 CI 里所有 step 的 `working-directory` 和它用的路径对一遍，
发现“多余的 wrt/ 前缀”或“缺前缀”就报错。
每修一个 CI 问题都跑一遍。

---

## 2. BTF 要显式关掉 `KERNEL_DEBUG_INFO_REDUCED`

### 现象

`.config` 里明明写了 `CONFIG_KERNEL_DEBUG_INFO_BTF=y`，
`make defconfig` 跑完就没了：

```
Kconfig recursive dependency limitations ...
```

### 原因

上游 `config/Config-kernel.in`：

```
config KERNEL_DEBUG_INFO_BTF
    depends on KERNEL_DEBUG_INFO && !KERNEL_DEBUG_INFO_REDUCED
    select DWARVES

config KERNEL_DEBUG_INFO_REDUCED
    default y if !(TARGET_armsr || ... || TARGET_x86_64) || !BUILDBOT
    depends on KERNEL_DEBUG_INFO
```

`rtl9617c` **不在**那个白名单里 → `REDUCED` 默认 `y`
→ BTF 的 `depends` 不满足 → **Kconfig 直接把 BTF 从 `.config` 里删掉**。

### 修法

`configs/pt1570-h10-cu-2p5g.config` 里：

```conf
CONFIG_KERNEL_DEBUG_INFO=y
# CONFIG_KERNEL_DEBUG_INFO_REDUCED is not set
CONFIG_KERNEL_DEBUG_INFO_BTF=y
CONFIG_KERNEL_BPF_EVENTS=y
```

`REDUCED` 是个有 prompt 的 bool，用户显式设 `n` 优先于 default，
所以必须写 `# ... is not set`（不是 `=n`，虽然 `=n` 也行，但
`# ... is not set` 是 Kconfig 对 bool 关闭的标准写法）。

### 代价

内核 debug info 不再"精简"，BTF 需要完整 DWARF —— 编译变慢、
vmlinux 变大。对 honk/dae 这是必须的。

### 顺带

本地编译（非 `BUILDBOT`）也一样会被丢 —— 因为 default 里的
`|| !BUILDBOT` 会强制 `REDUCED=y`。所以本地和 CI 都需要这一行。

> 上游的 `include/kernel-defaults.mk` 会把 `.config` 里所有
> `CONFIG_KERNEL*` 符号（**包括注释掉的那些**）搬进内核的 `.config.target`：
>
> ```
> awk '/^(#[[:space:]]+)?CONFIG_KERNEL/{sub("CONFIG_KERNEL_","CONFIG_");print}' \
>     $(TOPDIR)/.config >> $(LINUX_DIR)/.config.target
> ```
>
> 所以 `# CONFIG_KERNEL_DEBUG_INFO_REDUCED is not set` 会变成
> `# CONFIG_DEBUG_INFO_REDUCED is not set` 传给内核 —— 正好是我们要的。

---

## 3. `make defconfig` 会把 LuCI 应用和主题吃掉

### 现象

刷出来的固件没有 PON 菜单，主题也不是 Argon。

### 原因

上游 `9e0de77` 把 `RTL9617C_COMMON_PACKAGES` 精简成：

```
"omcproxy rtl9617c-pon-control rtl9617c-pe-offload"
```

并加了一句注释：

```
"Optional LuCI apps, themes, translations, debug tools, and proxy
 kmods belong in .config."
```

包还在 feeds 里，但不再默认选中。而 CI 的流程是
`cp configs/xxx.config .config && make defconfig` —— 漏掉任何一个，
刷出来就少一块。

### 修法

`configs/pt1570-h10-cu-2p5g.config` 里把所有该有的包显式列出来。

---

## 4. 中文翻译的真正开关是 `CONFIG_LUCI_LANG_zh_Hans`

### 现象

`.config` 里写了 `CONFIG_PACKAGE_luci-i18n-xxx-zh-cn=y`，
`make defconfig` 跑完还是 `n`，界面全变英文。

### 原因

LuCI 的翻译包在 `luci.mk` 里是动态生成的：

```makefile
define Package/luci-i18n-$(LUCI_BASENAME)-$(1)
  HIDDEN:=1
  DEFAULT:=LUCI_LANG_$(2)||(ALL&&m)
  DEPENDS:=$(PKG_NAME)
endef
```

* `HIDDEN:=1` —— Kconfig 里没有 prompt，用户**没法**直接勾选；
* 默认值由语言开关 `LUCI_LANG_zh_Hans` 决定。

所以单写 `CONFIG_PACKAGE_luci-i18n-*-zh-cn=y` 不够 ——
`make defconfig` 会按默认值把这些符号重算一遍，开关没开就全被重置。

### 修法

```conf
CONFIG_LUCI_LANG_zh_Hans=y
```

打开它之后，所有 `luci-i18n-*-zh-cn` 会由默认值自动选中。
那些显式条目留着当双保险。

> 包名按 `LUCI_BASENAME` 拼，而 Argon 的 Makefile 写的是
> `LUCI_BASENAME:=argon-config`，所以是
> `luci-i18n-argon-config-zh-cn`，不是 `luci-i18n-argon-zh-cn`。

---

## 5. USB 驱动是**内建**的，`.config` 里选不到

### 为什么重要

第一次写 USB 检查时查的是 `CONFIG_PACKAGE_kmod-usb-xhci-hcd=y` 之类，
结果全是假阳性。

### 事实

* 内核侧 `CONFIG_USB_*` 全是 `=y`，编译出来直接进内核镜像，**没有 `.ko`**。
  所以 OpenWrt 这边**不存在**能选它们的包，写进 `.config` 是无效的
  （`make defconfig` 会直接丢掉）。
* 这台板子的控制器是 DWC3（`compatible = "snps,dwc3"`），**xHCI 用不上**。
* 包名要小心：
  * `kmod-usb-uas` ❌ → 实际叫 `kmod-usb-storage-uas` ✅
  * `kmod-fs-fuse` ❌ → 实际叫 `kmod-fuse` ✅
  * `kmod-usb-audio` ❌ → 这个树里**编不出来**（见下）

### `kmod-usb-audio` 为什么编不出来

* `target/linux/rtl9617c/config-6.18` 里一个 `CONFIG_SND` 都没有 —— 整个音频栈没编；
* `generic/config-6.18` 里也是 `# CONFIG_SND_USB_AUDIO is not set`；
* 而且 `kmod-usb-audio` 依赖 `AddDepends/sound` → `+kmod-sound-core`，
  那个包在 `rtl9617c` 上不存在。

手机 ADB 转发用不到 USB 音频。

### 检查要分两层

1. **内核侧**（内建，无 `.ko`）→ 查 `target/linux/rtl9617c/config-6.18`
2. **用户态**（真正的 OpenWrt 包）→ 查 `.config`

---

## 6. `grep -A2 '&usb3 {'` 会误报

### 原因

上游的写法是：

```
&usb3 {
	#address-cells = <1>;
	#size-cells = <0>;
	status = "okay";        ← 在第 4 行
	...
};
```

上下文行数是写死的（`-A2`），上游加一行属性就会误报
「`&usb3` 没有 `status = "okay"`」。

### 修法

抓整个节点块：

```awk
/^&usb3[ \t]*\{/ { inblock = 1 }
inblock && /status[ \t]*=[ \t]*"okay"/ { found = 1; inblock = 0 }
inblock && /^\};/ { inblock = 0 }
END { exit found ? 0 : 1 }
```

---

## 7. feed 要在 `feeds update` **之前**锁

### 为什么

上游 `feeds.conf.default` 里 rtl9617c 这个 feed 写的是 `;main`（跟着 main 走）。
于是 `feeds update` 会把 feed 本体和它底下的 submodule 全拉到
main 的最新 commit —— 构建到一半上游改了东西，编出来就是混合体。

### 怎么锁

`feeds.conf` 里那一行换成 `^<40 位 sha>` —— 这是 feeds 官方支持的语法
（见 `scripts/feeds` 的 `update_feed_via()`：给了 sha 就不更新这个 feed）。

`scripts/prepare_feeds.sh` 做四件事：

1. `git ls-remote` 解析出分支当前指向的 sha（不依赖本地 fetch 状态）
2. 生成 `feeds.conf`，把那行换成 `^<sha>`
3. 清掉 submodule 里的脏改动 —— 我们的补丁改的就是 submodule 里的文件，
   不清的话 `feeds update` 会报
   `Your local changes ... would be overwritten by checkout`
4. 把 feed 本体 + submodule 一起钉到那个 sha

### 「跟随」模式为什么也要锁

一次构建要好几个小时。构建中途 feed 指针变了，编出来的固件
"半个新、半个旧" —— 这种固件出问题时没法复现，也没法排查。

所以：**每次构建开始时解析一次，之后整个构建锁死在那个点上**。
下一次构建重新解析，自然就拿到上游最新的了。

---

## 8. 补丁脚本的自我退休

上游会改。如果我们的补丁"锚点找不到"就 `exit 1`，那上游一个无关的
格式调整就能干掉整次构建（这个坑踩过两次，CI 挂在 "Apply our patches"）。

所以每个补丁分三种情况：

| 情况 | 处理 |
|---|---|
| 找到要改的那一行 | 改掉，幂等 |
| 找不到，但上游已经不需要这个补丁了 | 打印一条说明，**正常退出** |
| 找不到，但上游仍然有问题 | 报错退出（真问题，不该放过） |

具体的判据在每个补丁的注释里写着。

---

## 9. 配置文件要先自己查一遍语法

`make defconfig` 报的是 `missing separator`，看不出是哪一行坏了
（坏掉的行通常是编辑时混进去的行号/工具标记）。

所以在 `make defconfig` 之前先用一个 python 脚本扫一遍 kconfig 语法，
直接指出行号。`scripts/build.sh` 和 CI 里都有这一步。

---

## 10. `libstdcpp` 不是 `libstdcpp6`

`libstdcpp6` 是别的 target feed 里的**发布产物名**
（`libstdcpp6-14.4.0-r5.apk`）。OpenWrt 内部的**包名**是 `libstdcpp` ——
定义它的是 `define Package/libstdcpp`，产出的文件才叫 `libstdcpp6-*.apk`。

在 `.config` 里要写：

```conf
CONFIG_PACKAGE_libstdcpp=y
```

写 `CONFIG_PACKAGE_libstdcpp6=y` 会被 `make defconfig` 丢掉。
