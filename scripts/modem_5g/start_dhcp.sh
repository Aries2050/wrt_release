#!/bin/sh
# ==============================================================================
# 5G Smart Shell (Pseudo-RM500U / Unisoc V510) —— NAT(router) 模式持久化修复
# 部署路径：/mnt/data/start_dhcp.sh        （/mnt/data = 持久化 userdata 分区）
# 开机调用：/etc/rc5.d/S99zstart_dhcp → 本脚本（quec_lan.ini 亦有 [boot_hook]）
#
# ⚠️ 2026-09-23：模组固件已更换为 1orz/project-cpe（UDX710），本脚本针对的
#    旧固件（Pseudo-RM500U）已不存在，**部署到新固件上无效**。
#    保留原因：①记录旧固件的稳定性加固经验（S1~S6，可复用于其他场景）；
#              ②若日后回滚固件仍可用。新固件方案见 scripts/modem_cpe/README.md
#
# ★★ 2026-09-23 从零重建：严格按文档 NAT(router) 分支，以**稳定性优先** ★★
#
# 文档依据（逐条对应，核心动作未做裁剪）：
#   * Pseudo_RM500U_SIPA_Freeze_Fix_Report.md §4  NAT(router) 分支
#   * Pseudo_RM500U_RNDIS_DHCP_Bugfix_Report.md §4 Step 1/2（NAT 场景 = nat,1）
#   * Pseudo_RM500U_Firmware_Bugs_Report_For_Author.md Bug#1/#2/#5
#
# ── 稳定性加固（文档未含，但本机实测必需；详见各节注释）──────────────────
#   S1. §0b 最小调用间隔限流（30s）
#       文档脚本被任何外部触发（开机钩子 / 人工 / 其他服务）调用时都会全量重下
#       网络配置。本机历史上曾出现「每 2 秒被调用一次」的高频空跑，
#       叠加非幂等的 iptables 追加 → 规则表膨胀到 441 条 → 网络劣化。
#       本机制使任何误触发退化为无害空跑。
#   S2. §3 全部 iptables 操作幂等化（先删同规则再插，恒为 1 条）
#       文档原文用 `-I` / `-A` 追加，被反复调用会累积（实测 MASQUERADE 441 条）。
#   S3. §3 udhcpd 单实例保护（等 UDP:67 释放后再启动）
#       文档原文 `killall -9 udhcpd` 后立即启动，端口未释放时会起第二个实例（实测出现过）。
#   S4. §3 udhcpd 租约文件目录保障
#       busybox udhcpd 默认写 /var/lib/misc/udhcpd.leases，该目录缺失时**拒绝服务**
#       （实测报错 `can't open '/var/lib/misc/udhcpd.leases'`）。
#   S5. **不部署任何看门狗**（本机自激根因）
#       旧版 §6 会拉起 modem_self_watchdog.sh，而该看门狗 §4 探测失败时会回调本脚本
#       → 形成「脚本拉起看门狗 → 看门狗回调脚本」的正反馈自激（实测 1 次/秒）。
#       本版彻底移除该节，脚本只做一次性配置，不自建任何周期性任务。
#   S6. §4 IPv6 下游转发补齐（radvd）
#       connman tether 时期 v6 可用，是因为 connmand **内置**了 v6 tether 能力
#       （二进制符号：`__connman_inet_ipv6_send_ra`、`__connman_rtnl_add_v6_tethering_rule`）。
#       改用自建 udhcpd 后该机制消失（udhcpd 只管 DHCPv4）→ 路由器 odhcp6c 收不到 RA，
#       `1_1_4v6` 永远 pending。本版用模组**自带**的 /usr/sbin/radvd 补上：
#         · 配置落在可写分区 /mnt/data/radvd_usb0.conf（根文件系统只读，写不了 /etc）
#         · 每次执行按当前运营商前缀重写并重启 radvd（前缀轮换极频繁）
#
# ── 部署前置 ──────────────────────────────────────────────────────────────
#   ★ 必须停掉 connman 的 gadget tether（它占 UDP:67，与 udhcpd 互斥）：
#       connmanctl tether gadget off
#   ★ 需要 /mnt/data/udhcpd_usb0.conf（NAT 模式的 DHCP 服务端配置）
# ==============================================================================

