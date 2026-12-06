#!/usr/bin/env bash
# LuCI 标识、菜单与主题修正。

set_build_signature() {
    local file="$BUILD_DIR/feeds/luci/modules/luci-mod-status/htdocs/luci-static/resources/view/status/include/10_system.js"
    if [ -d "$(dirname "$file")" ] && [ -f $file ]; then
        # sed -i "s/(\(luciversion || ''\))/(\1) + (' compilation framework by ZqinKing, build by Aries')/g" "$file"

        # 插入定制分支信息行（固件版本与内核版本之间）
        # 显示格式: <定制仓库>@<分支>(<哈希>) 基于 <上游仓库>@<分支>(<哈希>) 编译
        # 定制仓库 = 本仓库 (wrt_release，包含全部定制脚本)；上游仓库 = REPO_URL 指向的固件源码
        local fw_root="$BASE_PATH/.."
        local fw_repo fw_branch fw_hash
        fw_repo=$(git -C "$fw_root" remote get-url origin 2>/dev/null | sed -E 's|https?://[^/]+/||; s|\.git$||')
        fw_branch=$(git -C "$fw_root" rev-parse --abbrev-ref HEAD 2>/dev/null)
        fw_hash=$(git -C "$fw_root" rev-parse --short HEAD 2>/dev/null)
        [ -n "$fw_repo" ] || fw_repo="wrt_release"
        [ -n "$fw_branch" ] || fw_branch="unknown"
        [ -n "$fw_hash" ] || fw_hash="unknown"

        local repo_short
        repo_short=$(echo "$REPO_URL" | sed -E 's|https?://[^/]+/||; s|\.git$||')
        local branch_info="${fw_repo}@${fw_branch}(${fw_hash}) 基于 ${repo_short}@${REPO_BRANCH}"
        if [ "$COMMIT_HASH" != "none" ] && [ -n "$COMMIT_HASH" ]; then
            branch_info="${branch_info}(${COMMIT_HASH:0:7})"
        else
            # 未指定提交时，自动获取上游仓库当前 HEAD 哈希（stage_repo_checkout 已检出源码）
            local up_head
            up_head=$(git -C "$BUILD_DIR" rev-parse --short HEAD 2>/dev/null)
            if [ -n "$up_head" ]; then
                branch_info="${branch_info}(${up_head})"
            fi
        fi
        branch_info="${branch_info} 编译"
        # 转义 sed 替换字符串中的特殊字符
        branch_info=$(printf '%s\n' "$branch_info" | sed 's/[\/&]/\\&/g')
        sed -i "/_('Firmware Version')/a\\
\t\t\t_('Custom Branch'),\t'${branch_info}'," "$file"

        # 快速自检：确认插入生效（若上游重构 10_system.js 导致 sed 失效，此处提前暴露）
        if ! grep -q "_('Custom Branch')" "$file" 2>/dev/null; then
            echo "错误：set_build_signature — 在 $file 中未找到 _('Custom Branch')，sed 可能因上游重构而失效。" >&2
            exit 1
        fi

        # 添加中文翻译到 luci-mod-status 的 .po 文件
        # ImmortalWRT/LuCI 简体中文翻译目录为 po/zh_Hans/（非 zh-cn）
        local po_dir="$BUILD_DIR/feeds/luci/modules/luci-mod-status/po"
        local po_file
        po_file=$(find "$po_dir" -type f -name "luci-mod-status.po" \
            \( -path "*/zh_Hans/*" -o -path "*/zh-cn/*" -o -path "*/zh_CN/*" \) 2>/dev/null | head -1)

        if [ -n "$po_file" ]; then
            # 检查是否已存在翻译条目，避免重复插入
            if ! grep -q '"Custom Branch"' "$po_file"; then
                cat >> "$po_file" <<EOF

#: htdocs/luci-static/resources/view/status/include/10_system.js:0
msgid "Custom Branch"
msgstr "定制分支"
EOF
                echo "已注入中文翻译到 $po_file"
            fi
        else
            echo "警告：未找到 luci-mod-status 的简体中文 .po 文件（$po_dir 下无 zh_Hans/zh-cn/zh_CN 目录）" >&2
        fi
    fi
    # 构建标记：由 luci_fixes.sh 写入（引用 target_fixes.sh 的 _mark_ok）
    _mark_ok "custom_branch" "${fw_repo}@${fw_branch}(${fw_hash})" 2>/dev/null || true
}

update_menu_location() {
    local samba4_path="$BUILD_DIR/feeds/luci/applications/luci-app-samba4/root/usr/share/luci/menu.d/luci-app-samba4.json"
    if [ -d "$(dirname "$samba4_path")" ] && [ -f "$samba4_path" ]; then
        sed -i 's/nas/services/g' "$samba4_path"
    fi

    local tailscale_path="$(get_custom_feed_worktree_dir)/luci-app-tailscale/root/usr/share/luci/menu.d/luci-app-tailscale.json"
    if [ -d "$(dirname "$tailscale_path")" ] && [ -f "$tailscale_path" ]; then
        sed -i 's/services/vpn/g' "$tailscale_path"
    fi
}

