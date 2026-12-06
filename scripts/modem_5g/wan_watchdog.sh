#!/bin/sh
# ============================================================================
# 路由器侧 5G WAN 看门狗（补模组看门狗的盲区）
#
# 背景：模组看门狗只从模组自身 ping 外网，**看不到"模组通、路由器不通"**的情况：
#       · 模组 connman tether 通道冻结（SIPA 卡死）
#       · 路由器 usb0 丢 IP / 丢默认路由
#       · 路由器的 DHCP 租约未续上
#       2026-09-22 实测故障：模组 sipa_eth0 有地址、Connected=True、能 ping 外网；
#       但路由器 usb0 无路由、ping 报 Network unreachable —— 看门狗毫无反应。
#
# 本脚本在路由器侧做端到端探测，分级恢复：
#   L1 轻量：ifup WAN 接口（最常见，恢复租约/路由）
#   L2 中度：模组 quec_lan.sh restart（重置 tether）+ ifup
#   L3 重度：模组 connmanctl connect（重新拨号）+ ifup
# ============================================================================

WAN_IFACE="usb0"
WAN_UCI="1_1_4"
WAN_UCI6="1_1_4v6"
ADB_SN="DORADO4CHC060514372"
MODEM_CTX="cellular_460113801534370_context1"
LOG="/root/wan_watchdog.log"
PIDFILE="/var/run/wan_watchdog.pid"
HB="/var/run/wan_watchdog.hb"
CHECK_INTERVAL=15          # 正常时巡检间隔（秒）—— 2026-09-22 由 60 加快至 15
RETRY_INTERVAL=5           # 未达阈值前的重试间隔（秒）
FAIL_THRESHOLD=2           # 连续失败次数达到即恢复（≈ 20 秒内响应）
MAX_LOG_BYTES=262144       # 日志轮转阈值

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }

# --- 日志轮转 ---
if [ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null)" -gt "$MAX_LOG_BYTES" ]; then
    mv -f "$LOG" "$LOG.1" 2>/dev/null
fi

# --- 单实例保护（校验 pidfile 指向本脚本，避免脏 pidfile 被 pid 复用误判）---
if [ -f "$PIDFILE" ]; then
    OLDPID=$(cat "$PIDFILE" 2>/dev/null)
    if [ -n "$OLDPID" ] && grep -aq wan_watchdog "/proc/$OLDPID/cmdline" 2>/dev/null; then
        exit 0
    fi
fi
echo $$ > "$PIDFILE" 2>/dev/null

# --- 探测：真正的端到端连通性（多目标 + 指定 WAN 接口）---
wan_ok() {
    ping -c 1 -W 2 -I "$WAN_IFACE" 223.5.5.5 >/dev/null 2>&1 && return 0
    ping -c 1 -W 2 -I "$WAN_IFACE" 119.29.29.29 >/dev/null 2>&1 && return 0
    ping -c 1 -W 2 -I "$WAN_IFACE" 114.114.114.114 >/dev/null 2>&1 && return 0
    return 1
}

# --- 模组侧修复 ---
modem_tether_restart() {
    adb -s "$ADB_SN" shell "/etc/init.d/quec_lan.sh restart" >/dev/null 2>&1
    sleep 8
}
modem_dial() {
    adb -s "$ADB_SN" shell "connmanctl connect $MODEM_CTX" >/dev/null 2>&1
    sleep 10
}
ifup_wan() {
    ifup "$WAN_UCI" >/dev/null 2>&1
    sleep 6
    ifup "$WAN_UCI6" >/dev/null 2>&1
    sleep 4
}

FAIL=0
log "=== wan_watchdog 启动 (pid=$$) ==="

while true; do
    date '+%s' > "$HB" 2>/dev/null

    if wan_ok; then
        if [ "$FAIL" -ne 0 ]; then
            log "连通性恢复（之前连续失败 $FAIL 次）"
        fi
        FAIL=0
        sleep "$CHECK_INTERVAL"
        continue
    fi

    FAIL=$((FAIL + 1))
    log "探测失败 $FAIL/$FAIL_THRESHOLD（接口 $WAN_IFACE 无连通性）"

    if [ "$FAIL" -lt "$FAIL_THRESHOLD" ]; then
        sleep "$RETRY_INTERVAL"
        continue
    fi

    # ---- 达到阈值，开始分级恢复 ----
    log "--- 开始恢复流程 ---"
    log "  状态: usb0_ip=[$(ip -4 addr show dev $WAN_IFACE 2>/dev/null | awk '/inet /{print $2}')] default_route=[$(ip route show default 2>/dev/null | head -n1)]"

    log "  L1: ifup $WAN_UCI"
    ifup_wan
    if wan_ok; then
        log "  L1 成功 ✓"
        FAIL=0
        sleep "$CHECK_INTERVAL"
        continue
    fi

    log "  L2: 模组 quec_lan.sh restart + ifup"
    modem_tether_restart
    ifup_wan
    if wan_ok; then
        log "  L2 成功 ✓"
        FAIL=0
        sleep "$CHECK_INTERVAL"
        continue
    fi

    log "  L3: 模组 connmanctl connect + ifup"
    modem_dial
    ifup_wan
    if wan_ok; then
        log "  L3 成功 ✓"
    else
        log "  L3 仍失败 ✗ —— 需要人工介入（可能蜂窝侧无信号/欠费）"
        log "  模组状态: $(adb -s "$ADB_SN" shell "ip -4 addr show sipa_eth0 2>/dev/null | awk '/inet /{print \$2}'" 2>/dev/null)"
    fi

    FAIL=0
    sleep "$CHECK_INTERVAL"
done
