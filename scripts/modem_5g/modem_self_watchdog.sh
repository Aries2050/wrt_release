#!/bin/sh
# ==============================================================================
# Modem Internal Self-Recovery Watchdog (Tier 1)
# 来源：docs/5G-Smart-Shell-Pseudo-RM500U-Fixes-main/Pseudo_RM500U_Firmware_Bugs_Report_For_Author.md §3-B
# 部署路径：/mnt/data/modem_self_watchdog.sh（由 /mnt/data/start_dhcp.sh 拉起）
#
# 本机必要本地化（2 处，非功能裁剪）：
#   L1. 第 2 节 DHCP 服务存活检查由「grep -q udhcpd」改为「connmand|udhcpd」——
#       本机直通模式下 DHCP 由 connmand 提供、无 udhcpd；若不改，看门狗每 10s 会
#       反复调用 start_dhcp.sh（其中含 iptables -t nat -F），造成 NAT 被周期性清空。
#   L2. 第 3 节 NAT 规则检查改用 `iptables -t nat -S`（展开全部链）并按模式分流——
#       原 `-L POSTROUTING` 不展开子链，而 NAT(router) 模式下 MASQUERADE 位于
#       connman-POSTROUTING 子链内 → 判定恒为失败 → 每 10s 空跑 start_dhcp.sh，
#       且紧接着的 `continue` 使第 4 节（连通性探测 / SIPA 自愈 / usb0 重举）永不执行，
#       Tier-1 自愈实际失效（2026-09-22 实测：日志 2s 一条、累计 556 条 mode=router）。
#   L3. 第 4b 节：IPv6 网关地址 / 回程路由 10s 周期保障——运营商 IPv6 前缀会轮换
#       （实测 240e:87c:400:2612/64 → 240e:87c:460:24e3/64），而固件轮换时只给 usb0
#       装路由不配全局地址，导致模组无法为下游 v6 转发选源（下游表现：有地址、有 DNS，
#       但所有 v6 连接不可用）。本段使修复自动跟随前缀变化。
#   其他（SIPA 电源自愈、SNAT 规则自愈、连通性探测、连续失败后 usb0 重举 + 重跑修复脚本）均按原文。
# ==============================================================================

FAIL_COUNT=0
PIDFILE=/var/run/modem_self_watchdog.pid
HB=/var/run/modem_self_watchdog.hb

# 单实例保护（附加项）：校验 pidfile 中的 pid 确实指向本脚本，
# 避免脏 pidfile 被 pid 复用后误判为“已在运行”而漏启。
if [ -f "$PIDFILE" ]; then
    OLDPID=$(cat "$PIDFILE" 2>/dev/null)
    if [ -n "$OLDPID" ] && grep -q modem_self_watchdog "/proc/$OLDPID/cmdline" 2>/dev/null; then
        exit 0
    fi
fi
echo $$ > "$PIDFILE" 2>/dev/null

while true; do
    date '+%s' > "$HB" 2>/dev/null
    # 1. Force SIPA hardware accelerator power control to 'on'
    #    （L8：不再写 /proc/net/sfp/enable —— NAT 模式下固件有意设为 0，见 start_dhcp.sh L8）
    SIPA_CTRL=$(cat /sys/devices/platform/soc/2e000000.sprd,sipa/power/control 2>/dev/null)
    if [ "$SIPA_CTRL" != "on" ]; then
        echo on > /sys/devices/platform/soc/2e000000.sprd,sipa/power/control 2>/dev/null
        echo on > /sys/devices/platform/sipa-usb0/power/control 2>/dev/null
    fi

    # 2. Check if DHCP server is running inside modem (L1: connmand 或 udhcpd)
    if ! ps | grep -v grep | grep -q -E "connmand|udhcpd"; then
        /mnt/data/start_dhcp.sh
        sleep 2
        continue
    fi

    # 3. Check if NAT rule is present
    #    L2：NAT(router) 模式下 MASQUERADE 位于 connman-POSTROUTING 子链内，
    #    原 `iptables -t nat -L POSTROUTING` 不展开子链 → 恒判失败 → 每 10s 空跑 start_dhcp.sh，
    #    且 continue 会跳过第 4 节连通性自愈。改用 -S（输出全部链，含子链）。
    NAT_TYPE=$(rwini.sh /mnt/data/quec_nic.ini nic nat_type 2>/dev/null)
    if [ "$NAT_TYPE" = "router" ]; then
        # NAT 模式：NAT 由固件 connman tether 负责；只确认子链仍被 POSTROUTING 引用，不介入规则本身
        if ! iptables -t nat -S POSTROUTING 2>/dev/null | grep -q "connman-POSTROUTING"; then
            /mnt/data/start_dhcp.sh
            sleep 2
            continue
        fi
    else
        if ! iptables -t nat -S 2>/dev/null | grep -q -E "SNAT|MASQUERADE"; then
            /mnt/data/start_dhcp.sh
            sleep 2
            continue
        fi
    fi

    # 4. Check connectivity inside modem
    if ! ping -c 1 -W 2 114.114.114.114 >/dev/null 2>&1 && ! ping -c 1 -W 2 223.5.5.5 >/dev/null 2>&1 && ! ping -c 1 -W 2 8.8.8.8 >/dev/null 2>&1; then
        FAIL_COUNT=$((FAIL_COUNT + 1))
    else
        FAIL_COUNT=0
    fi

    # 4b. L3：IPv6 网关地址 / 回程路由保障（前缀轮换时自动跟随，见文件头 L3）
    V6PFX64=$(ip -6 addr show sipa_eth0 2>/dev/null | awk '/inet6 2/ {print $2}' | cut -d/ -f1 | head -n 1 | cut -d: -f1-4)
    case "$V6PFX64" in
        ""|*" "*) ;;
        *)
            if ! ip -6 addr show dev usb0 2>/dev/null | grep -q "${V6PFX64}::1/64"; then
                ip -6 addr add ${V6PFX64}::1/64 dev usb0 2>/dev/null
            fi
            if ! ip -6 route show 2>/dev/null | grep -q "${V6PFX64}::/64 dev usb0 metric 100"; then
                ip -6 route add ${V6PFX64}::/64 dev usb0 metric 100 2>/dev/null
            fi
            ;;
    esac

    if [ "$FAIL_COUNT" -ge 2 ]; then
        echo on > /sys/devices/platform/soc/2e000000.sprd,sipa/power/control 2>/dev/null
        echo on > /sys/devices/platform/sipa-usb0/power/control 2>/dev/null
        ifconfig usb0 down 2>/dev/null
        sleep 1
        ifconfig usb0 up 2>/dev/null
        /mnt/data/start_dhcp.sh
        FAIL_COUNT=0
    fi

    sleep 10
done
