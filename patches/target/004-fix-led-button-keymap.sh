#!/bin/bash
# =============================================================================
# 004-fix-led-button-keymap.sh
#
# 把 PT1570-H10-CU 的物理按键映射改成原厂那样：
#
#   * bank3 bit7（原厂 btn_led）  → KEY_LIGHTS_TOGGLE   ← 关灯键
#   * bank3 bit3（原厂 btn_wifi） → KEY_WPS_BUTTON      ← WPS 键
#
# 背景
# ----
# 原厂板级 DTB（从 mtd4-ubi_device.bin 解析）里只有三个按键：
#
#   btn_reset   原厂 GPIO 40 8 1  → bank0 bit8
#   btn_led     原厂 GPIO 48 7 1  → bank3 bit7
#   btn_wifi    原厂 GPIO 48 3 1  → bank3 bit3
#
# 注意原厂**没有独立的 WPS 键** —— bank3 bit7 那个键原厂就叫 btn_led，
# 是关灯键。
#
# 而上游 DTS 把这两个键弄反了：
#
#   rtl9617c-pt1570-h10-cu.dts（上游）
#       wps  { label = "wps"; linux,code = <KEY_WPS_BUTTON>;   ← bank3 bit7 }
#       wifi { label = "wifi"; linux,code = <KEY_WLAN>;      ← bank3 bit3 }
#
#   rtl9617c-pt1570-r10-4ge.dts（上游，这个是对照组）
#       led  { label = "led"; linux,code = <KEY_LIGHTS_TOGGLE>; ← bank3 bit7 }
#       wifi { label = "wifi"; linux,code = <KEY_RFKILL>;     ← bank3 bit3 }
#
# 实际症状（用户实测）
# --------------------
# 按面板上的灯键，预期是所有指示灯熄灭，实际是 **WPS 灯开始闪烁**。
#
# 原因不是灯坏了，是这个键被内核当成了 WPS 键：
#
#   1. GPIO 触发 → 内核上报 KEY_WPS_BUTTON
#   2. gpio-button-hotplug 用 button_map 把 key code 翻译成名字：
#        BH_MAP(KEY_WPS_BUTTON,  "wps")
#        BH_MAP(KEY_LIGHTS_TOGGLE, "lights_toggle")
#      ★ 注意：BUTTON 的名字来自 **key code**，不是 DTS 里的 label。
#   3. procd 的 hotplug.json 派发：/etc/rc.button/%BUTTON%
#      → 命中 /etc/rc.button/wps（wifi-scripts 的）
#   4. 该脚本遍历 /etc/rc.wps/* → 命中 30-rtl9617c-wps
#   5. 该脚本启动 WPS PBC，并把 LED_WPS_G 的 trigger 设成 timer
#      → **WPS 灯 200ms/100ms 闪烁**
#
# 而真正负责关灯的 /etc/rc.button/lights_toggle 根本没被调用。
#
# 修法
# ----
# 把两个键对调成原厂的样子：bank3 bit7 = 关灯键，bank3 bit3 = WPS 键。
#
# 关于 WPS 功能
# ------------
# KEY_WPS_BUTTON 由内核 gpio-button-hotplug 翻译成 BUTTON=wps，
# /etc/rc.button/wps 会跑 /etc/rc.wps/*，其中
# 30-rtl9617c-wps 会启动 hostapd 的 WPS PBC 并让 LED_WPS_G 闪 ——
# 和原厂行为一致。
#
# 顺带修 KEY_WLAN → KEY_WPS_BUTTON
# --------------------------------
# 上游给 bank3 bit3 的是 KEY_WLAN，翻译出来的 BUTTON=wlan，而
# /etc/rc.button/wlan 并不存在（base-files 只提供 failsafe/power/
# reboot/reset/rfkill，加上本 target 自己的 lights_toggle/reset/rfkill）。
# 所以那个键按下去什么都不会发生 —— 是个死键。换成 KEY_WPS_BUTTON 后
# 它才有意义。
#
# ★★ 这个补丁必须能自我退休 ★★
#
# 上游如果哪天自己改对了（把 bank3 bit7 映射成 KEY_LIGHTS_TOGGLE），
# 本补丁要能安静退出，而不是把构建干掉 —— 参见 003 那个补丁里的教训。
#
# 幂等：重复运行不会二次修改。
# =============================================================================
set -euo pipefail

