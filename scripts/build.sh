#!/bin/bash
# =============================================================================
# build.sh —— PT1570-H10-CU-2P5G 固件构建
#
# 做法（和旧仓库最大的区别）：
#   1. 拉**上游最新**的 crysister/rtl9617c-immortalwrt（不是锁定 commit）
#   2. 拉**上游最新**的 crysister/rtl9617c-packages feed
#   3. 套我们的 overlay（honk-install / usb-adb-helper / daeuniverse 源）
#   4. 套我们的 .config（Argon / 10.0.0.1 / USB / SFTP / BTF）
#   5. 编译出 sysupgrade.itb / recovery.itb
#
# ★ 为什么是"跟随"而不是"锁定" ★
#   上游修了东西我们要能第一时间拿到 —— 每天 CI 拉一次最新，
#   上游推了新 commit，第二天我们的固件里就有了。
#   代价是稳定性不再由锁线保证，所以要有断言兜底：
#   上游 2026-12 已把面板按键、lights_toggle、image/Makefile 包名全修完，
#   patches/ 目录已删除，第 4 步只保留"上游现状自检"。
#
# 用法：
#   bash scripts/build.sh
#
# 环境变量：
#   WRT          源码树目录（默认 <项目>/build/wrt）
#   UPSTREAM_REF 上游 ref（默认 configs/upstream-tracking.conf 里的分支）
#   FEED_REF     feed ref（默认同上）
#   PIN_TREE     临时锁定上游 commit（默认空 = 跟随）
#   PIN_FEED     临时锁定 feed commit（默认空 = 跟随）
#   JOBS         并行编译任务数（默认 nproc）
#   SKIP_PATCH   设为 1 则跳过打补丁（对照实验）
# =============================================================================
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PROJ="$(cd "$HERE/.." && pwd)"

WRT="${WRT:-$PROJ/build/wrt}"
CONF="$PROJ/configs/upstream-tracking.conf"
CONFIG_SEED="$PROJ/configs/pt1570-h10-cu-2p5g.config"

JOBS="${JOBS:-$(nproc 2>/dev/null || echo 4)}"
SKIP_PATCH="${SKIP_PATCH:-0}"

# ---- 读跟踪配置 ----
# 这个文件会被 source 进 shell，变量值不能带尾随的 \r。
# 万一有人在 Windows 上编辑过（CRLF），去掉尾随的 \r 再用 ——
# 否则 git checkout 出来的 sha 永远和实际 HEAD 对不上。
if [ -f "$CONF" ]; then
    # shellcheck disable=SC1090
    . "$CONF"
    for v in TREE_REPO TREE_BRANCH TREE_COMMIT FEED_REPO FEED_BRANCH FEED_COMMIT; do
        eval "val=\${$v:-}"
        eval "$v=\${val%\$'\\r'}"
    done
fi

TREE_REPO="${TREE_REPO:-https://github.com/crysister/rtl9617c-immortalwrt.git}"
TREE_BRANCH="${TREE_BRANCH:-master}"
FEED_REPO="${FEED_REPO:-https://github.com/crysister/rtl9617c-packages.git}"
FEED_BRANCH="${FEED_BRANCH:-main}"

# PIN_* 优先于配置文件里的 *_COMMIT
TREE_REF="${PIN_TREE:-${TREE_COMMIT:-$TREE_BRANCH}}"
FEED_REF="${PIN_FEED:-${FEED_COMMIT:-$FEED_BRANCH}}"

step() { echo; echo "=============================================="; echo ">>> $*"; echo "=============================================="; }
die()  { echo "ERROR: $*" >&2; exit 1; }

echo "PT1570-H10-CU-2P5G firmware builder"
echo "  tree : $TREE_REPO @ $TREE_REF"
echo "  feed : $FEED_REPO @ $FEED_REF"
echo "  dir  : $WRT"
echo "  jobs : $JOBS"

# =============================================================================
step "1/7  获取上游源码树"
# =============================================================================
if [ -d "$WRT/.git" ]; then
    echo "  复用已有源码树，拉取最新"
    git -C "$WRT" fetch --depth 1 origin "$TREE_REF" 2>/dev/null \
        || git -C "$WRT" fetch --tags origin 2>/dev/null \
        || git -C "$WRT" fetch origin 2>/dev/null \
        || echo "  (fetch 失败，使用本地已有状态)"
    git -C "$WRT" checkout -f "$TREE_REF" 2>/dev/null \
        || git -C "$WRT" reset --hard "$TREE_REF" 2>/dev/null \
        || git -C "$WRT" checkout -f FETCH_HEAD 2>/dev/null \
        || echo "  (checkout 失败，使用本地 HEAD)"
