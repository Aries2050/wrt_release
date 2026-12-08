#!/usr/bin/env bash
# custom_feed 准备、注册和路径辅助。

get_custom_feed_name() {
    printf '%s\n' "custom_feed"
}

get_custom_feed_source_dir() {
    # install 前本地 src-link 的源目录。
    printf '%s\n' "$BUILD_DIR/$(get_custom_feed_name)"
}

get_custom_feed_worktree_dir() {
    # feeds update 后生成的 feeds/custom_feed 工作树。
    printf '%s\n' "$BUILD_DIR/feeds/$(get_custom_feed_name)"
}

get_custom_feed_package_dir() {
    # feeds install 后生成的 package/feeds/custom_feed 目录。
    printf '%s\n' "$BUILD_DIR/package/feeds/$(get_custom_feed_name)"
}

remove_nested_airoha_npu_package() {
    local package_dir="$1"
    local nested_package_dir="$package_dir/luci-app-airoha-npu"

    if [ -f "$package_dir/Makefile" ] && [ -f "$nested_package_dir/Makefile" ]; then
        if ! rm -rf "$nested_package_dir"; then
            return 1
        fi
        echo "已移除 luci-app-airoha-npu 的重复嵌套包目录：$nested_package_dir"
    fi
}

fix_emmc_health_luci_js_deps() {
    local package_dir="$1"
    local makefile_path="$package_dir/Makefile"

    if [ ! -f "$makefile_path" ]; then
        echo "错误：luci-app-emmc-health Makefile 不存在：$makefile_path" >&2
        return 1
    fi

    if grep -q "luci-js-deps" "$makefile_path"; then
        sed -i '/^[[:space:]]*DEPENDS:=/ s/[[:space:]]*+luci-js-deps//g' "$makefile_path"
        echo "已移除 luci-app-emmc-health 的 luci-js-deps 兼容性依赖。"
    fi
}

fix_airoha_npu_luci_mk() {
    local package_dir="$1"
    local makefile_path

    while IFS= read -r -d '' makefile_path; do
        if grep -qE '^[[:space:]]*include[[:space:]]+\.\./\.\./luci\.mk[[:space:]]*$' "$makefile_path"; then
            sed -i 's|^[[:space:]]*include[[:space:]]\+\.\./\.\./luci\.mk[[:space:]]*$|include $(TOPDIR)/feeds/luci/luci.mk|' "$makefile_path"
            echo "已修复 luci-app-airoha-npu 的 LuCI Makefile 引用：$makefile_path"
        fi
    done < <(find "$package_dir" -type f -name Makefile -print0)
}

register_local_feed_source() {
    local custom_feed_dir="$1"
    local feeds_path="$2"
    local feed_name
    feed_name=$(get_custom_feed_name)

    sed -i "/[[:space:]]$feed_name[[:space:]]/d" "$feeds_path"
    [ -z "$(tail -c 1 "$feeds_path")" ] || echo "" >>"$feeds_path"
    echo "src-link $feed_name $custom_feed_dir" >>"$feeds_path"
    echo "已将 $feed_name 作为本地源 (src-link) 添加到 $feeds_path"
}