WAN_CFG_FILE=/mnt/data/quec_nic.ini
LAN_CFG_FILE=/mnt/data/quec_lan.ini
LOG=/mnt/data/start_dhcp.log

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }

# 0. 日志轮转（超过 256KB 归档一次）
if [ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null)" -gt 262144 ]; then
    mv -f "$LOG" "$LOG.1" 2>/dev/null
fi

# 0b. S1：最小调用间隔限流（默认 30s，可用 START_DHCP_MIN_INTERVAL 覆盖）
#     目的：任何外部误触发退化为无害空跑，而不是反复重写网络配置。
#     开机首次调用时 /var/run 为空 tmpfs，不受限。
STAMP=/var/run/start_dhcp.stamp
MIN_INTERVAL=${START_DHCP_MIN_INTERVAL:-30}
if [ -f "$STAMP" ]; then
    LAST_TS=$(cat "$STAMP" 2>/dev/null)
    case "$LAST_TS" in
        ''|*[!0-9]*) ;;
        *)
            if [ $(( $(date '+%s') - LAST_TS )) -lt "$MIN_INTERVAL" ]; then
                exit 0
            fi
            ;;
    esac
fi
date '+%s' > "$STAMP" 2>/dev/null

# 1. SIPA 硬件加速器保持常开（禁用自动挂起）—— SIPA_Freeze_Fix §4 Step 1
echo on > /sys/devices/platform/soc/2e000000.sprd,sipa/power/control 2>/dev/null
echo on > /sys/devices/platform/sipa-usb0/power/control 2>/dev/null

# 2. 动态检测蜂窝 IP 与运营商 DNS —— Bug#1（动态 CELL_IP）/ Bug#5（动态 ISP DNS）
detect_cell() {
    CELL_IP=""
    ISP_DNS=""
    CTX_DIR=$(ls -d /var/lib/connman/cellular_* 2>/dev/null | head -n 1)
    if [ -n "$CTX_DIR" ]; then
        CTX_NAME=$(basename "$CTX_DIR")
        CELL_IP=$(grep 'IPv4.local_address=' "$CTX_DIR/settings" 2>/dev/null | cut -d= -f2)
        # 仅取 IPv4 DNS（connmanctl 返回双栈列表，udhcpd 的 opt dns 不支持 IPv6）
        ISP_DNS=$(connmanctl services "$CTX_NAME" 2>&1 | grep Nameservers \
                  | sed 's/.*\[ \(.*\) \].*/\1/' | tr -d ',' | tr ' ' '\n' \
                  | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | tr '\n' ' ' \
                  | sed 's/[[:space:]]*$//')
    fi
    if [ -z "$CELL_IP" ]; then
        CELL_IP=$(ifconfig sipa_eth0 2>/dev/null | grep 'inet addr:' | cut -d: -f2 | awk '{print $1}')
    fi
    if [ -z "$CELL_IP" ] || [ "$CELL_IP" = "127.0.0.1" ] || [ "$CELL_IP" = "192.168.107.1" ]; then
        CELL_IP=$(ifconfig usb0 2>/dev/null | grep 'inet addr:' | cut -d: -f2 | awk '{print $1}')
    fi
}

detect_cell

# 占位兜底（文档原文如此）
if [ -z "$CELL_IP" ] || [ "$CELL_IP" = "127.0.0.1" ] || [ "$CELL_IP" = "192.168.107.1" ]; then
    CELL_IP=10.71.65.89
fi

