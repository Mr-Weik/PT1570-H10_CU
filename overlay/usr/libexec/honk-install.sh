#!/bin/sh
# =============================================================================
# /usr/libexec/honk-install.sh —— 在 PT1570-H10-CU 上安装 honk（含 doona 网页界面）
#
# honk 是 dae 的后继引擎，内置 doona 网页 UI。
# 官方文档：https://openwrt.daeuniverse.org/
#
# 本脚本会：
#   1. 检查内核有没有 BTF（没有就直接退出 —— 装上了也跑不起来）
#   2. 加软件源和公钥
#   3. 装 honk + LuCI 插件
#   4. 处理缺依赖的问题（见下面第 3 步的说明）
#   5. 关掉 nfqueue（我们内核没编那个模块）
#   6. 启动并设置开机自启
#
# 用法：/usr/libexec/honk-install.sh
# =============================================================================
set -e

echo "=============================================="
echo " honk / doona 安装向导"
echo "=============================================="

# -----------------------------------------------------------------------------
# 1. 前置检查：内核必须有 BTF
# -----------------------------------------------------------------------------
# honk 是 eBPF 程序，靠 BTF 读内核类型信息。没 BTF 就跑不起来
# （官方文档里的 "This kernel has no BTF of its own"）。
#
# 我们固件里是编进去的（CONFIG_KERNEL_DEBUG_INFO_BTF=y），
# 但这个检查还是要有 —— 万一有人换了别的固件。
echo ""
echo ">>> 1/6 检查内核 BTF"
if [ -f /sys/kernel/btf/vmlinux ]; then
    echo "    OK  $(ls -la /sys/kernel/btf/vmlinux)"
else
    echo "ERROR: 这个内核没有 BTF —— honk/dae 这类 eBPF 程序跑不起来。"
    echo ""
    echo "  BTF 是**编译期**决定的，运行时补不了。你需要刷一个带"
    echo "  CONFIG_KERNEL_DEBUG_INFO_BTF=y 的固件。"
    echo ""
    exit 1
fi

# -----------------------------------------------------------------------------
# 2. 加软件源和公钥
# -----------------------------------------------------------------------------
echo ""
echo ">>> 2/6 配置软件源"

# 公钥和源列表已经由固件的 overlay 放好了（/etc/apk/keys/daeuniverse.pem
# 和 /etc/apk/repositories.d/daeuniverse.list）。
# 但如果是从别处刷的固件，这里补上。
KEY="/etc/apk/keys/daeuniverse.pem"
if [ ! -f "$KEY" ]; then
    echo "    下载 daeuniverse 公钥"
    uclient-fetch -q -O "$KEY" https://openwrt.daeuniverse.org/public-key.pem \
        || wget -q -O "$KEY" https://openwrt.daeuniverse.org/public-key.pem \
        || { echo "ERROR: 下载公钥失败"; exit 1; }
else
    echo "    公钥已存在"
fi

. /etc/openwrt_release
echo "    $DISTRIB_RELEASE $DISTRIB_ARCH $DISTRIB_TARGET"

LIST="/etc/apk/repositories.d/daeuniverse.list"
if [ ! -f "$LIST" ]; then
    # ★ 版本目录这里要手改，别照抄官方脚本 ★
    #
    # 官方脚本用 cut -d. -f1-2 从 $DISTRIB_RELEASE 取版本，
    # 对 SNAPSHOT 会拼出 "SNAPSHOT" —— 那个目录不存在。
    # daeuniverse 目前只有 25.12（内核 6.12）这一个版本。
    mkdir -p /etc/apk/repositories.d
    cat > "$LIST" <<EOF
@daeuniverse https://openwrt.daeuniverse.org/25.12/packages/$DISTRIB_ARCH/packages.adb
EOF
    echo "    已写入源列表"
else
    echo "    源列表已存在"
fi
sed 's/^/    /' "$LIST"

apk update

# -----------------------------------------------------------------------------
# 3. 处理缺依赖
# -----------------------------------------------------------------------------
echo ""
echo ">>> 3/6 处理依赖"

# honk 的依赖是按 **OpenWrt 25.12** 那套源算的。
# 我们跑的是 ImmortalWrt SNAPSHOT，源里没有下面这三个包：
#
#   kmod-nfnetlink-queue  (no such package)
#   kmod-nft-queue        (no such package)
#   libstdcpp6            (no such package)
#
# 前两个是内核模块顶掉（我们内核确实没编 nfqueue，默认配置也用不到），
# 第三个必须装真的 —— honk-core 是 C++ 程序，动态链接 libstdc++.so.6。
if apk info -e kmod-nft-queue >/dev/null 2>&1; then
    echo "    kmod-nft-queue 已有"
else
    apk add --virtual kmod-nft-queue 2>/dev/null \
        && echo "    kmod-nft-queue: 虚拟包顶掉" \
        || echo "    kmod-nft-queue: 安装失败（继续）"
fi

if apk info -e kmod-nfnetlink-queue >/dev/null 2>&1; then
    echo "    kmod-nfnetlink-queue 已有"
else
    apk add --virtual kmod-nfnetlink-queue 2>/dev/null \
        && echo "    kmod-nfnetlink-queue: 虚拟包顶掉" \
        || echo "    kmod-nfnetlink-queue: 安装失败（继续）"
