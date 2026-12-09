#!/bin/bash
# =============================================================================
# 005-fix-lights-toggle-usb-led.sh
#
# 修 /etc/rc.button/lights_toggle 里写死的 LED_USB1。
#
# 背景
# ----
# 上游 target/linux/rtl9617c/base-files/etc/rc.button/lights_toggle 的
# "恢复"分支（stealth mode disabled）里写死了：
#
#     if [ -w /sys/class/leds/LED_USB1/trigger ]; then
#         printf 'usbport\n' > /sys/class/leds/LED_USB1/trigger
#     fi
#
# 但 LED_USB1 是 **R10-4GE** 才有的灯。PT1570-H10-CU 的 DTS 里只有
# LED_USB0：
#
#   rtl9617c-pt1570-h10-cu.dts:  LED_PPP_G LED_LOS LED_PON LED_PWR_G
#                                LED_FXS LED_EPHY1 LED_EPHY2 LED_EPHY3
#                                LED_USB0 LED_WPS_G
#
#   rtl9617c-pt1570-r10-4ge.dts: ... LED_USB0 LED_USB1
#
# 于是在这台机器上按第二次（恢复）时：
#   * /sys/class/leds/LED_USB1 不存在 → 那个 if 不成立 → **什么都不做**
#   * USB 灯的 trigger 仍然是关灯时写进去的 "none"
#   * → USB 灯再也回不来了，只能重启
#
# 修法
# ----
# 把写死的 LED_USB1 换成"恢复所有存在的 usbport 触发灯"。
# 两种板子都覆盖：
#   * H10-CU  → LED_USB0
#   * R10-4GE → LED_USB0 和 LED_USB1
#
# 只动真正是 usbport 触发的那几个灯（LED_USB0 / LED_USB1），
# 不动面板上的其它灯 —— 那些由 /etc/init.d/led 和 pon-leds 负责恢复。
#
# ★★ 这个补丁必须能自我退休 ★★
#
# 上游如果哪天自己改成通用写法了，安静退出，不要把构建干掉。
#
# 幂等：重复运行不会二次修改。
# =============================================================================
set -euo pipefail

WRT="${WRT:-$PWD}"
SCRIPT="$WRT/target/linux/rtl9617c/base-files/etc/rc.button/lights_toggle"

[ -f "$SCRIPT" ] \
  || { echo "ERROR: 找不到 $SCRIPT" >&2; exit 1; }

# 源码若被换成 CRLF，统一回 LF（补丁锚点是 LF-only 字节串）
if grep -qU $'\r$' "$SCRIPT" 2>/dev/null; then
    sed -i 's/\r$//' "$SCRIPT"
    echo "  fixed CRLF: rc.button/lights_toggle"
fi

PY="$(command -v python3 || command -v python)"
[ -n "$PY" ] || { echo "ERROR: 找不到 python3 / python" >&2; exit 1; }

"$PY" - "$SCRIPT" <<'PYEOF'
import pathlib
import sys

p = pathlib.Path(sys.argv[1])
data = p.read_bytes()

MARK = b"# PT1570-H10: restore whichever usbport LEDs actually exist"

if MARK in data:
    print("  already patched: rc.button/lights_toggle (usb LED restore)")
    sys.exit(0)

# 上游写死 LED_USB1 的那段（缩进是 tab）
OLD = (
    b'\tif [ -w /sys/class/leds/LED_USB1/trigger ]; then\n'
    b'\t\tprintf \'usbport\\n\' > /sys/class/leds/LED_USB1/trigger 2>/dev/null || true\n'
    b'\tfi\n'
)

# 改成遍历所有存在的 usbport 灯。
#
# LED_USB0 是 DTS 里带 linux,default-trigger = "usbport" 的那个；
# LED_USB1 只在 R10 上有。两者都试，存在就恢复。
NEW = (
    b'\t# PT1570-H10: restore whichever usbport LEDs actually exist.\n'
    b'\t# The upstream version hardcoded LED_USB1, which only exists on the\n'
    b'\t# R10-4GE board -- on this one the USB lamp is LED_USB0, so the USB\n'
    b'\t# lamp never came back after the second press.\n'
    b'\tfor usb_led in LED_USB0 LED_USB1; do\n'
    b'\t\t[ -w "/sys/class/leds/$usb_led/trigger" ] || continue\n'
    b'\t\tprintf \'usbport\\n\' > "/sys/class/leds/$usb_led/trigger" 2>/dev/null || true\n'
    b'\tdone\n'
)

if OLD in data:
    data = data.replace(OLD, NEW, 1)
    p.write_bytes(data)
    print("  patched: rc.button/lights_toggle (LED_USB1 -> LED_USB0/LED_USB1)")
    sys.exit(0)

# 锚点不在了：上游可能已经改对，也可能换了写法。
if b"LED_USB1" not in data:
    print("  retired: 上游 lights_toggle 里已经没有写死的 LED_USB1，"
          "这个补丁不再需要")
    sys.exit(0)

# 上游（2026-12 起）自己修好了这个 bug，而且更完善：关灯时用 usb_leds
# 记录当时真正亮着的 usbport 灯，开灯时按记录恢复（无记录则遍历
# LED_USB0/LED_USB1）。这已经覆盖本补丁的意图，安静退休即可。
# 注意新写法里仍会出现 LED_USB1（在 for uled in ... 里），所以不能只靠
# 上面那条"没有 LED_USB1"来判断。
if b"usb_leds" in data:
    print("  retired: 上游 lights_toggle 已用 usb_leds 通用恢复逻辑，"
          "这个补丁不再需要")
    sys.exit(0)

print("ERROR: lights_toggle 里的写法变了，认不出来 —— 需要人工确认",
      file=sys.stderr)
sys.exit(1)
PYEOF

echo "  OK: lights_toggle usb LED restore handled"