WRT="${WRT:-$PWD}"
DTS="$WRT/target/linux/rtl9617c/dts/rtl9617c-pt1570-h10-cu.dts"

[ -f "$DTS" ] \
  || { echo "ERROR: 找不到 $DTS" >&2; exit 1; }

# 源码若被换成 CRLF，统一回 LF（补丁锚点是 LF-only 字节串）
if grep -qU $'\r$' "$DTS" 2>/dev/null; then
    sed -i 's/\r$//' "$DTS"
    echo "  fixed CRLF: rtl9617c-pt1570-h10-cu.dts"
fi

PY="$(command -v python3 || command -v python)"
[ -n "$PY" ] || { echo "ERROR: 找不到 python3 / python" >&2; exit 1; }

"$PY" - "$DTS" <<'PYEOF'
import pathlib
import re
import sys

p = pathlib.Path(sys.argv[1])
data = p.read_bytes()

# ─────────────────────────────────────────────────────────────────────
# ★ cpp 兼容性检查（DTS 里不能有 "#" 开头的文字注释）★
#
# DTS 是先过 cpp（-x assembler-with-cpp）再过 dtc 的，cpp 眼里 "#" 开头
# 的是**预处理指令**。任何非法的 "# 某某" 都会让 cpp 报错，整个 DTB
# 编译失败：
#
#     Error: invalid preprocessing directive #PT1570-H10
#
# 这个坑踩过一次 —— 补丁自己插的标记行用了 "#"，结果编译到
# target/linux install 阶段才炸（前面白跑一小时）。
#
# 合法的 "#" 行只有这些：
#   * #include "..."        ← cpp 指令，正常
#   * #address-cells = <1>; ← 这是**属性名**，不是行首注释
#   * #define ...           ← cpp 指令，正常
#   * #line ...             ← 行号标记
# ─────────────────────────────────────────────────────────────────────


def cpp_bad_lines(buf):
    """找出 DTS 里会让 cpp 报错的 '#' 注释行。"""
    out = []
    for i, line in enumerate(buf.decode("utf-8", errors="replace").split("\n"), 1):
        s = line.lstrip()
        if not s.startswith("#"):
            continue
        body = s[1:].lstrip()
        # 合法的 cpp 指令
        if body.startswith(("include ", "define ", "undef ", "if", "ifdef",
                            "ifndef", "elif", "else", "endif", "line ")):
            continue
        # 属性名，比如 #address-cells = <1>;
        if re.match(r"^[A-Za-z][\w-]*\s*=", body):
            continue
        out.append((i, line))
    return out


def check_cpp_safe(buf):
    """不通过就报错退出。通过则安静返回。"""
    bad = cpp_bad_lines(buf)
    if not bad:
        return
    print("ERROR: DTS 里还有 '#' 开头的注释行 —— cpp 会报错，DTB 编译不过：",
          file=sys.stderr)
    for i, l in bad:
        print("  line %d: %s" % (i, l), file=sys.stderr)
    print("  修法：把这些行改成 '//' 注释。", file=sys.stderr)
    sys.exit(1)


MARK = b"// PT1570-H10: map the panel buttons the way the stock DTB does"

# 旧版本留下的标记是 "#" 开头 —— 那是坏的（DTS 走 cpp，# 是预处理指令，
# 会让整个 DTB 编译失败）。如果检测到它，说明这个文件是被旧补丁处理过的，
# 要先把旧标记换成新标记，免得留下一个定时炸弹。
#
# ★ 这里**不能**提前 exit ★
#   旧标记意味着这个文件已经被打过补丁了（按键映射可能已经改好，
#   也可能只插了标记就中断了）。所以要继续往下走：
#   1) 标记换成 '//'
#   2) 按键映射照样检查/修正（上游写法还在就再改一次）
#   3) 末尾的 cpp 兼容性检查照样跑
OLD_MARK = b"# PT1570-H10: map the panel buttons the way the stock DTB does"

had_old_mark = False
if OLD_MARK in data:
    data = data.replace(OLD_MARK, MARK, 1)
    had_old_mark = True
    print("  fixed: 旧的 '#' 标记已换成 '//'（'#' 会让 cpp 报错）")

if MARK in data and not had_old_mark:
    # 已经打过了 —— 但仍然要检查 cpp 兼容性（万一上游自己加了 '#' 注释）
    check_cpp_safe(data)
    print("  already patched: rtl9617c-pt1570-h10-cu.dts (button keymap)")
    sys.exit(0)