SUBNET_PREFIX=$(echo $CELL_IP | cut -d. -f1-3)
GATEWAY_IP="${SUBNET_PREFIX}.1"

if [ -z "$ISP_DNS" ]; then
    ISP_DNS="${GATEWAY_IP}"
fi

# 3. 按模式分支（本机 = NAT(router)）
NAT_TYPE=$(rwini.sh $WAN_CFG_FILE nic nat_type 2>/dev/null)

case "$NAT_TYPE" in
    router)
        # ================= NAT 模式（nat,1 / RNDIS）=================
        # 文档依据：SIPA_Freeze_Fix §4 NAT(router) 分支 + RNDIS_DHCP_Bugfix §4 Step 2
        log "[start_dhcp] NAT Mode (router) detected, applying NAT fixes..."

        # 3.1 关闭 SIPA 硬件加速旁路（文档原文）
        echo 0 > /proc/net/sfp/enable 2>/dev/null

        # 3.2 直接把网关 IP 配到 usb0（与 udhcpd_usb0.conf 的 opt router 一致）
        #     仅当地址不符时才配置，避免无谓抖动
        CUR=$(ifconfig usb0 2>/dev/null | grep 'inet addr:' | cut -d: -f2 | awk '{print $1}')
        if [ "$CUR" != "192.168.106.1" ]; then
            ifconfig usb0 192.168.106.1 netmask 255.255.255.0 up
            log "usb0 地址 ${CUR:-无} -> 192.168.106.1/24"
        fi

        # 3.3 删除 sipa_usb0 上的重复路由（文档 Step 2 第 3 步）
        ip route del 192.168.106.0/24 dev sipa_usb0 2>/dev/null

        # 3.4 启用 IPv4 转发
        echo 1 > /proc/sys/net/ipv4/ip_forward

        # 3.5 NAT 规则 —— S2 幂等化（先删同规则，保证恒为 1 条）
        #     INPUT：仅保留一条 usb0 ACCEPT
        while iptables -C INPUT -i usb0 -j ACCEPT 2>/dev/null; do
            iptables -D INPUT -i usb0 -j ACCEPT 2>/dev/null || break
        done
        iptables -I INPUT -i usb0 -j ACCEPT

        #     FORWARD：只保留一条 ACCEPT
        while [ "$(iptables -S FORWARD 2>/dev/null | grep -c -- '-A FORWARD -j ACCEPT')" -gt 1 ]; do
            iptables -D FORWARD -j ACCEPT 2>/dev/null || break
        done
        iptables -C FORWARD -j ACCEPT 2>/dev/null || iptables -I FORWARD -j ACCEPT

        #     POSTROUTING MASQUERADE：只保留一条
        while [ "$(iptables -t nat -S POSTROUTING 2>/dev/null | grep -c -- '-A POSTROUTING -j MASQUERADE')" -gt 1 ]; do
            iptables -t nat -D POSTROUTING -j MASQUERADE 2>/dev/null || break
        done
        iptables -t nat -C POSTROUTING -j MASQUERADE 2>/dev/null || \
            iptables -t nat -A POSTROUTING -j MASQUERADE

        # 3.6 自建 DHCP 服务端（文档 Step 2 第 5 步）
        #     S3 单实例保护 + S4 租约目录保障
        killall -9 udhcpd 2>/dev/null
        _i=0
        while [ "$_i" -lt 10 ]; do
            netstat -lnu 2>/dev/null | grep -q ':67' || break
            sleep 0.5
            _i=$((_i + 1))
        done
        [ "$(ps | grep -v grep | grep -c udhcpd)" -gt 0 ] && killall -9 udhcpd 2>/dev/null
        mkdir -p /var/lib/misc 2>/dev/null
        [ -f /var/lib/misc/udhcpd.leases ] || : > /var/lib/misc/udhcpd.leases 2>/dev/null
        /usr/sbin/udhcpd /mnt/data/udhcpd_usb0.conf 2>/dev/null

        log "NAT(router): usb0=192.168.106.1/24, udhcpd started, MASQUERADE applied"
        ;;

    *)
        # ================= 直通模式（nic / nat,0）=================
        # 文档依据：SIPA_Freeze_Fix §4 else 分支 + README 直通脚本 + Bug#2/#3
        log "[start_dhcp] Passthrough Mode (nic/nat,0) detected! Stopping udhcpd..."
        killall -9 udhcpd 2>/dev/null
        iptables -t nat -F 2>/dev/null

        # Bug#2：修 usb0 /32 掩码为 /24（否则 udhcpd 拒绝租约池）
        USB0_IP=$(ifconfig usb0 2>/dev/null | grep 'inet addr:' | cut -d: -f2 | awk '{print $1}')
        if [ -n "$USB0_IP" ]; then
            ifconfig usb0 $USB0_IP netmask 255.255.255.0 up 2>/dev/null
            SUBNET_PREFIX=$(echo $USB0_IP | cut -d. -f1-3)

            # Bug#3：直通模式同样需要 DHCP 服务端（connmand 未监听 UDP:67）
            cat << EOF > /tmp/udhcpd_passthrough.conf