else
    mkdir -p "$(dirname "$WRT")"
    git init -q "$WRT" || die "git init 失败"
    git -C "$WRT" remote add origin "$TREE_REPO" 2>/dev/null || true
    git -C "$WRT" fetch --depth 1 origin "$TREE_REF" 2>/dev/null \
        || git -C "$WRT" fetch --tags origin \
        || die "fetch 上游失败：$TREE_REPO ($TREE_REF)"
    git -C "$WRT" checkout -f "$TREE_REF" \
        || git -C "$WRT" checkout -f FETCH_HEAD \
        || die "checkout $TREE_REF 失败"
fi
TREE_SHA="$(git -C "$WRT" rev-parse HEAD 2>/dev/null || echo unknown)"
echo "  上游 tree commit: $TREE_SHA"
git -C "$WRT" log --oneline -1 || true

[ -f "$WRT/package/base-files/files/bin/config_generate" ] \
    || die "$WRT 不是 OpenWrt 源码树"

# =============================================================================
step "2/7  安装 feeds"
# =============================================================================
cd "$WRT"

# 上游 feeds.conf.default 里 rtl9617c 这个 feed 写的是 ";main"（跟着 main 走）。
# 我们在 prepare_feeds.sh 里把它钉到**本次解析出来的那个 commit** ——
# 这样一次构建内部是自洽的（feed 和它的 submodule 不会在构建中途漂移），
# 但每次新构建都会重新解析到上游的最新。
WRT="$WRT" FEED_REF="$FEED_REF" FEED_REPO="$FEED_REPO" \
    bash "$HERE/prepare_feeds.sh" || die "feeds 准备失败"

./scripts/feeds update -a || die "feeds update 失败"
./scripts/feeds install -a || die "feeds install 失败"

# feed 锁定后的状态自检
if [ -d "$WRT/feeds/rtl9617c/.git" ]; then
    GOT_FEED="$(git -C "$WRT/feeds/rtl9617c" rev-parse HEAD 2>/dev/null || echo unknown)"
    echo "  feed commit: $GOT_FEED"
    echo "  pon-control: $(git -C "$WRT/feeds/rtl9617c/rtl9617c-pon-control" rev-parse --short HEAD 2>/dev/null || echo '?')"
    # submodule 指针必须和 feed 本体带的指针一致
    git -C "$WRT/feeds/rtl9617c" submodule status --recursive > "$WRT/.substat.tmp" 2>/dev/null || true
    BAD="$(awk 'substr($0,1,1) != " " { printf "  %s (%s)\n", $2, substr($0,1,1) }' "$WRT/.substat.tmp" 2>/dev/null)"
    rm -f "$WRT/.substat.tmp"
    [ -z "$BAD" ] || die "submodule 指针不对：
$BAD"
    echo "  OK 所有 submodule 指针匹配"
fi

# =============================================================================
step "3/7  检查 Rust 工具链"
# =============================================================================
# feeds 里的 rtl9617c-pon-control 有一个 Rust crate（OMCI 静态库），
# 用 host cargo 交叉编译成 aarch64-unknown-linux-musl。
if ! command -v cargo >/dev/null 2>&1 \
   && [ ! -x "$HOME/.cargo/bin/cargo" ]; then
    cat >&2 <<'EOF'
ERROR: 找不到 cargo。

  feeds/rtl9617c/rtl9617c-pon-control 需要 Rust 交叉编译 OMCI 静态库
  （目标 aarch64-unknown-linux-musl）。请先安装：

    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | \
        sh -s -- -y --profile minimal --default-toolchain stable
    source "$HOME/.cargo/env"
    rustup target add aarch64-unknown-linux-musl

EOF
    die "缺少 Rust 工具链"
fi
CARGO="$(command -v cargo || echo "$HOME/.cargo/bin/cargo")"
echo "  cargo : $CARGO ($("$CARGO" --version 2>/dev/null))"
if ! rustup target list --installed 2>/dev/null | grep -q aarch64-unknown-linux-musl; then
    echo "  WARNING: 没有 aarch64-unknown-linux-musl target，尝试安装"
    rustup target add aarch64-unknown-linux-musl 2>/dev/null \
        || echo "  (rustup 不可用，若编译报 target not found 请手动装)"
