#!/usr/bin/env bash

set -e
set -o errtrace

error_handler() {
    echo "Error occurred in script at line: ${BASH_LINENO[0]}, command: '${BASH_COMMAND}'"
}

trap 'error_handler' ERR

REPO_URL=$1
REPO_BRANCH=$2
BUILD_DIR=$3
COMMIT_HASH=$4
DEV_NAME=$5

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
BASE_PATH=${BASE_PATH:-$SCRIPT_DIR}
source "$SCRIPT_DIR/modules/lib/common.sh"

# 转换为绝对路径，避免后续 cd 后路径失效。
if [[ "$BUILD_DIR" != /* ]]; then
    BUILD_DIR="$(get_repo_root)/$BUILD_DIR"
fi

FEEDS_CONF="feeds.conf.default"
GOLANG_REPO="https://github.com/sbwml/packages_lang_golang"
GOLANG_BRANCH="27.x"
# ⭐ 本地定制：默认主题使用官方 Argon（上游为 vantage）
THEME_SET="argon"
# ⭐ 本地定制：LAN 默认地址
LAN_ADDR="192.168.199.1"


# 从设备 INI 读取配置键
read_ini_by_key() {
    local ini_file="$BASE_PATH/compilecfg/$DEV_NAME.ini"
    local key=$1
    [[ -f "$ini_file" ]] && awk -F"=" -v key="$key" '$1 == key {gsub(/\r/,"",$2); print $2}' "$ini_file"
}

# GLIBC_COMPAT：控制 glibc 运行时兼容层是否注入固件。
# 未定义时默认启用（true），以保证现有设备行为一致。
GLIBC_COMPAT=$(read_ini_by_key "GLIBC_COMPAT")
GLIBC_COMPAT=${GLIBC_COMPAT:-true}

# ⭐ 本地定制：PACKAGE_MANAGER — 控制包管理器（opkg/apk，全面转向 APK）。
# 默认 apk（与 CONFIG_USE_APK=y 一致）；opkg 需设备 INI 显式设置 PACKAGE_MANAGER=opkg。
# build.sh 亦读取并 export，此处兜底读取以保证直接运行 update.sh 时行为一致。
PACKAGE_MANAGER=$(read_ini_by_key "PACKAGE_MANAGER")
PACKAGE_MANAGER=${PACKAGE_MANAGER:-apk}

# 按静态职责加载模块，执行顺序仍由本脚本统一控制。
source "$SCRIPT_DIR/modules/lib/network.sh"
source "$SCRIPT_DIR/modules/lib/feed_sync.sh"
source "$SCRIPT_DIR/modules/repo.sh"
source "$SCRIPT_DIR/modules/feeds.sh"
source "$SCRIPT_DIR/modules/custom_feed.sh"
source "$SCRIPT_DIR/modules/passwall_fixes.sh"
source "$SCRIPT_DIR/modules/verify.sh"
source "$SCRIPT_DIR/modules/docker.sh"
source "$SCRIPT_DIR/modules/source_sync.sh"
source "$SCRIPT_DIR/modules/feed_fixes.sh"
source "$SCRIPT_DIR/modules/target_fixes.sh"
source "$SCRIPT_DIR/modules/netfilter_fixes.sh"
source "$SCRIPT_DIR/modules/default_settings.sh"
source "$SCRIPT_DIR/modules/luci_fixes.sh"
source "$SCRIPT_DIR/modules/service_fixes.sh"
# ⭐ 本地定制：上游重构已删除/改名模块里的本地修正集中处
source "$SCRIPT_DIR/modules/local_fixes.sh"
source "$SCRIPT_DIR/modules/glibc_compat.sh"
source "$SCRIPT_DIR/modules/local_packages.sh"


# 阶段顺序不可随意调整：feeds install 前后依赖的目录不同。
stage_repo_checkout() {
    # 从干净的上游源码树开始，保证后续修正基线一致。
    clone_repo
    validate_build_repo
    cd "$BUILD_DIR"
    clean_up
    reset_feeds_conf
}

stage_upstream_feeds_update() {
    # 先生成上游 feeds/* 工作树。
    update_feeds
}

stage_feed_source_cleanup() {
    # 清理会与 custom_feed 替换包冲突的上游 feed 包。
    remove_unwanted_packages
    remove_tweaked_packages
}

stage_custom_feed_prepare() {
    # custom_feed 以 src-link 加入 feeds，仍属于 install 前阶段。
    install_custom_feed
}

stage_pre_install_source_fixes() {
    # 这里仅修改源码树与 feeds/*，不能依赖 package/feeds/*。
    # ⭐ 本地定制：feeds 覆盖 core 补丁时同步 ovpn-dco 补丁（见 modules/local_fixes.sh）
    sync_ovpn_dco_patches
    fix_default_set
    # ⭐ 本地定制：本地独有的 uci-defaults（993 开机脚本 / 995 未启用服务不自动运行）
    install_local_uci_defaults
    fix_miniupnpd
    update_golang
    change_dnsmasq2full
    fix_mk_def_depends

    update_default_lan_addr
    remove_something_nss_kmod
    # ⭐ 本地定制：NN6000 LED 标签极性修正
    fix_nn6000_led_label
    update_ath11k_fw
    change_cpuusage
    add_ax6600_led
    set_custom_task
    apply_passwall_fixes
    update_nss_pbuf_performance
    set_build_signature
    update_nss_diag
    update_menu_location
    fix_compile_coremark
    update_dnsmasq_conf
    add_backup_info_to_sysupgrade
    update_mosdns_deconfig
    fix_netwiz_permissions
    update_oaf_deconfig
    add_timecontrol
    add_quickfile
    update_lucky
    fix_rust_compile_error
    update_hdsentinel
    update_smartdns
    update_mwan3_fw4
    update_diskman
    # ⭐ 本地定制：2026-08-14 起停用 lisaac dockerman 覆盖，改用 immortalwrt 官方 ucode 版。
    # 官方版不依赖 luci-lib-docker（lisaac 版 luci-lib-docker v0.3.4 带 v 前缀，APK 打包版本号无效导致构建失败）；
    # docker.sh 的 dockerman nftables 补丁对官方版自动 no-op（官方版无 init.d/dockerman）。
    # update_dockerman
    set_nginx_default_config
    update_uwsgi_limit_as
    # ⭐ 本地定制：默认主题官方 Argon（上游调用 update_vantage）
    update_argon
    update_nginx_ubus_module
    check_default_settings
    install_opkg_distfeeds
    fix_openwrt_keyring_25_12
    fix_easytier_mk
    remove_attendedsysupgrade
    fix_kconfig_recursive_dependency
    fix_nf_conntrack_bridge_package_split
    fix_cups_libcups_avahi_depends
    # ⭐ 本地定制：2026-09-04 ipq60xx 无 NSS rmnet 提供者（QModem rmnet-nss 仅
    # ipq807x/ipq50xx），禁用 qca-nss-ecm 的 RAWIP 联动避免 modpost undefined；
    # kmod-qmi_wwan_q 仍可 =y 内置（走标准 QMI/AT）。
    disable_qca_nss_ecm_rawip
    if [[ $GLIBC_COMPAT == "true" ]]; then
        install_glibc_run_wrapper
        install_glibc_init_script
        setup_glibc_compat
    else
        echo "[跳过] GLIBC_COMPAT=${GLIBC_COMPAT} — 跳过 glibc 兼容层注入"
    fi
    install_led_control
    install_local_packages
    install_prebuilt_ipks
}

stage_feeds_install() {
    # install 后才会生成 package/feeds/*。
    install_feeds
}

stage_post_install_package_fixes() {
    # 这里处理已安装到 package/feeds/* 的包和最终一致性检查。
    verify_custom_feed_installed_paths
    docker_stack_sync_nftables_compat "$BUILD_DIR" "0"
    # ⭐ 本地定制：luci-app-cupsd 在 APK 迁移后残留 luci.model.ipkg require
    fix_cups_luci_ipkg_require
    fix_easytier_lua
    update_script_priority
    update_geoip
    fix_openssl_ktls
    fix_opkg_check
    fix_netfilter_kmod_clash
    fix_quectel_cm
    install_pbr_cmcc
    fix_pbr_ip_forward
}

main() {
    validate_runtime_files
    stage_repo_checkout
    stage_upstream_feeds_update
    stage_feed_source_cleanup
    stage_custom_feed_prepare
    stage_pre_install_source_fixes
    stage_feeds_install
    stage_post_install_package_fixes
}

main "$@"