start ${SUBNET_PREFIX}.100
end ${SUBNET_PREFIX}.200
interface usb0
opt dns ${USB0_IP} 223.5.5.5
option subnet 255.255.255.0
opt router ${SUBNET_PREFIX}.1
opt lease 86400
EOF

            killall -9 udhcpd 2>/dev/null
            _i=0
            while [ "$_i" -lt 10 ]; do
                netstat -lnu 2>/dev/null | grep -q ':67' || break
                sleep 0.5
                _i=$((_i + 1))
            done
            mkdir -p /var/lib/misc 2>/dev/null
            [ -f /var/lib/misc/udhcpd.leases ] || : > /var/lib/misc/udhcpd.leases 2>/dev/null
            /usr/sbin/udhcpd /tmp/udhcpd_passthrough.conf 2>/dev/null
            log "Passthrough(nic): usb0=${USB0_IP}/24, udhcpd started"
        else
            log "WARN: usb0 无地址，跳过直通 DHCP 配置"
        fi

        # Bug#4：清理残留 Android 策略路由 + 动态 SNAT
        ip rule del pref 21 2>/dev/null
        ip rule del pref 11 2>/dev/null
        iptables -t nat -F POSTROUTING 2>/dev/null
        iptables -t nat -A POSTROUTING -o sipa_eth0 -j SNAT --to-source $CELL_IP 2>/dev/null || \
            iptables -t nat -A POSTROUTING -o sipa_eth0 -j MASQUERADE
        iptables -F FORWARD 2>/dev/null
        iptables -A FORWARD -j ACCEPT
        log "ip rule 11/21 removed; POSTROUTING SNAT -> ${CELL_IP}; FORWARD accept"
        ;;
esac

# 4. IPv6 下游转发（NAT 模式）
#    说明：文档未涉及 v6，但本机 P2P 依赖 v6。
#
#    ★ 背景（2026-09-23 查证）：
#      connman tether 时期 v6 可用，是因为 connmand **内置**了 v6 tether 能力
#      （二进制符号确证：`__connman_inet_ipv6_send_ra`、`__connman_rtnl_add_v6_tethering_rule`）。
#      改用自建 udhcpd 后这套机制消失（udhcpd 只管 DHCPv4），故须自行补齐：
#        ① 开启 IPv6 转发（内核层）
#        ② 用模组自带的 radvd 向 usb0 通告 RA（否则路由器 odhcp6c 收不到前缀）
#        ③ 给 usb0 配当前前缀的全局地址 + 低 metric 回程路由（保证转发可选中源）
#
#    ★ radvd 配置落在可写分区 /mnt/data（根文件系统只读，无法写 /etc/radvd.conf）

