#!/bin/bash
# =============================================================================
# 003-fix-device-package-names.sh
#
# 修掉上游 target/linux/rtl9617c/image/Makefile 里两个已经过期的包名。
#
# 背景（CI run #4 的真实报错）：
#
#   ERROR: unable to select packages:
#     conntrack-tools (no such package):
#       required by: world[conntrack-tools]
#     mtr (no such package):
#       required by: world[mtr]
#   make[5]: *** [.../include/image.mk:385: target-dir-a42cd710] Error 2
#
# 上游 RTL9617C_COMMON_PACKAGES 里写着：
#
#   iperf3 ethtool ip-full tc curl htop openssl-util mtr socat conntrack-tools
#
# 但当前 ImmortalWrt feeds 里：
#
#   * net/mtr          —— PKG_NAME:=mtr 只是源码包名，实际可安装的变体是
#                        Package/mtr-nojson 和 Package/mtr-json，
#                        没有叫 "mtr" 的包。
#   * net/conntrack-tools —— PKG_NAME:=conntrack-tools 只是源码包名，
#                        实际可安装的是 Package/conntrack 和
#                        Package/conntrackd。
#
# 这两个名字在 feeds 变化后失效，于是"所有东西都编译完了"，
# 最后一步镜像打包（target-dir）选包时直接失败。
#
# 修法：把两个名字换成 feeds 里真实存在的包名。
#   mtr            -> mtr-nojson   （与上游 CT 固件用的同名变体一致）
#   conntrack-tools -> conntrack   （同一份源码的另一个可安装变体）
#
# ★★ 这个补丁必须能**自我退休** ★★
#
# 上游 9e0de77 重写了 image/Makefile：调试工具整行被移除，改成让用户在
# .config 里自己选（"Optional LuCI apps, themes, translations, debug tools,
# and proxy kmods belong in .config"）。也就是说本补丁要修的那个问题
# **在上游已经不存在了**。
#
# 之前这里匹配不到锚点就直接 exit 1，把整个云编译干掉了（CI run
# 47883791095 挂在 "Apply our patches"）。一个"上游已经不需要"的补丁
# 不应该有能力杀掉一次构建。
#
# 现在的行为：
#   - 找到要修的那一行  -> 改掉，幂等
#   - 找不到，而且上游已经不含 mtr/conntrack-tools -> 打印一条说明后正常
#     退出（补丁退休）
#   - 找不到，但上游仍然含有其它形式的过期包名 -> 报错退出（真问题，不该放过）
#
# 幂等：重复运行不会二次修改。
# =============================================================================
set -euo pipefail

WRT="${WRT:-$PWD}"
IMG="$WRT/target/linux/rtl9617c/image/Makefile"

[ -f "$IMG" ] \
  || { echo "ERROR: 找不到 $IMG" >&2; exit 1; }

# 源码若被换成 CRLF，统一回 LF（补丁锚点是 LF-only 字节串）
if grep -qU $'\r$' "$IMG" 2>/dev/null; then
    sed -i 's/\r$//' "$IMG"
    echo "  fixed CRLF: image/Makefile"
fi

PY="$(command -v python3 || command -v python)"
[ -n "$PY" ] || { echo "ERROR: 找不到 python3 / python" >&2; exit 1; }

"$PY" - "$IMG" <<'PYEOF'
import pathlib
import sys

p = pathlib.Path(sys.argv[1])
data = p.read_bytes()

MARK = b"# PT1570-H10: fix stale package names in RTL9617C_COMMON_PACKAGES"

if MARK in data:
    print("  already patched: image/Makefile (mtr-nojson / conntrack)")
    sys.exit(0)

# 只替换 RTL9617C_COMMON_PACKAGES 里那一行的两个包名。
# 上游那一行是：
#   iperf3 ethtool ip-full tc curl htop openssl-util mtr socat conntrack-tools
OLD = (b"\tiperf3 ethtool ip-full tc curl htop openssl-util mtr socat "
       b"conntrack-tools\n")
NEW = (b"\tiperf3 ethtool ip-full tc curl htop openssl-util mtr-nojson socat "
       b"conntrack\n")

if data.count(OLD) == 1:
    data = data.replace(OLD, NEW)

    # 留个记录，方便下次升级上游时看出动过什么。
    # 插在 "# 3. Network debugging and tools" 这行注释后面。
    NOTE = b"# 3. Network debugging and tools\n"
    if NOTE in data and MARK not in data:
        data = data.replace(NOTE, NOTE + MARK + b"\n", 1)

    p.write_bytes(data)
    print("  patched: image/Makefile (mtr -> mtr-nojson, conntrack-tools -> conntrack)")
    sys.exit(0)

if data.count(OLD) > 1:
    print(f"ERROR: 锚点匹配 {data.count(OLD)} 次（期望 1 次），"
          f"上游可能改版了，放弃修改", file=sys.stderr)
    sys.exit(1)

# ---- 锚点不在了：分两种情况处理 ----
#
# 情况 A（上游已经把调试工具整行拿掉）：本补丁要修的问题已经不存在了，
#         补丁退休，正常退出。
# 情况 B（上游换了个写法，但仍然在用过期包名）：这是真问题，不能放过。

# 过期包名还出现在别处吗？
stale = []
for name in (b"mtr", b"conntrack-tools"):
    # 排除我们自己的修正标记、以及其它包的子串（mtr-nojson 等）。
    for line in data.split(b"\n"):
        if name in line and MARK not in line:
            # "mtr-nojson" / "mtr-json" 都不是过期包名
            if name == b"mtr" and (b"mtr-nojson" in line or b"mtr-json" in line):
                continue
            stale.append((name, line.strip()))
            break

if stale:
    print("ERROR: image/Makefile 里仍然有已失效的包名，"
          "但不再是我们认识的那一行 —— 需要人工确认：", file=sys.stderr)
    for name, line in stale:
        print("  %s: %s" % (name.decode(), line.decode("utf-8", "replace")),
              file=sys.stderr)
    sys.exit(1)

# 情况 A：上游已经不需要这个补丁了。
print("  retired: 上游 image/Makefile 已不再包含 mtr / conntrack-tools，"
      "这个补丁不再需要（调试工具已改由 .config 选择）")
sys.exit(0)
PYEOF

echo "  OK: device package names handled"