fi

# =============================================================================
step "4/7  上游现状自检（patches/ 已清空，不再改源码）"
# =============================================================================
if [ "$SKIP_PATCH" = "1" ]; then
    echo "  SKIP_PATCH=1 —— 跳过（对照实验用）"
else
    for d in kernel userspace target; do
        for p in "$PROJ"/patches/$d/*.sh; do
            [ -f "$p" ] || continue
            echo "  --- $(basename "$p") ---"
            WRT="$WRT" bash "$p" || die "补丁失败：$(basename "$p")"
        done
    done

    # ─────────────────────────────────────────────────────────────────────
    # 补丁落地自检
    #
    # 出现过"补丁脚本跑过了但文件没变"的情况，结果编译到最后打包时
    # 还是同样的错，白跑一小时。所以这里逐项确认改动真的写进了源码树。
    # ─────────────────────────────────────────────────────────────────────
    echo "  --- 自检：上游现状是否还是我们期望的 ---"

    # (1) 面板按键映射
    #
    #   症状：按面板上的灯键，预期所有灯熄灭，实际是 WPS 灯开始闪。
    #   原因：上游 DTS 把 bank3 bit7（原厂 btn_led，关灯键）映射成了
    #         KEY_WPS_BUTTON —— 内核按 key code 翻译出 BUTTON=wps，
    #         于是走了 /etc/rc.button/wps → /etc/rc.wps/* 那条 WPS 链。
    #
    #   期望（与原厂 DTB 一致）：
    #     bank3 bit7 = KEY_LIGHTS_TOGGLE  （关灯）
    #     bank3 bit3 = KEY_WPS_BUTTON     （WPS）
    DTS="$WRT/target/linux/rtl9617c/dts/rtl9617c-pt1570-h10-cu.dts"
    [ -f "$DTS" ] || die "找不到 $DTS"

    PY_LED="$(command -v python3 || command -v python)"
    if [ -z "$PY_LED" ]; then
        echo "      WARNING: 找不到 python，跳过按键配对检查"
    else
        LED_PAIRS="$("$PY_LED" - "$DTS" <<'PYEOF'
import re
import sys

text = open(sys.argv[1], encoding="utf-8", errors="ignore").read()

m = re.search(r"gpio-keys\s*\{(.*?)\n\t\};", text, re.S)
if not m:
    print("NOGPIOKEYS")
    sys.exit(0)

body = m.group(1)
pairs = {}
for km in re.finditer(r"(\w+)\s*\{(.*?)\n\t\t\};", body, re.S):
    code = re.search(r"linux,code\s*=\s*<(\w+)>", km.group(2))
    gpio = re.search(r"gpios\s*=\s*<&gpio_bank(\d+)\s+(\d+)", km.group(2))
    if code and gpio:
        pairs[(gpio.group(1), gpio.group(2))] = code.group(1)

want_led = pairs.get(("3", "7"))
want_wps = pairs.get(("3", "3"))
print("%s %s" % (want_led or "?", want_wps or "?"))
PYEOF
)"
        case "$LED_PAIRS" in
            NOGPIOKEYS)
                die "$DTS 里找不到 gpio-keys 节点 —— 面板按键完全没生效"
                ;;
            "KEY_LIGHTS_TOGGLE "*)
                echo "      OK: bank3 bit7 = KEY_LIGHTS_TOGGLE（关灯键）"
                ;;
            *)
                die "$DTS 里 bank3 bit7 的 key code 是 '${LED_PAIRS%% *}'，不是 KEY_LIGHTS_TOGGLE
     按面板灯键会走 WPS 那条链（WPS 灯闪），而不是全灭。"
                ;;
        esac
        case "$LED_PAIRS" in
            *" KEY_WPS_BUTTON")
                echo "      OK: bank3 bit3 = KEY_WPS_BUTTON（WPS 键）"
                ;;
            *)
                echo "      NOTE: bank3 bit3 的 key code 是 '${LED_PAIRS##* }'，不是 KEY_WPS_BUTTON"
                echo "        —— 面板上的另一个键不做 WPS（不影响关灯）"
                ;;
        esac
    fi

    # ─────────────────────────────────────────────────────────────────────
    # ★ DTS 里不能有 "#" 开头的文字注释 ★
    #
    # DTS 是先过 cpp（-x assembler-with-cpp）再过 dtc 的，
    # cpp 眼里 "#" 开头的是**预处理指令**。任何非法的 "# 某某"
    # 都会让 cpp 报错，整个 DTB 编译失败：
    #
    #     Error: invalid preprocessing directive #PT1570-H10
    #
    # 这个坑踩过一次 —— 补丁自己插的标记行用了 "#"，
    # 结果编译到 target/linux install 阶段才炸（前面白跑一小时）。
    #
    # 合法的 "#" 行只有：cpp 指令（#include/#define/...）
    # 和属性名（#address-cells = <1>; 这种，不是行首注释）。
    # ─────────────────────────────────────────────────────────────────────
    BAD_HASH="$(
        grep -nE '^[[:space:]]*#[[:space:]]' "$DTS" \
        | grep -vE '^[[:space:]]*[0-9]+:[[:space:]]*#[[:space:]]*(include|define|undef|if|ifdef|ifndef|elif|else|endif|line)[[:space:]]' \
        | grep -vE '^[[:space:]]*[0-9]+:[[:space:]]*#[A-Za-z][A-Za-z0-9_-]*[[:space:]]*=' \
        || true
    )"
    if [ -n "$BAD_HASH" ]; then
        echo "$BAD_HASH" | while IFS= read -r l; do
            echo "      $l"
        done
        die "$DTS 里有 '#' 开头的注释行 —— cpp 会把它当预处理指令，
     报错 'invalid preprocessing directive'，DTB 编译不过。
     修法：把这些行改成 '//' 注释。"
    fi
    echo "      OK DTS 里没有会让 cpp 报错的 '#' 注释行"

    # (2) lights_toggle 的 USB 灯恢复
    #
    # 上游写死了 R10 才有的 LED_USB1，这台机器只有 LED_USB0 ——
    # 不修的话按第二次恢复时 USB 灯回不来。
    LT="$WRT/target/linux/rtl9617c/base-files/etc/rc.button/lights_toggle"
    [ -f "$LT" ] || die "找不到 $LT"
    if grep -q 'LED_USB0' "$LT"; then
        echo "      OK: lights_toggle 会恢复实际存在的 USB 灯"
    elif ! grep -q 'LED_USB1' "$LT"; then
        echo "      OK: lights_toggle 已不含写死的 LED_USB1（上游自己改了）"
    else
        die "$LT 里写死了 LED_USB1 —— 这台机器只有 LED_USB0，
     关灯后再按一次恢复时 USB 灯不会回来。"
    fi

    # (3) image/Makefile 里的过期包名
    IMG="$WRT/target/linux/rtl9617c/image/Makefile"
    [ -f "$IMG" ] || die "找不到 $IMG"
    if grep -q 'mtr-nojson' "$IMG" && grep -qE 'socat conntrack$' "$IMG"; then
        echo "      OK: image/Makefile 包名已修正"
    elif ! grep -qE '(^|[[:space:]])mtr([[:space:]]|$)' "$IMG" \
         && ! grep -q 'conntrack-tools' "$IMG"; then
        echo "      OK: image/Makefile 已不含失效包名（上游已改）"
    else
        echo "ERROR: $IMG 里仍有已失效的包名" >&2
        grep -nE 'mtr|conntrack' "$IMG" >&2 || true
        exit 1
    fi
fi

# =============================================================================
step "5/7  覆盖 overlay"
# =============================================================================
# overlay 下的路径相对于固件根目录；安装到 target 的 base-files。
#
# 我们放进去的东西：
#   /etc/apk/keys/daeuniverse.pem   —— honk 的软件源公钥
#   /etc/apk/repositories.d/daeuniverse.list —— honk 的软件源
#   /usr/libexec/honk-install.sh     —— 一键装 honk 的脚本
#   /usr/libexec/usb-adb-helper.sh   —— USB/adb 的检查脚本
WRT="$WRT" bash "$HERE/overlay.sh" apply || die "overlay 安装失败"

# =============================================================================
step "6/7  配置"
# =============================================================================
cd "$WRT"
[ -f "$CONFIG_SEED" ] || die "缺少配置种子 $CONFIG_SEED"

# ★ 先检查配置文件本身是不是合法的 kconfig 语法。
#   make defconfig 报的是 "missing separator"，看不出是哪一行坏了，
#   而坏掉的行通常是编辑时混进去的行号/工具标记。在这里直接指出行号。
PY="$(command -v python3 || command -v python)"
[ -n "$PY" ] || die "找不到 python3 / python"
"$PY" - "$CONFIG_SEED" <<'PYEOF' || die "配置文件语法非法"
import re
import sys

path = sys.argv[1]
bad = []
for i, line in enumerate(open(path, encoding='utf-8').read().split('\n'), 1):
    s = line.strip()
    if not s or s.startswith('#'):
        continue
    # kconfig 符号名允许连字符：CONFIG_PACKAGE_luci-app-firewall=y 合法
    if not re.match(r'^[A-Za-z_][A-Za-z0-9_-]*=', s):
        bad.append((i, line))
if bad:
    print('ERROR: 配置文件里有非法行：', file=sys.stderr)
    for i, l in bad:
        print('  line %d: %r' % (i, l), file=sys.stderr)
    sys.exit(1)
print('  OK: 配置文件语法合法')
PYEOF

cp "$CONFIG_SEED" .config
make defconfig || die "make defconfig 失败"

echo
echo "=== 目标设备 ==="
grep -E '^CONFIG_TARGET_(rtl9617c|MULTI|PER_DEVICE)' .config | head -10
grep -E '^CONFIG_TARGET_DEVICE' .config | head -10 || true
echo "=== 关键包 ==="
grep -E '^CONFIG_PACKAGE_(wpad|kmod-rtw89|kmod-rtl9617c-wfo|rtl9617c-pon-control|luci-theme-argon|adb)' .config | head -20

# ★ 上游把 LuCI 应用、主题、中文语言包全部移出了镜像默认包，
#   改为"由 .config 决定"。漏掉任何一个，刷出来的固件就少一块界面。
echo "=== 用户界面必须存在的包 ==="
MISSING=""
for p in luci-app-rtl9617c-pon luci-app-rtl9617c-qos-v2 \
         luci-app-rtl9617c-pe luci-theme-argon \
         uhttpd luci luci-mod-status rtl9617c-pon-control omcproxy; do
    if grep -q "^CONFIG_PACKAGE_${p}=y$" .config; then
        echo "  OK $p"
    else
        MISSING="$MISSING $p"
    fi
done
[ -z "$MISSING" ] || die "配置里缺少这些包（刷出来会缺界面）：$MISSING"

# ★ 中文翻译包的判定要单独处理。
#
#   LuCI 的翻译包是 luci.mk 里动态生成的：
#
#     define Package/luci-i18n-$(LUCI_BASENAME)-$(1)
#       HIDDEN:=1
#       DEFAULT:=LUCI_LANG_$(2)||(ALL&&m)
#       DEPENDS:=$(PKG_NAME)
#     endef
#
#   它们是 HIDDEN 的（Kconfig 里没有 prompt，用户不能直接勾选），默认值
#   由语言开关 LUCI_LANG_zh_Hans 决定。所以：
#
#     * 如果 .config 里连 luci-i18n-xxx-zh-cn 这个符号都没有，
#       说明 feeds 里没有这个包 —— 这才是真正的问题，要报错；
#     * 如果符号在、但值不是 y，说明语言开关没打开 —— 也要报错，
#       但要给出正确的修法（打开 CONFIG_LUCI_LANG_zh_Hans）。
echo "=== 中文翻译 ==="
if grep -q '^CONFIG_LUCI_LANG_zh_Hans=y$' .config; then
    echo "  OK CONFIG_LUCI_LANG_zh_Hans=y（简体中文已启用）"
else
    die "没打开简体中文：.config 里缺少 CONFIG_LUCI_LANG_zh_Hans=y
     （LuCI 的翻译包是 HIDDEN 的，只能靠这个语言开关选中；
       直接在 .config 里手写一个马上会被 defconfig 丢掉的行）"
fi

# ★ Kconfig 对"没选中"的符号有两种写法：
#     CONFIG_PACKAGE_xxx=n
#     # CONFIG_PACKAGE_xxx is not set
#   判断"符号存不存在"时两种都要认，只查 "=" 会把"已存在但被关掉"
#   误判成"包不存在"，报错方向就反了。
pkg_symbol_exists() {
    grep -q "^CONFIG_PACKAGE_${1}=" .config \
        || grep -q "^# CONFIG_PACKAGE_${1} is not set$" .config
}

for p in luci-i18n-base-zh-cn luci-i18n-firewall-zh-cn \
         luci-i18n-package-manager-zh-cn \
         luci-i18n-argon-config-zh-cn; do
    if ! pkg_symbol_exists "$p"; then
        die "feeds 里没有 ${p} —— 这个翻译包不存在，检查 luci/feeds 是否装全了"
    fi
    if grep -q "^CONFIG_PACKAGE_${p}=y$" .config; then
        echo "  OK $p"
    else
        die "${p} 没有被选中 —— 检查 CONFIG_LUCI_LANG_zh_Hans 是否为 y"
    fi
done

# ─────────────────────────────────────────────────────────────────────────────
# USB / SFTP / dae-honk 内核前提 的校验
#
# 这几样东西有个共同点：**内核侧的部件坏了，运行时再装软件也救不回来**。
#   * USB 的 kmod 是 .ko，必须和内核 vermagic 一致；
#   * SFTP 的 sftp-server helper 必须进镜像；
#   * honk 要内核有 BTF，而 BTF 是编译期决定的 —— 运行时 apk add honk
#     只会得到 "This kernel has no BTF of its own"。
#
# 所以这里逐项确认，少一个就直接失败，别等刷进去才发现。
echo "=== USB ==="
#
# ★ 这里要分清两件事：
#
#   1. 内核侧 —— CONFIG_USB_* 全是 =y（内建），编译进内核镜像，
#      没有 .ko。这台板子的控制器是 DWC3（compatible = "snps,dwc3"），
#      xHCI 用不上。
#
#   2. 用户态 / 可选功能 —— 这些是真正的 OpenWrt 包，必须进镜像。
#
# 所以下面只检查第 2 类。检查第 1 类会得到假阳性：
#
#   * kmod-usb-xhci-hcd —— 有 HIDDEN:=1，用户在 menuconfig 里选不到；
#     而且 CONFIG_USB_XHCI_HCD=y 是内建，包是空的。
#   * kmod-usb-uas —— 包名不对，这个树里叫 kmod-usb-storage-uas。
#   * kmod-usb-audio —— 需要 CONFIG_SND_USB_AUDIO，而 rtl9617c 的内核
#     config 里一个 CONFIG_SND 都没有（音频栈没编），编不出来。
USB_MISSING=""
for p in kmod-usb-core kmod-usb-dwc3 \
         kmod-usb-storage kmod-usb-storage-uas kmod-usb-serial \
         kmod-usb-net kmod-usb-hid \
         kmod-fs-ext4 kmod-fs-vfat kmod-fs-exfat kmod-fs-ntfs3 \
         usbutils adb; do
    if grep -q "^CONFIG_PACKAGE_${p}=y$" .config; then
        echo "  OK $p"
    else
        USB_MISSING="$USB_MISSING $p"
    fi
done
[ -z "$USB_MISSING" ] || die "USB 相关的包没进镜像：$USB_MISSING"

# 内核侧的 USB 能力：这些是**内建**在 target/linux/rtl9617c/config-6.18
# 里的，必须=y，否则 USB 根本用不了（而且它们没有对应的 .ko 包，
#没法在 .config 里补）。
echo "  --- 内核侧（内建，无 .ko）---"
KCFG="$WRT/target/linux/rtl9617c/config-6.18"
KERNEL_USB_MISSING=""
for k in CONFIG_USB_DWC3 CONFIG_USB_DWC3_HOST CONFIG_USB_STORAGE \
         CONFIG_USB_UAS CONFIG_USB_LEDS_TRIGGER_USBPORT; do
    if grep -q "^${k}=y$" "$KCFG"; then
        echo "    OK $k=y"
    else
        KERNEL_USB_MISSING="$KERNEL_USB_MISSING $k"
    fi
done
[ -z "$KERNEL_USB_MISSING" ] || die "内核 config 里缺 $KERNEL_USB_MISSING
     USB 驱动是**内建**的（没有 .ko），必须在 target/linux/rtl9617c/config-6.18 里
     直接改 —— .config 里补不了。"

# USB 控制器必须是 DWC3 并且在 DTS 里启用 —— 这个错了 USB 插上不认。
DTSI="$WRT/target/linux/rtl9617c/dts/rtk-taurus.dtsi"
if ! grep -q 'compatible = "snps,dwc3"' "$DTSI"; then
    die "DTS 里找不到 DWC3 控制器（compatible = \"snps,dwc3\"）—— USB 用不了"
fi
#
# ★ 这里不能用 `grep -A2 '&usb3 {'` —— 上游的写法是：
#
#     &usb3 {
#         #address-cells = <1>;
#         #size-cells = <0>;
#         status = "okay";        ← 在第 4 行，-A2 看不到
#
# 上下文行数是写死的，上游加一行属性就会误报。
# 正确做法：抓整个节点块（从 &usb3 { 到对应的 };）再看里面有没有
# status = "okay"。
if ! awk '
    /^&usb3[ \t]*\{/ { inblock = 1 }
    inblock && /status[ \t]*=[ \t]*"okay"/ { found = 1; inblock = 0 }
    inblock && /^\};/ { inblock = 0 }
    END { exit found ? 0 : 1 }
' "$DTS"; then
    die "DTS 里 &usb3 节点没有 status = \"okay\" —— USB 口不会工作"
fi
echo "    OK USB 控制器是 DWC3 且 &usb3 已启用"

echo "=== SFTP ==="
if grep -q '^CONFIG_PACKAGE_openssh-sftp-server=y$' .config; then
    echo "  OK openssh-sftp-server（提供 /usr/lib/sftp-server）"
else
    die "缺少 openssh-sftp-server —— dropbear 虽然带 SFTP 支持，但包里没有
     sftp-server 这个 helper，没有它 SFTP 子系统起不来（VS Code SFTP
     扩展会报"连接被关闭"）"
fi

echo "=== honk 的内核前提（BTF） ==="
#
# honk 是 eBPF 程序，靠 BTF 读内核类型信息。没有 BTF 就跑不起来
# （官方文档里的 "This kernel has no BTF of its own"）。
#
# ★★ 为什么只写 CONFIG_KERNEL_DEBUG_INFO_BTF=y 不够 ★★
#
# 上游 config/Config-kernel.in：
#   config KERNEL_DEBUG_INFO_BTF
#       depends on KERNEL_DEBUG_INFO && !KERNEL_DEBUG_INFO_REDUCED
#   config KERNEL_DEBUG_INFO_REDUCED
#       default y if !(TARGET_armsr || ... || TARGET_x86_64) || !BUILDBOT
#
# rtl9617c 不在那个白名单里 → REDUCED 默认 y → BTF 的 depends
# 不满足 → **Kconfig 会把 BTF 从 .config 里删掉**。
# 这就是 make defconfig 结尾那句
#   "Kconfig recursive dependency limitations ... dropped"
# 的实际含义。
#
# 所以这里除了查 BTF 本身，还要查 REDUCED 有没有被显式关掉 ——
# 只查 BTF 的话，失败信息不会告诉你真正的原因。
if grep -q '^CONFIG_KERNEL_DEBUG_INFO_BTF=y$' .config; then
    echo "  OK CONFIG_KERNEL_DEBUG_INFO_BTF=y"
else
    die "没开 BTF —— honk/dae 这类 eBPF 程序无法运行。
     固件里必须带 CONFIG_KERNEL_DEBUG_INFO_BTF=y（编译期决定，
     运行时补不了）。

     ★ 常见原因：CONFIG_KERNEL_DEBUG_INFO_REDUCED 没被关掉。
           BTF 依赖 'KERNEL_DEBUG_INFO && !KERNEL_DEBUG_INFO_REDUCED'，
           而 REDUCED 对 rtl9617c 的默认值是 y（不在上游的白名单里），
           Kconfig 会因此把 BTF 丢掉。修法是在 .config 里加一行：

             # CONFIG_KERNEL_DEBUG_INFO_REDUCED is not set

       configs/pt1570-h10-cu-2p5g.config 里已经加好了 ——
       如果这里还报，检查 .config 是不是被别的东西覆盖过。"
fi

# 单独查 REDUCED —— 它才是那个"隐形"的元凶
if grep -q '^CONFIG_KERNEL_DEBUG_INFO_REDUCED=y$' .config; then
    die "CONFIG_KERNEL_DEBUG_INFO_REDUCED=y —— 这个会**禁掉 BTF**
     （BTF 依赖 !KERNEL_DEBUG_INFO_REDUCED）。
     修法：在 .config 里加 '# CONFIG_KERNEL_DEBUG_INFO_REDUCED is not set'，
     然后重新 make defconfig。
     代价是内核 debug info 不再精简，编译变慢、vmlinux 变大 —— 对 honk 必须这样。"
elif grep -q '^# CONFIG_KERNEL_DEBUG_INFO_REDUCED is not set$' .config; then
    echo "  OK CONFIG_KERNEL_DEBUG_INFO_REDUCED 已关闭（BTF 的前提）"
else
    echo "  NOTE: .config 里没有 REDUCED 的显式设置 —— 当前 BTF 能开是因为
    Kconfig 算出来的结果是 n。如果以后 BTF 又没了，先查这一行。"
fi

if grep -q '^CONFIG_KERNEL_BPF_EVENTS=y$' .config; then
    echo "  OK CONFIG_KERNEL_BPF_EVENTS=y"
else
    die "没开 CONFIG_KERNEL_BPF_EVENTS —— honk 的 BPF 程序要挂 kprobe/tracepoint"
fi

# pahole 是生成 BTF 的必需工具，由 CONFIG_DWARVES 触发构建
if grep -q '^CONFIG_DWARVES=y$' .config; then
    echo "  OK CONFIG_DWARVES=y（会构建 pahole，BTF 靠它生成）"
else
    die "CONFIG_DWARVES 没开 —— pahole 不会被构建，内核编译时会因为
     找不到 pahole 而无法生成 BTF。
     （KERNEL_DEBUG_INFO_BTF 会 select DWARVES，但如果 BTF 被丢了，
       DWARVES 也不会被带上。）"
fi

# honk 运行时需要的 .ko —— 必须和内核 vermagic 一致，只能编译进镜像
DAE_MISSING=""
for p in kmod-sched-core kmod-sched-bpf kmod-xdp-sockets-diag kmod-veth; do
    if grep -q "^CONFIG_PACKAGE_${p}=y$" .config; then
        echo "  OK $p"
    else
        DAE_MISSING="$DAE_MISSING $p"
    fi
done
[ -z "$DAE_MISSING" ] || die "honk 需要的内核模块没进镜像：$DAE_MISSING
     （这些是 .ko，运行时装不上 —— 必须和内核 vermagic 一致）"

# =============================================================================
step "7/7  编译"
# =============================================================================
echo "  make download -j$JOBS"
make download -j"$JOBS" || make download -j1 V=s || echo "  (download 有告警，继续)"

# 强制刷新 base-files，避免复用旧包时漏掉新增 overlay。
make package/base-files/clean || die "base-files 清理失败"

echo "  make -j$JOBS"
make -j"$JOBS" 2>&1 | tee "$PROJ/build/build.log" || {
    # 注意：OpenWrt 真正的原因通常是大写的 "ERROR: unable to select packages:"
    # 或 "ERROR: target/... failed to build."，必须能匹配到，
    # 否则只会看到 make 的汇总行而无从下手。
    echo "=== 编译失败，错误行 ===" >&2
    grep -nE "ERROR:|Error [0-9]+|error:|ERRORS|\*\*\*|No rule to make target|unable to select|no such package|failed to build" \
        "$PROJ/build/build.log" | tail -60 >&2 || true
    echo "=== 'unable to select packages' 完整段落 ===" >&2
    grep -n -A 12 "unable to select packages" "$PROJ/build/build.log" | tail -40 >&2 || true
    echo "=== 日志末尾 60 行 ===" >&2
    tail -60 "$PROJ/build/build.log" >&2 || true
    exit 1
}

# =============================================================================
step "验证固件内的 overlay 和 adb"
WRT="$WRT" bash "$HERE/overlay.sh" verify || die "固件内容验证失败"

step "产物"
# =============================================================================
OUT="$WRT/bin/targets/rtl9617c/generic"
[ -d "$OUT" ] || die "没有产出目录 $OUT"
ls -lh "$OUT"/*pt1570* 2>/dev/null || ls -lh "$OUT" | head -20

cat <<EOF

构建完成。
产物目录: $OUT
  *sysupgrade.itb   —— 正常升级
  *recovery.itb     —— U-Boot 恢复 / 首次刷写

刷机（从已有的 ImmortalWrt/OpenWrt）:
  sysupgrade -n /tmp/*pt1570_h10_cu_2p5g*sysupgrade.itb

刷完装 honk:
  /usr/libexec/honk-install.sh
EOF
