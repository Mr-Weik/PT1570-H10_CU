#!/bin/sh
# =============================================================================
# /usr/libexec/usb-adb-helper.sh —— 检查 USB / ADB 环境
#
# 这台机器的 USB 口（DWC3 控制器）用来接手机，adb 跑在机器上读手机短信
# （Android_bark_message 项目）。
#
# 这个脚本只做**检查和诊断**，不改动任何东西 ——
# 插上手机之后跑一下，就知道缺什么。
#
# 用法：/usr/libexec/usb-adb-helper.sh
# =============================================================================

echo "=============================================="
echo " USB / ADB 环境检查"
echo "=============================================="

echo ""
echo ">>> 1. USB 控制器"
if [ -d /sys/bus/platform/drivers/dwc3 ]; then
    echo "    OK  DWC3 控制器已绑定"
    ls /sys/bus/platform/drivers/dwc3/ | sed 's/^/        /'
else
    echo "    ERROR: 没找到 DWC3 控制器"
    echo "           这台板子的 USB 控制器是 DWC3（不是 xHCI）"
    echo "           检查内核 config-6.18 里 CONFIG_USB_DWC3=y"
fi

echo ""
echo ">>> 2. USB 设备"
if [ -d /sys/bus/usb/devices ]; then
    COUNT=$(ls /sys/bus/usb/devices/ 2>/dev/null | grep -c .)
    if [ "$COUNT" -gt 0 ]; then
        echo "    找到 $COUNT 个 USB 设备："
        for d in /sys/bus/usb/devices/*/; do
            [ -f "$d/idVendor" ] || continue
            V=$(cat "$d/idVendor" 2>/dev/null)
            P=$(cat "$d/idProduct" 2>/dev/null)
            M=$(cat "$d/product" 2>/dev/null || echo "?")
            echo "        $V:$P  $M"
        done
    else
        echo "    没有枚举到 USB 设备 —— 插上试试"
    fi
else
    echo "    ERROR: /sys/bus/usb/devices 不存在 —— USB 栈没起来"
fi

echo ""
echo ">>> 3. adb"
if command -v adb >/dev/null 2>&1; then
    echo "    OK  adb: $(command -v adb)"
    adb version 2>/dev/null | head -2 | sed 's/^/        /'
    echo ""
    echo "    当前设备："
    adb devices 2>/dev/null | sed 's/^/        /'
    echo ""
    echo "    ★ 如果手机没列出来，试一下（在电脑上）："
    echo "        adb kill-server && adb start-server"
    echo "      手机的『USB 调试』要开着，授权弹窗要点『允许』。"
else
    echo "    ERROR: 没装 adb"
    echo "           我们的固件里已经带了 adb —— 如果这条报的是"
    echo "           '没装 adb'，说明你刷的不是本仓库出的固件。"
    echo "           装法：apk update && apk add adb"
fi

echo ""
echo ">>> 4. adbd（把手机当 modem 用时需要）"
if [ -f /etc/init.d/adbd ]; then
    echo "    OK  adbd 服务存在"
    echo "    启动：/etc/init.d/adbd start"
elif command -v adbd >/dev/null 2>&1; then
    echo "    OK  adbd 在 PATH 里"
else
    echo "    NOTE: 没有 adbd —— 手机 USB 直连场景用不到它"
    echo "          （adb 是跑在这台机器上，通过 USB 读手机的）"
fi

echo ""
echo ">>> 5. 文件系统支持（手机 U 盘 / 外接硬盘）"
for m in ext4 vfat exfat ntfs3; do
    if grep -q "$m" /proc/filesystems 2>/dev/null; then
        echo "    OK  $m"
    else
        echo "    --  $m 没编进内核（不是所有场景都需要）"
    fi
done

echo ""
echo ">>> 6. 挂载点"
echo "    可用的挂载点："
ls -d /mnt/* /media/* 2>/dev/null | sed 's/^/        /' || echo "        (还没有)"
echo ""
echo "    插上 U 盘后："
echo "        mkdir -p /mnt/usb && mount /dev/sda1 /mnt/usb"
echo "        （设备名可能是 sda1/sdb1，用 'dmesg | tail' 看）"

echo ""
echo "=============================================="
echo " 检查完毕"
echo "=============================================="
