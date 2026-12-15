# 面板按键与关灯

## 原厂是怎么做的

从 `mtd4-ubi_device.bin` 解析出来的原厂板级 DTB 里只有三个按键：

| 原厂名字 | 原厂 GPIO | 换算 | 应该是 |
|---|---|---|---|
| `btn_reset` | `48 8 1` → GPIO 40 | bank0 bit8 | 重启 |
| `btn_led` | `48 7 1` → GPIO 48 | **bank3 bit7** | **关灯** |
| `btn_wifi` | `48 3 1` → GPIO 48 | **bank3 bit3** | **WPS** |

> 注意原厂**没有独立的 WPS 键** —— bank3 bit7 那个键原厂就叫 `btn_led`，
> 是关灯键。

## 上游 DTS 的问题

上游 `rtl9617c-pt1570-h10-cu.dts`（到 2026-12-08 为止还没改）：

```
wps  { label = "wps";  linux,code = <KEY_WPS_BUTTON>;  gpios = <&gpio_bank3 7 ...>; }
wifi { label = "wifi"; linux,code = <KEY_WLAN>;        gpios = <&gpio_bank3 3 ...>; }
```

对照组 `rtl9617c-pt1570-r10-4ge.dts`（R10 是对的）：

```
led  { label = "led";  linux,code = <KEY_LIGHTS_TOGGLE>; gpios = <&gpio_bank3 7 ...>; }
wifi { label = "wifi"; linux,code = <KEY_RFKILL>;        gpios = <&gpio_bank3 3 ...>; }
```

## 实际症状

按面板上的灯键，预期所有灯熄灭，实际是 **WPS 灯开始闪烁**。

原因不是灯坏了，是这个键被内核当成了 WPS 键：

1. GPIO 触发 → 内核上报 `KEY_WPS_BUTTON`
2. `gpio-button-hotplug` 用 `button_map` 把 key code 翻译成名字：
   ```
   BH_MAP(KEY_WPS_BUTTON,    "wps")
   BH_MAP(KEY_LIGHTS_TOGGLE, "lights_toggle")
   ```
   ★ 注意：BUTTON 的名字来自 **key code**，不是 DTS 里的 `label`。
3. procd 的 `hotplug.json` 派发：`/etc/rc.button/%BUTTON%`
   → 命中 `/etc/rc.button/wps`（`wifi-scripts` 的）
4. 该脚本遍历 `/etc/rc.wps/*` → 命中 `30-rtl9617c-wps`
5. 该脚本启动 WPS PBC，并把 `LED_WPS_G` 的 trigger 设成 timer
   → **WPS 灯 200ms/100ms 闪烁**

而真正负责关灯的 `/etc/rc.button/lights_toggle` 根本没被调用。

另外，`KEY_WLAN` 翻译出来的 `BUTTON=wlan`，而 `/etc/rc.button/wlan`
并不存在（`base-files` 只提供 `failsafe`/`power`/`reboot`/`reset`/`rfkill`，
加上本 target 自己的 `lights_toggle`/`reset`/`rfkill`）——
所以 bank3 bit3 那个键按下去什么都不会发生，是个死键。

## 上游现在的写法（2026-12 a3da175 起）

上游已经把两个键改成原厂语义，我们不再打补丁：

```
led  { label = "led";  linux,code = <KEY_LIGHTS_TOGGLE>; gpios = <&gpio_bank3 7 ...>; }
wifi { label = "wifi"; linux,code = <KEY_RFKILL>;        gpios = <&gpio_bank3 3 ...>; }
```

按灯键 → 全灭；按另一个键 → 走 `/etc/rc.button/rfkill`（WiFi 开关，
和原厂 `btn_wifi` 的语义一致）。

CI 的 `Verify upstream board defaults` 会断言这两条映射没被改回去。

注意节点位置：这两个键现在写在公共的 `rtl9617c-pt1570-h10.dtsi` 里
（`pt1570_keys: gpio-keys`），板级 `rtl9617c-pt1570-h10-cu.dts` 只做
`&pt1570_keys { ... }` 覆盖 —— 所以别再假设板级文件里有 `gpio-keys {`。

## 关灯后 USB 灯回不来

上游 `/etc/rc.button/lights_toggle` 的"恢复"分支里写死了：

```sh
if [ -w /sys/class/leds/LED_USB1/trigger ]; then
    printf 'usbport\n' > /sys/class/leds/LED_USB1/trigger
fi
```

但 `LED_USB1` 是 **R10-4GE** 才有的灯。PT1570-H10-CU 的 DTS 里只有 `LED_USB0`：

```
rtl9617c-pt1570-h10-cu.dts:  LED_PPP_G LED_LOS LED_PON LED_PWR_G
                            LED_FXS LED_EPHY1 LED_EPHY2 LED_EPHY3
                            LED_USB0 LED_WPS_G
rtl9617c-pt1570-r10-4ge.dts: ... LED_USB0 LED_USB1
```

于是在这台机器上按第二次（恢复）时：
- `/sys/class/leds/LED_USB1` 不存在 → 那个 `if` 不成立 → **什么都不做**
- USB 灯的 trigger 仍然是关灯时写进去的 `"none"`
- → USB 灯再也回不来了，只能重启

上游 2026-12 已经自己改好了，而且是"记录 + 恢复"，比单纯遍历更完整：

- 关灯时把当时亮着 usbport 的灯记到状态文件
- 开灯时按记录逐个恢复；没有记录就遍历 `LED_USB0` / `LED_USB1`

另外 a3da175 还给 CU 板补了 `LED_USB1`（`gpio_bank0 6`，trigger-sources
指向 `usb_port2`），所以这台机器现在两个 USB 灯都在。

CI 的 `Verify upstream board defaults` 会断言 `lights_toggle` 仍然覆盖
`LED_USB0`，不再打补丁。

## 自己验证

刷完之后：

```sh
# 看内核认出来的按键
cat /proc/bus/input/devices | grep -A6 gpio-keys

# 或者直接读 live device tree
for k in /sys/firmware/devicetree/base/gpio-keys/*/; do
    [ -f "$k/linux,code" ] || continue
    printf "%s code=%s gpios=%s\n" \
        "$(basename "$k")" \
        "$(od -An -tu4 --endian=big "$k/linux,code" | tr -d ' ')" \
        "$(od -An -tu4 --endian=big "$k/gpios" | tr -d ' ')"
done
```

期望（`od` 出来的是数字，对照 `input-event-codes.h` 里的名字看）：

```
led  gpios=33554439    # gpio_bank3 7  -> linux,code = KEY_LIGHTS_TOGGLE
wifi gpios=33554435    # gpio_bank3 3  -> linux,code = KEY_RFKILL
```

（`gpio_bank3` 的基址是 `0x02000000` = 33554432，
所以 bit7 = 33554439，bit3 = 33554435。）

## 常见问题

| 现象 | 原因 | 怎么办 |
|---|---|---|
| 按灯键 WPS 灯闪 | 上游 DTS 又被改回去了 | 看 CI 的 `Verify upstream board defaults` 有没有报错 |
| 按灯键没反应 | 内核没上 gpio-button-hotplug | `apk add kmod-gpio-button-hotplug` |
| 关灯后再按一次，USB 灯不回来 | 上游 `lights_toggle` 又写死了不存在的灯 | 看 CI 的 `Verify upstream board defaults` |
| 按 WPS 键没反应 | `rc.button/wps` 那条链缺东西 | `ls /etc/rc.wps/` |