# ---- 上游的写法（要改掉的） ----
#
#  bank3 bit7: wps  { label = "wps";  linux,code = <KEY_WPS_BUTTON>; }
#  bank3 bit3: wifi { label = "wifi"; linux,code = <KEY_WLAN>;       }
#
# 注意 DTS 里缩进用 tab，下面按字节精确匹配。

OLD_LED_KEY = (
    b'\t\twps {\n'
    b'\t\t\tlabel = "wps";\n'
    b'\t\t\tlinux,code = <KEY_WPS_BUTTON>;\n'
    b'\t\t\tgpios = <&gpio_bank3 7 GPIO_ACTIVE_LOW>;\n'
    b'\t\t\tdebounce-interval = <60>;\n'
    b'\t\t};\n'
)

NEW_LED_KEY = (
    b'\t\tled {\n'
    b'\t\t\tlabel = "led";\n'
    b'\t\t\tlinux,code = <KEY_LIGHTS_TOGGLE>;\n'
    b'\t\t\tgpios = <&gpio_bank3 7 GPIO_ACTIVE_LOW>;\n'
    b'\t\t\tdebounce-interval = <60>;\n'
    b'\t\t};\n'
)

OLD_WIFI_KEY = (
    b'\t\twifi {\n'
    b'\t\t\tlabel = "wifi";\n'
    b'\t\t\tlinux,code = <KEY_WLAN>;\n'
    b'\t\t\tgpios = <&gpio_bank3 3 GPIO_ACTIVE_LOW>;\n'
    b'\t\t\tdebounce-interval = <60>;\n'
    b'\t\t};\n'
)

NEW_WIFI_KEY = (
    b'\t\twifi {\n'
    b'\t\t\tlabel = "wifi";\n'
    b'\t\t\tlinux,code = <KEY_WPS_BUTTON>;\n'
    b'\t\t\tgpios = <&gpio_bank3 3 GPIO_ACTIVE_LOW>;\n'
    b'\t\t\tdebounce-interval = <60>;\n'
    b'\t\t};\n'
)

changed = had_old_mark    # 换了标记本身就是一种"改"

if OLD_LED_KEY in data:
    data = data.replace(OLD_LED_KEY, NEW_LED_KEY, 1)
    changed = True
    print("  patched: bank3 bit7 -> KEY_LIGHTS_TOGGLE (panel LED button)")
else:
    print("  NOTE: bank3 bit7 的上游写法没找到（可能上游已改）", file=sys.stderr)

if OLD_WIFI_KEY in data:
    data = data.replace(OLD_WIFI_KEY, NEW_WIFI_KEY, 1)
    changed = True
    print("  patched: bank3 bit3 -> KEY_WPS_BUTTON (WPS button)")
else:
    print("  NOTE: bank3 bit3 的上游写法没找到（可能上游已改）", file=sys.stderr)