# 4.1 开启 IPv6 转发（幂等）
echo 1 > /proc/sys/net/ipv6/conf/all/forwarding 2>/dev/null
echo 1 > /proc/sys/net/ipv6/conf/usb0/forwarding 2>/dev/null
echo 1 > /proc/sys/net/ipv6/conf/sipa_eth0/forwarding 2>/dev/null

# 4.2 取当前运营商下发前缀
V6PFX64=$(ip -6 addr show sipa_eth0 2>/dev/null | awk '/inet6 2/ {print $2}' | cut -d/ -f1 | head -n 1 | cut -d: -f1-4)

case "$V6PFX64" in
    ""|*" "*)
        log "ipv6: sipa_eth0 无可用全局前缀，跳过 v6 配置"
        ;;
    *)
        # 4.3 给 usb0 配该前缀的全局地址（固件在前缀轮换时只装路由不配地址）
        if ! ip -6 addr show dev usb0 2>/dev/null | grep -q "${V6PFX64}::1/64"; then
            ip -6 addr add ${V6PFX64}::1/64 dev usb0 2>/dev/null && \
                log "ipv6: usb0 网关地址 ${V6PFX64}::1/64 已配置"
        fi

        # 4.4 补低 metric 回程路由
        #     固件装的同前缀路由 metric 1024 低于 sipa_eth0 的 256，回程会被抢去上游
        if ! ip -6 route show 2>/dev/null | grep -q "${V6PFX64}::/64 dev usb0 metric 100"; then
            ip -6 route add ${V6PFX64}::/64 dev usb0 metric 100 2>/dev/null && \
                log "ipv6: 回程路由 ${V6PFX64}::/64 dev usb0 metric 100 已配置"
        fi

        # 4.5 生成 radvd 配置（前缀每次轮换都变，故每次重写；落在可写分区）
        RADVD_CONF=/mnt/data/radvd_usb0.conf
        cat > "$RADVD_CONF" << EOF
# 自动生成（NAT 模式下为下游 usb0 通告 v6 前缀）
# 生成时间：$(date '+%Y-%m-%d %H:%M:%S')
# 前缀来源：sipa_eth0 的运营商下发前缀（${V6PFX64}::/64）
interface usb0
{
    AdvSendAdvert on;
    MinRtrAdvInterval 30;
    MaxRtrAdvInterval 100;
    AdvManagedFlag off;
    AdvOtherConfigFlag on;
    prefix ${V6PFX64}::/64
    {
        AdvOnLink on;
        AdvAutonomous on;
        AdvRouterAddr on;
    };
};
EOF

        # 4.6 重启 radvd（前缀变了必须重启才会通告新前缀）
        #     单实例保护：先停干净再起
        killall -9 radvd 2>/dev/null
        rm -f /var/run/radvd.pid
        _i=0
        while [ "$_i" -lt 6 ]; do
            ps | grep -v grep | grep -q radvd || break
            sleep 0.5
            _i=$((_i + 1))
        done
        /usr/sbin/radvd -C "$RADVD_CONF" -p /var/run/radvd.pid 2>/dev/null
        sleep 2
        if ps | grep -v grep | grep -q radvd; then
            log "ipv6: radvd 已启动，通告 ${V6PFX64}::/64 到 usb0"
        else
            log "ipv6: ⚠ radvd 启动失败（配置 $RADVD_CONF）"
        fi
        ;;
esac

# 5. 完成（S5：不启动任何看门狗 —— 本机自激根因，见文件头说明）
echo "[start_dhcp] mode=${NAT_TYPE:-nic} gateway=${GATEWAY_IP} dns=${ISP_DNS} cell=${CELL_IP}"
log "pass done: mode=${NAT_TYPE:-nic} gateway=${GATEWAY_IP} dns=${ISP_DNS} cell=${CELL_IP}"
exit 0
