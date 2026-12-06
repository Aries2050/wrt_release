#! /bin/sh
# ==============================================================================
# Pseudo-RM500U 持久化修复脚本的开机钩子
# 安装位置：/etc/rc5.d/S99zstart_dhcp
#   默认运行级为 5（/etc/inittab 中 id:5:initdefault），S99z* 排在固件自带
#   S99quec_lan.sh 之后执行，确保 connman/网卡已就绪。
# 安装方式（系统分区为只读 ubifs，需临时 remount rw）：
#   mount -o remount,rw / \
#     && cp /mnt/data/rc5_S99zstart_dhcp.sh /etc/rc5.d/S99zstart_dhcp \
#     && chmod 755 /etc/rc5.d/S99zstart_dhcp \
#     && mount -o remount,ro /
# 说明：不改动固件自带脚本（/etc/init.d/quec_lan.sh 等），新增独立启动项，删除即还原。
# ==============================================================================

case "$1" in
	start)
		if [ -x /mnt/data/start_dhcp.sh ]; then
			/mnt/data/start_dhcp.sh &
		fi
		;;
esac
exit 0