if not changed:
    # 上游已经不按老写法了。别再用"文件里有没有某个字符串"来猜 ——
    # 那正是 005 补丁踩过的坑（上游改对了但字符串还在/不见了，照样误报）。
    # 这里直接解析 gpio-keys 节点，按 GPIO 引脚读出真正的 key code。
    #
    # 2026-12 上游把整个 gpio-keys 重写成：
    #   bank3 bit7 -> led  / KEY_LIGHTS_TOGGLE   <- 核心诉求（灯键别再误触 WPS）已达成
    #   bank3 bit3 -> wifi / KEY_RFKILL          <- 不再是死键 KEY_WLAN
    # KEY_RFKILL 由 base-files 的 /etc/rc.button/rfkill 处理，是有效键，
    # 且更贴合原厂 btn_wifi（WiFi 开关）的语义，不必强行改成 KEY_WPS_BUTTON。
    #
    # 退休条件：bit7 == KEY_LIGHTS_TOGGLE，且 bit3 解析得到、不是死键 KEY_WLAN。
    # 这样既放过上游这次的正确写法，又保留"上游真把键弄错时报错"的能力。
    # ★ 别再假设按键挂在字面量 "gpio-keys {" 节点下面 ★
    #
    # 2026-12 上游 a3da175 把这块重构成两层：
    #
    #   rtl9617c-pt1570-h10.dtsi    pt1570_keys: gpio-keys { reset {...}; };
    #   rtl9617c-pt1570-h10-cu.dts  &pt1570_keys { led {...}; wifi {...}; };
    #
    # 板级文件里已经没有 "gpio-keys {" 这个串了 —— 老解析器在这里拿到空
    # 字典，报 "bank3 bit7=None"，把整个云编译干掉（CI run 49345636743）。
    #
    # 改成：不管父节点叫什么，扫所有**叶子节点块**（体内不含花括号），
    # 只要块里有 gpios = <&gpio_bank3 N> 和 linux,code，就按引脚记下来。
    # 先读 #include 的 .dtsi，再用板级文件覆盖 —— 板级才是最终生效的映射。
    def leaf_pins(buf, into):
        for m in re.finditer(r"[A-Za-z0-9_\-@.]+\s*\{([^{}]*)\}", buf):
            body = m.group(1)
            c = re.search(r"linux,code\s*=\s*<(\w+)>", body)
            g = re.search(r"gpios\s*=\s*<&gpio_bank(\d+)\s+(\d+)", body)
            if c and g:
                into[(g.group(1), g.group(2))] = c.group(1)
        return into

    text = data.decode("utf-8", errors="replace")
    pins = {}
    for inc in re.findall(r'^\s*#include\s+"([^"]+)"', text, re.M):
        inc_path = p.parent / inc
        if inc_path.is_file():
            leaf_pins(inc_path.read_text(encoding="utf-8", errors="replace"), pins)
    leaf_pins(text, pins)
    k7 = pins.get(("3", "7"))
    k3 = pins.get(("3", "3"))

    if k7 == "KEY_LIGHTS_TOGGLE" and k3 and k3 != "KEY_WLAN":
        # 退休也要过 cpp 检查 —— 万一上游自己加了 '#' 注释
        check_cpp_safe(data)
        print("  retired: 上游已把 bank3 bit7 映射为 KEY_LIGHTS_TOGGLE、"
              "bank3 bit3 映射为 %s（不再是死键 KEY_WLAN），"
              "按键映射已是原厂语义，这个补丁不再需要" % k3)
        sys.exit(0)

    print("ERROR: 认不出这个 DTS 的按键写法，需要人工确认 —— "
          "解析到 bank3 bit7=%s, bank3 bit3=%s；"
          "期望 bit7=KEY_LIGHTS_TOGGLE、bit3 为有效键(非 KEY_WLAN)"
          % (k7, k3), file=sys.stderr)
    sys.exit(1)

# 留个标记，方便下次升级上游时看出动过什么。
#
# ★ 必须用 "//" 而不是 "#" ★
#
# DTS 是先过 cpp 再过 dtc 的（OpenWrt include/image.mk 里
# Image/BuildDTB/sub）：
#
#     $(TARGET_CROSS)cpp -nostdinc -x assembler-with-cpp ... -o $(2).tmp $(1)
#     $(LINUX_DIR)/scripts/dtc/dtc -O dtb ... -o $(2) $(2).tmp
#
# 在 cpp 眼里 "#" 开头的是**预处理指令**。写 "# PT1570-H10: ..." 这种
# 非法的指令行，cpp 会直接报错，整个 DTB 编译失败：
#
#     Error: invalid preprocessing directive #PT1570-H10
#
# 而 "//" 是 C++ 风格行注释 —— cpp 认得（会原样透传给 dtc），
# dtc 的词法规则里也有 LINECOMMENT "//".*\n 会把它吃掉。
# 上游 DTS 用的也是 "//"（比如文件头的 SPDX 那行）。
#
# 缩进跟 gpio-keys 节点对齐（一个 tab）。
#
# ★ 插之前必须先确认节点里没有标记 ★
#   否则 "already patched" 的路径（比如刚把旧 '#' 标记换成 '//'）
#   会再插一行，标记就重复了。
if MARK not in data:
    data = data.replace(b"\tgpio-keys {\n",
                        b"\tgpio-keys {\n\t" + MARK + b"\n", 1)

# ★ 落盘**之前**检查最终内容 —— 这是真正要交给 dtc 的那份数据 ★
check_cpp_safe(data)

p.write_bytes(data)
print("  OK: panel button keymap fixed")
print("  OK: DTS 里没有会让 cpp 报错的 '#' 注释行")
PYEOF