update_vantage() {
    local repo_url="https://github.com/anothaDev/luci-theme-vantage.git"    local dst_theme_path="$BUILD_DIR/feeds/luci/themes/luci-theme-vantage"
    local dst_app_path="$BUILD_DIR/feeds/luci/applications/luci-app-vantage"
    local tmp_dir
    local commit_hash
    tmp_dir=$(mktemp -d)

    echo "正在更新 Vantage 主题和 dashboard..."

    if ! git_retry clone --depth 1 "$repo_url" "$tmp_dir"; then
        echo "错误：从 $repo_url 克隆 Vantage 仓库失败" >&2
        rm -rf "$tmp_dir"
        exit 1
    fi

    if [ ! -f "$tmp_dir/luci-theme-vantage/Makefile" ] ||
       [ ! -f "$tmp_dir/luci-app-vantage/Makefile" ] ||
       [ ! -f "$tmp_dir/luci-theme-vantage/htdocs/luci-static/vantage/vantage.css" ] ||
       [ ! -d "$tmp_dir/luci-theme-vantage/ucode/template/themes/vantage" ]; then
        echo "错误：Vantage 仓库缺少预期的主题、运行时资源或 dashboard 包目录" >&2
        rm -rf "$tmp_dir"
        exit 1
    fi

    commit_hash=$(git -C "$tmp_dir" rev-parse HEAD)
    echo "Vantage 最新提交: $commit_hash"

    if [ -d "$BUILD_DIR/feeds/luci/themes" ]; then
        find "$BUILD_DIR/feeds/luci/themes" -mindepth 1 -maxdepth 1 ! -name "luci-theme-vantage" -exec rm -rf -- {} +
    fi
    if [ -d "$BUILD_DIR/package/feeds/luci" ]; then
        find "$BUILD_DIR/package/feeds/luci" -mindepth 1 -maxdepth 1 -name "luci-theme-*" ! -name "luci-theme-vantage" -exec rm -rf -- {} +
    fi
    rm -rf "$dst_theme_path" "$dst_app_path"
    mkdir -p "$BUILD_DIR/feeds/luci/themes" "$BUILD_DIR/feeds/luci/applications"
    mv "$tmp_dir/luci-theme-vantage" "$dst_theme_path"
    mv "$tmp_dir/luci-app-vantage" "$dst_app_path"
    rm -rf "$tmp_dir"

    local compatibility_patch="$BASE_PATH/patches/luci-theme-vantage-bootstrap-migration.patch"
    if [[ "$REPO_URL" == "https://github.com/padavanonly/immortalwrt-mt798x-6.6.git" &&
          "$REPO_BRANCH" == "openwrt-24.10-6.6" ]]; then
        compatibility_patch="$BASE_PATH/patches/luci-theme-vantage-padavanonly-migration.patch"
    fi
    local boot_script_dir="$BUILD_DIR/package/base-files/files"
    if ! patch --batch --forward --fuzz=0 --dry-run -d "$boot_script_dir" -p1 < "$compatibility_patch" ||
       ! patch --batch --forward --fuzz=0 -d "$boot_script_dir" -p1 < "$compatibility_patch"; then
        echo "错误：无法应用 LuCI 主题配置迁移补丁" >&2
        return 1
    fi

    echo "Vantage 主题和 dashboard 更新完成"
}

update_argon() {
    # ⭐ 本地定制：默认主题使用官方 Argon（jerrykuku/luci-theme-argon），替代上游 Vantage。
    # 官方版 Makefile 已声明 +ucode-mod-math（旧 ZqinKing fork 漏声明导致 header.ut 报 500），
    # 自带 uci-defaults/30_luci-theme-argon 注册 luci.themes.Argon 与 mediaurlbase，
    # 因此不需要 Vantage 那套迁移补丁。
    local repo_url="https://github.com/jerrykuku/luci-theme-argon.git"
    local dst_theme_path="$BUILD_DIR/feeds/luci/themes/luci-theme-argon"
    local tmp_dir
    tmp_dir=$(mktemp -d)

    echo "正在更新 Argon 主题..."

    if ! git_retry clone --depth 1 "$repo_url" "$tmp_dir"; then
        echo "错误：从 $repo_url 克隆 Argon 主题仓库失败" >&2
        rm -rf "$tmp_dir"
        exit 1
    fi

    if [ ! -f "$tmp_dir/Makefile" ] || [ ! -d "$tmp_dir/htdocs/luci-static/argon" ]; then
        echo "错误：Argon 仓库缺少预期的 Makefile 或 htdocs/luci-static/argon 目录" >&2
        rm -rf "$tmp_dir"
        exit 1
    fi

    echo "Argon 最新提交: $(git -C "$tmp_dir" rev-parse HEAD)"

    # 只保留 Argon：清掉 feeds 里其它主题，避免 luci 集合依赖落到别的主题包
    if [ -d "$BUILD_DIR/feeds/luci/themes" ]; then
        find "$BUILD_DIR/feeds/luci/themes" -mindepth 1 -maxdepth 1 ! -name "luci-theme-argon" -exec rm -rf -- {} +
    fi
    if [ -d "$BUILD_DIR/package/feeds/luci" ]; then
        find "$BUILD_DIR/package/feeds/luci" -mindepth 1 -maxdepth 1 -name "luci-theme-*" ! -name "luci-theme-argon" -exec rm -rf -- {} +
    fi

    rm -rf "$dst_theme_path"
    mkdir -p "$BUILD_DIR/feeds/luci/themes"
    rm -rf "$tmp_dir/.git"
    mv "$tmp_dir" "$dst_theme_path"

    echo "Argon 主题更新完成"
}