install_custom_feed() {
    local feeds_path
    local fullconenat_nft_dir="$BUILD_DIR/package/network/utils/fullconenat-nft"
    local fullconenat_dir="$BUILD_DIR/package/network/utils/fullconenat"
    local custom_feed_dir
    local custom_feed_worktree_dir
    local custom_feed_name

    local base_custom_feed_packages=(
        xray-core xray-plugin dns2tcp dns2socks haproxy hysteria \
        naiveproxy shadowsocks-rust sing-box v2ray-core v2ray-geodata geoview v2ray-plugin \
        tuic-client chinadns-ng ipt2socks trojan-plus simple-obfs shadowsocksr-libev \
        v2dat adguardhome ddns-go \
        luci-app-ddns-go taskd luci-lib-xterm luci-lib-taskd luci-app-cloudflarespeedtest netdata luci-app-netdata \
        lucky luci-app-lucky luci-app-openclash luci-app-amlogic \
        oaf open-app-filter luci-app-oaf easytier luci-app-easytier \
        msd_lite luci-app-msd_lite cups luci-app-cupsd \
        tailscale luci-app-tailscale
    )
    local required_feed_dirs=(
        cups tcping v2ray-geodata luci-lib-taskd luci-app-openclash
        luci-app-netwiz luci-app-homeproxy luci-app-adguardhome luci-app-mosdns geo2txt
        luci-app-passwall nikki luci-app-nikki mihomo-meta
        open-app-filter luci-app-oaf lucky luci-app-lucky luci-app-easytier
        luci-app-emmc-health luci-app-airoha-npu
    )
    local custom_feed_sources=()
    local missing_feed_dirs=()
    local source_entry
    local repo_label
    local repo_url
    local repo_branch
    local repo_packages
    local repo_package_array=()

    if [ ! -d "$fullconenat_nft_dir" ]; then
        base_custom_feed_packages+=(fullconenat-nft)
    fi
    if [ ! -d "$fullconenat_dir" ]; then
        base_custom_feed_packages+=(fullconenat)
    fi

    # 统一从外部仓库同步指定包，避免分散维护 feeds.conf。
    custom_feed_sources=(
        "Openwrt-Passwall/openwrt-passwall-packages|https://github.com/Openwrt-Passwall/openwrt-passwall-packages.git|main|tcping"
        "kenzok8/small-package|https://github.com/kenzok8/small-package.git||${base_custom_feed_packages[*]}"
        "huchd0/luci-app-netwiz|https://github.com/huchd0/luci-app-netwiz.git|master|luci-app-netwiz"
        "sbwml/luci-app-mosdns|https://github.com/sbwml/luci-app-mosdns.git|v5|mosdns luci-app-mosdns geo2txt"
        "Openwrt-Passwall/openwrt-passwall|https://github.com/Openwrt-Passwall/openwrt-passwall.git|main|luci-app-passwall"
        "nikkinikki-org/OpenWrt-nikki|https://github.com/nikkinikki-org/OpenWrt-nikki.git|main|nikki luci-app-nikki mihomo-meta"
    )

    feeds_path=$(get_feeds_path)
    custom_feed_name=$(get_custom_feed_name)
    custom_feed_dir=$(get_custom_feed_source_dir)
    custom_feed_worktree_dir=$(get_custom_feed_worktree_dir)

    if [ -d "$custom_feed_dir" ]; then
        echo "清理旧的自定义 feed 目录..."
        rm -rf "$custom_feed_dir"
    fi
    mkdir -p "$custom_feed_dir"

    for source_entry in "${custom_feed_sources[@]}"; do
        IFS='|' read -r repo_label repo_url repo_branch repo_packages <<< "$source_entry"
        read -r -a repo_package_array <<< "$repo_packages"

        if ! sync_sparse_packages_to_feed_dir "$repo_url" "$repo_branch" "$custom_feed_dir" "$repo_label" "${repo_package_array[@]}"; then
            rm -rf "$custom_feed_dir"
            return 1
        fi
    done

    if ! sync_repo_root_package_to_feed_dir "https://github.com/immortalwrt/homeproxy.git" "" "$custom_feed_dir" "immortalwrt/homeproxy" "luci-app-homeproxy" 1; then
        rm -rf "$custom_feed_dir"
        return 1
    fi

    # ⭐ 本地定制：luci-app-adguardhome 使用自有仓库 Aries2050/luci-app-adguardhome（单包仓库，master）
    if ! sync_repo_root_package_to_feed_dir "https://github.com/Aries2050/luci-app-adguardhome.git" "master" "$custom_feed_dir" "Aries2050/luci-app-adguardhome" "luci-app-adguardhome"; then
        rm -rf "$custom_feed_dir"
        return 1
    fi

    # ⭐ 本地定制：rpcd 插件必须可执行（100755），否则 rpcd 无法加载、LuCI 报 "Object not found"。
    if [ -d "$custom_feed_dir/luci-app-adguardhome/root/usr/libexec/rpcd" ]; then
        chmod +x "$custom_feed_dir/luci-app-adguardhome"/root/usr/libexec/rpcd/*
    fi

    if ! sync_repo_root_package_to_feed_dir "https://github.com/adminchenyu/eMMC-Health.git" "main" "$custom_feed_dir" "adminchenyu/eMMC-Health" "luci-app-emmc-health"; then
        rm -rf "$custom_feed_dir"
        return 1
    fi

    if ! sync_repo_root_package_to_feed_dir "https://github.com/rchen14b/luci-app-airoha-npu.git" "main" "$custom_feed_dir" "rchen14b/luci-app-airoha-npu" "luci-app-airoha-npu"; then
        rm -rf "$custom_feed_dir"
        return 1
    fi

    if ! remove_nested_airoha_npu_package "$custom_feed_dir/luci-app-airoha-npu"; then
        rm -rf "$custom_feed_dir"
        return 1
    fi

    if ! fix_airoha_npu_luci_mk "$custom_feed_dir/luci-app-airoha-npu"; then
        rm -rf "$custom_feed_dir"
        return 1
    fi

    if ! fix_emmc_health_luci_js_deps "$custom_feed_dir/luci-app-emmc-health"; then
        rm -rf "$custom_feed_dir"
        return 1
    fi
    # ⭐ 本地定制：luci-app-tailscale 与 tailscale 二进制包文件冲突处理（APK 严格 ownership 检查）
    if [ -d "$custom_feed_dir/luci-app-tailscale" ]; then
        if ! fix_luci_app_tailscale_conflict "$custom_feed_dir/luci-app-tailscale"; then
            rm -rf "$custom_feed_dir"
            return 1
        fi
    fi

    # ⭐ 本地定制：luci-app-oaf 与 appfilter 二进制包 ACL 文件冲突处理（APK 严格 ownership 检查）
    if [ -d "$custom_feed_dir/open-app-filter" ]; then
        if ! fix_oaf_appfilter_acl_conflict "$custom_feed_dir/open-app-filter"; then
            rm -rf "$custom_feed_dir"
            return 1
        fi
    fi
    register_local_feed_source "$custom_feed_dir" "$feeds_path"

    echo "正在更新 $custom_feed_name 本地 feed 索引..."
    network_retry ./scripts/feeds update "$custom_feed_name"

    collect_missing_directories "$custom_feed_worktree_dir" required_feed_dirs missing_feed_dirs

    if [ ${#missing_feed_dirs[@]} -ne 0 ]; then
        printf '错误：%s 本地 feed 未生成以下仓库依赖路径：\n' "$custom_feed_name" >&2
        printf '  - %s\n' "${missing_feed_dirs[@]}" >&2
        return 1
    fi

    echo "$custom_feed_name 指定包处理完成并已成功加载到 feeds 体系中！"
}

collect_missing_directories() {
    local base_dir="$1"
    local -n required_dirs_ref="$2"
    local -n missing_dirs_ref="$3"
    local dir_name

    for dir_name in "${required_dirs_ref[@]}"; do
        if [ ! -d "$base_dir/$dir_name" ]; then
            missing_dirs_ref+=("${base_dir#$BUILD_DIR/}/$dir_name")
        fi
    done
}

# ═══════════════════════════════════════════════════════════
# ⭐ 本地定制：APK 严格 ownership 下的包文件冲突处理
# ═══════════════════════════════════════════════════════════
fix_luci_app_tailscale_conflict() {
    # kenzok8/small-package 的 luci-app-tailscale 自带 /etc/init.d/tailscale 与
    # /etc/config/tailscale，与同源 tailscale 二进制包（同样安装这两路径）在
    # apk/opkg 的严格 ownership 检查下冲突。移除界面侧的静态文件，改为
    # uci-defaults 首次开机幂等补字段。
    local package_dir="$1"
    local uci_defaults_path="$package_dir/root/etc/uci-defaults/40_luci-tailscale"

    rm -f "$package_dir/root/etc/config/tailscale"
    rm -f "$package_dir/root/etc/init.d/tailscale"

    if [ -f "$uci_defaults_path" ]; then
        grep -q "tailscale.settings.enabled" "$uci_defaults_path" && return 0
        sed -i '/^exit 0$/i\
# ⭐ 本地定制：补充二进制包 config 缺失的 luci-app 界面/hotplug 依赖字段（幂等）\
if ! uci -q get tailscale.settings.enabled >/dev/null 2>&1; then\
    uci -q set tailscale.settings.enabled=0\
    uci -q set tailscale.settings.config_path=/etc/tailscale\
    uci -q set tailscale.settings.accept_dns=1\
    uci -q commit tailscale\
fi\
' "$uci_defaults_path"
        echo "已处理 luci-app-tailscale 与 tailscale 二进制包的文件冲突（移除静态 config/init，uci-defaults 幂等补充字段）。"
    fi
    return 0
}

fix_oaf_appfilter_acl_conflict() {
    local package_dir="$1"
    local makefile_path="$package_dir/Makefile"

    # ⭐ 修复（2026-12-07）：原 sed 用 /luci-app\.oaf\.json/d，`\.` 匹配的是字面“点”，
    # 而实际文件名是连字符 luci-app-oaf.json → 匹配不到、Makefile 里的 INSTALL_DATA 行
    # 保留下来，但下面的 rm 已把文件删掉 → 编译期 install: cannot stat 失败。
    # 这里按真实文件名（连字符）精确删除该安装行，幂等。
    if [ -f "$makefile_path" ] && grep -q 'luci-app-oaf\.json' "$makefile_path"; then
        sed -i '/luci-app-oaf\.json/d' "$makefile_path"
        echo "已处理 luci-app-oaf 与 appfilter 的 ACL 文件冲突（移除 appfilter Makefile 侧的 luci-app-oaf.json 安装行）。"
    fi

    # 源文件保留与否都不再影响构建：Makefile 已不再引用它。
    # 仍删除以免若日后 Makefile 恢复引用时重新引入重复属主冲突。
    if [ -f "$package_dir/files/luci-app-oaf.json" ]; then
        rm -f "$package_dir/files/luci-app-oaf.json"
        echo "已移除 appfilter 源目录中的 luci-app-oaf.json（ACL 归 luci-app-oaf 负责）。"
    fi
    return 0
}