fi

# libstdcpp6 是**用户态**库，不跟内核版本绑定。
# ★ 我们的固件里已经把它编进去了（configs 里 CONFIG_PACKAGE_libstdcpp=y）
#   所以正常情况下这一步什么都不用做。
#   万一没有（比如换了别的固件），从别的 target feed 拿一份。
if apk info -e libstdcpp6 >/dev/null 2>&1; then
    echo "    OK libstdcpp6 已在固件里"
elif apk info -e libstdcpp >/dev/null 2>&1; then
    echo "    OK libstdcpp 已在固件里（提供了 libstdc++.so.6）"
else
    echo "    libstdcpp6 不在固件里 —— 从别的 target feed 拿一份"
    apk del libstdcpp6 2>/dev/null || true
    # 找一个还在的版本。armv8/filogic 是 aarch64_cortex-a53，架构兼容。
    for URL in \
        "https://downloads.immortalwrt.org/snapshots/targets/mediatek/filogic/packages/libstdcpp6-14.4.0-r5.apk" \
        "https://downloads.immortalwrt.org/snapshots/targets/armsr/armv8/packages/libstdcpp6-14.4.0-r5.apk"
    do
        if uclient-fetch -q -O /tmp/libstdcpp6.apk --timeout=60 "$URL"; then
            if apk add --allow-untrusted /tmp/libstdcpp6.apk; then
                echo "    OK libstdcpp6 已安装"
                break
            fi
        fi
    done
    rm -f /tmp/libstdcpp6.apk
fi

# -----------------------------------------------------------------------------
# 4. 装 honk
# -----------------------------------------------------------------------------
echo ""
echo ">>> 4/6 安装 honk"
apk add honk@daeuniverse \
    luci-app-honk@daeuniverse \
    luci-lib-daeuniverse@daeuniverse \
    luci-i18n-daeuniverse-zh-cn@daeuniverse \
    vmlinux-btf-builtin@daeuniverse

echo ""
echo "    安装结果："
ls -la /usr/bin/honk-core 2>/dev/null || echo "    (没有 honk-core —— 安装可能失败了)"
/usr/bin/honk-core --version 2>/dev/null || true

# -----------------------------------------------------------------------------
# 5. 关掉 nfqueue
# -----------------------------------------------------------------------------
# 我们内核**没有** nfnetlink_queue / nft_queue 模块
# （/proc/kallsyms 里查不到，modprobe 也没用）。
# 但默认配置开了 nfqueue_enable: true ——
# 那会让 honk 启动时找不到模块而报错。
echo ""
echo ">>> 5/6 关掉 nfqueue"
if [ -f /etc/honk/config.dae ]; then
    cp /etc/honk/config.dae /etc/honk/config.dae.orig 2>/dev/null || true
    sed -i 's/^    nfqueue_enable: true/    nfqueue_enable: false/' /etc/honk/config.dae
    if grep -q 'nfqueue_enable: false' /etc/honk/config.dae; then
        echo "    OK nfqueue 已关掉"
    else
        echo "    NOTE: 没找到 nfqueue_enable: true 这一行 —— 配置格式可能变了"
    fi
else
    echo "    NOTE: /etc/honk/config.dae 不存在 —— 跳过"
fi

echo ""
echo "    nfqueue_enable 的作用是「把 LAN 侧有歧义的首个 UDP 包扣在 NFQUEUE"
echo "    里等判定」。关掉它不影响常规 TCP/UDP 代理，只是 UDP 首包不走"
echo "    NFQUEUE。想开的话得编译内核（CONFIG_NFQUEUE + CONFIG_NFT_QUEUE）。"

# -----------------------------------------------------------------------------
# 6. 启动 + 开机自启
# -----------------------------------------------------------------------------
echo ""
echo ">>> 6/6 启动并设置开机自启"
uci set honk.config.enabled=1
uci commit honk

/etc/init.d/honk restart 2>/dev/null || /etc/init.d/honk start

sleep 3
echo ""
echo "=== 状态 ==="
/etc/init.d/honk status 2>&1 || true
ps w 2>/dev/null | grep honk-core | grep -v grep || echo "  (honk-core 没在跑)"

echo ""
echo "=== 日志 ==="
logread 2>/dev/null | grep -i honk | tail -20 || echo "  (没有 honk 日志)"

cat <<'EOF'

==============================================
 安装完成
==============================================

用 doona（网页界面）：
  http://10.0.0.1:9527/

  * 根路径会 307 跳转到 /ui/ —— 正常，跟到 /ui/ 就行
  * 首次访问创建管理员账户
  * 之后就能加节点/订阅、配路由规则
  * ★ 必须用 IP，不要用 openwrt.lan 这类主机名（honk 会拒绝）

LuCI 里也有「服务 → dae honk」页面，可以启停、看日志。
但配置编辑在 doona 网页界面里做。

默认所有流量直连 —— 在 doona 里加节点之后才会走代理。

常见问题：
  * 9527 打不开  -> 确认用的是 IP，不是域名
  * 起不来      -> 看上面的日志，最常见是 nfqueue 没关干净
  * 没有 BTF    -> 固件不对，BTF 是编译期决定的
EOF
