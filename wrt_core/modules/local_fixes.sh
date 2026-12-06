#!/usr/bin/env bash
# ⭐ 本地定制：把上游重构中已删除/改名的模块里的本地修正集中到本文件。
# 上游 2026-12 重构删除了 modules/feed_source_fixes.sh 与 modules/cups.sh，
# 本模块保留依赖这两处的本地定制逻辑，避免跟随重构时静默丢失。

sync_ovpn_dco_patches() {
    # 上游 54c4f0f 在 core package/kernel/ovpn-dco 新增兼容补丁：
    #   0002-fix-6-18-40-recvmsg-signature（适配 Linux 6.18.40+ 移除 proto::recvmsg 的 addr_len）
    #   0001-do-not-use-EIP-197（禁用与 SafeXcel EIP-197 加密引擎不兼容的异步路径）
    # 但 install_feeds 使用 `-f` 强制以 feeds 版本覆盖 core 包（install_feeds → feeds install -a -f），
    # 导致 core 内补丁不生效、ovpn-backports 在 6.18.40+ 内核下编译失败。
    # 这里把 core 补丁同步到 feeds 版本（feeds/packages/kernel/ovpn-dco/patches/），
    # 编译时即自动应用到 ovpn-backports 源码。
    #
    # ⭐ 本地定制（2026-08-17）：ovpn-backports ≥ 7.1.0.2026080300 已在上游源码内置
    #   OVPN_PROTO_RECVMSG_HAS_ADDR_LEN 修复（tcp.c 的 ovpn_tcp_recvmsg 签名条件化），
    #   openwrt/packages 更新到该版本时也已删除 0002 补丁（patches 仅剩 0001）。
    #   若仍把 core 的旧 0002 同步过去，应用到新版源码会 Hunk #1 FAILED 导致构建失败。
    #   故按 feeds 实际 PKG_VERSION 判断：≥ 7.1.0.2026080300 时跳过 0002。
    local core_patches="$BUILD_DIR/package/kernel/ovpn-dco/patches"
    local feeds_dir="$BUILD_DIR/feeds/packages/kernel/ovpn-dco"
    local feeds_patches="$feeds_dir/patches"
    local feeds_ver=""
    local skip_patch=""

    if [[ -f "$feeds_dir/Makefile" ]]; then
        feeds_ver=$(sed -n 's/^PKG_VERSION:=7\.1\.0\.\([0-9][0-9]*\)$/\1/p' "$feeds_dir/Makefile" | head -1)
        if [[ -n "$feeds_ver" && "$feeds_ver" -ge 2026080300 ]]; then
            skip_patch="0002-fix-6-18-40-recvmsg-signature.patch"
            echo "ovpn-dco: feeds 版本 7.1.0.$feeds_ver 已内置 recvmsg 修复，跳过同步 $skip_patch"
        fi
    fi

    if [[ -d "$core_patches" && -d "$feeds_dir" ]]; then
        mkdir -p "$feeds_patches"
        for patch in "$core_patches"/*.patch; do
            [[ -f "$patch" ]] || continue
            local name
            name=$(basename "$patch")
            if [[ -n "$skip_patch" && "$name" == "$skip_patch" ]]; then
                continue
            fi
            if [[ ! -f "$feeds_patches/$name" ]]; then
                cp "$patch" "$feeds_patches/"
                echo "ovpn-dco: 同步补丁 $name 至 feeds 版本（规避 -f 覆盖丢失 core 补丁）"
            fi
        done
    fi
}

# ⭐ 修复 luci-app-cupsd 的 CUPS 界面 500（Runtime error）：
# APK 迁移后移除 luci-lib-ipkg，page1.lua 的 require("luci.model.ipkg") 成死引用
# （页面实际未使用该模块）→ 访问 /admin/services/cupsd 报 module 'luci.model.ipkg' not found。
fix_cups_luci_ipkg_require() {
    local page1_path="$(get_custom_feed_worktree_dir)/luci-app-cupsd/root/usr/lib/lua/luci/model/cbi/cupsd/page1.lua"

    if [[ ! -f "$page1_path" ]]; then
        echo "cups: luci-app-cupsd page1.lua not found, skip: $page1_path"
        return 0
    fi

    if ! grep -q 'require("luci.model.ipkg")' "$page1_path"; then
        echo "cups: page1.lua 已无 luci.model.ipkg 引用，跳过"
        return 0
    fi

    sed -i '/require("luci.model.ipkg")/d' "$page1_path"
    echo "cups: 已移除 page1.lua 的 luci.model.ipkg 死引用（修复 CUPS 界面 500）"
    return 0
}

# ═══════════════════════════════════════════════════════════
# 构建标记系统：各定制步骤写入 $BUILD_DIR/.build_marks/，
# CI 通过读取标记替代 grep/find 猜测，实现"主动上报"。
# ═══════════════════════════════════════════════════════════
BUILD_MARKS_DIR="${BUILD_DIR}/.build_marks"
_mark_init() {
    mkdir -p "$BUILD_MARKS_DIR"
}

_mark_ok() {
    local name="$1" detail="${2:-}"
    _mark_init
    if [ -n "$detail" ]; then
        echo "ok ${detail}" > "$BUILD_MARKS_DIR/${name}"
    else
        echo "ok" > "$BUILD_MARKS_DIR/${name}"
    fi
}

_mark_fail() {
    local name="$1" reason="$2"
    _mark_init
    echo "fail ${reason}" > "$BUILD_MARKS_DIR/${name}"
}

fix_nn6000_led_label() {
    # 修正 NN6000 DTS 中 GPIO 极性标志，使其匹配低电平有效（ACTIVE_LOW）的 LED 硬件。
    #
    # 经 2026-07-19 在原厂固件和 ImmortalWRT 上交叉验证确认:
    #   GPIO 50 → 🔴 红 (status-red)
    #   GPIO 70 → 🟢 绿 (status-green)
    #   GPIO 69 → 🔵 蓝 (status-blue)
    #
    # 真实问题: ImmortalWRT DTS 中 gpios 的 flags 为 GPIO_ACTIVE_HIGH (0x00)，
    # 但硬件为低电平有效（common anode），应使用 GPIO_ACTIVE_LOW (0x01)。
    #
    # 修复: 搜索以下位置，找到包含 status-red 的文件，将其 gpios flags
    #       从 GPIO_ACTIVE_HIGH (0) 改为 GPIO_ACTIVE_LOW (1)，并添加 active-low;
    #   - target/linux/qualcommax/patches-[0-9]*/  (内核补丁，NN6000 DTS 通常在此)
    #   - target/linux/qualcommax/dts/              (原始 DTS 目录)
    #   - target/linux/qualcommax/files-[0-9]*/     (内核覆层目录)
    #
    # DTS 格式示例:
    #   修复前: gpios = <&tlmm 50 GPIO_ACTIVE_HIGH>;
    #   修复后: gpios = <&tlmm 50 GPIO_ACTIVE_LOW>;
    #           active-low;

    local fixed=0
    local search_dirs=()
    local found_files=()

    # 构建搜索目录列表（按优先级）
    # 1. patches-[0-9]* 目录 — NN6000 DTS 常以内核补丁形式存在
    local patch_dir
    patch_dir=$(find "$BUILD_DIR/target/linux/qualcommax" -maxdepth 1 -type d -name "patches-[0-9]*" 2>/dev/null | head -1)
    [ -n "$patch_dir" ] && search_dirs+=("$patch_dir")

    # 2. files-[0-9]* 内核覆层目录
    local files_dir
    files_dir=$(find "$BUILD_DIR/target/linux/qualcommax" -maxdepth 1 -type d -name "files-[0-9]*" 2>/dev/null | head -1)
    [ -n "$files_dir" ] && search_dirs+=("$files_dir")

    # 3. dts/ 目录
    [ -d "$BUILD_DIR/target/linux/qualcommax/dts" ] && search_dirs+=("$BUILD_DIR/target/linux/qualcommax/dts")

    if [ ${#search_dirs[@]} -eq 0 ]; then
        echo "警告: 未找到 Qualcommax DTS/patches 目录，跳过 LED GPIO 极性修正" >&2
        return
    fi

    # 在所有搜索目录中找包含 status-red 的文件
    for dir in "${search_dirs[@]}"; do
        while read -r file; do
            found_files+=("$file")
        done < <(grep -rli "status-red" "$dir" --include="*.dts" --include="*.dtsi" --include="*.patch" 2>/dev/null || true)
    done

    # 过滤：仅保留 Link/NN6000 设备文件，避免误伤其他 IPQ60xx 设备
    # （如 ipq6010-philips.dtsi 也有 status-red 但 GPIO 映射完全不同）
    local filtered_files=()
    local f
    for f in "${found_files[@]}"; do
        case "$(basename "$f")" in
            *link*|*nn6000*|*NN6000*|*LINK*|*Link*)
                filtered_files+=("$f")
                ;;
            *)
                echo "  ⏭ 跳过非 NN6000/Link 文件: $(echo "$f" | sed "s|$BUILD_DIR/||")"
                ;;
        esac
    done
    found_files=("${filtered_files[@]}")

    if [ ${#found_files[@]} -eq 0 ]; then
        echo "警告: 未找到 NN6000/Link 的 DTS/补丁文件（含 status-red），跳过 LED GPIO 极性修正" >&2
        return
    fi

    # 去重
    local unique_files=()
    local f
    for f in "${found_files[@]}"; do
        local already=0
        local u
        for u in "${unique_files[@]}"; do
            [ "$u" = "$f" ] && { already=1; break; }
        done
        [ "$already" -eq 0 ] && unique_files+=("$f")
    done

    echo "发现 ${#unique_files[@]} 个含 status-red 的文件:"
    for f in "${unique_files[@]}"; do
        echo "  → $(echo "$f" | sed "s|$BUILD_DIR/||")"
    done

    # 在每个文件中修正三个 LED 节点的 GPIO 极性
    for dts_file in "${unique_files[@]}"; do
        for node in status-red status-green status-blue; do
            if grep -q "$node" "$dts_file"; then
                # Step 1: GPIO_ACTIVE_HIGH → GPIO_ACTIVE_LOW（对 raw DTS 和 .patch 都有效）
                sed -i "/$node {/,/};/{
                    /gpios =/s/GPIO_ACTIVE_HIGH/GPIO_ACTIVE_LOW/g
                }" "$dts_file"

                # Step 2: 添加 active-low; 属性（兼容 raw DTS 和 .patch 两种格式）
                #   .patch 文件行前缀为 "+"，需保留前缀；raw DTS 无前缀
                sed -i "/$node {/,/};/{
                    /active-low;/!{
                        /^[+]/ s/\(+\)\(.*$node {\)/\1\2\n\1\t\tactive-low;/
                        /^[^+]/ s/\($node {\)/\1\n\t\tactive-low;/
                    }
                }" "$dts_file"

                echo "  ✅ 已修正 $node: GPIO_ACTIVE_HIGH → ACTIVE_LOW, +active-low;"
                fixed=1
            fi
        done
    done

    if [ "$fixed" -eq 1 ]; then
        echo "完成: NN6000 LED GPIO 极性已从 ACTIVE_HIGH 修正为 ACTIVE_LOW（共 ${#unique_files[@]} 个文件）"
        _mark_ok "dts_nn6000_led" "${#unique_files[@]} files, $(grep -c 'active-low;' "${unique_files[@]}" 2>/dev/null || echo 0) active-low props"
    else
        echo "警告: 未找到需要修正的 LED 节点" >&2
        _mark_fail "dts_nn6000_led" "no status-red nodes found in Link/NN6000 DTS"
    fi
}

update_hdsentinel() {
    local hds_arch="armv8"
    local hds_url="https://www.hdsentinel.com/hdslin/hdsentinel-armv8.zip"
    local hds_zip="hdsentinel-armv8.zip"
    local hds_dest="$BUILD_DIR/files/bin/HDSentinel"
    local tmp_dir="${TMPDIR:-/tmp}/hdsentinel-$$"
    local local_zip="$BASE_PATH/prebuilt_packages/hdsentinel"

    # 检测目标架构，选择正确的 HDSentinel 版本
    if [[ -n "$DEV_NAME" ]]; then
        local dev_config="$BASE_PATH/deconfig/$DEV_NAME.config"
        if [[ -f "$dev_config" ]] && grep -q "CONFIG_TARGET_x86_64=y" "$dev_config" 2>/dev/null; then
            hds_arch="x64"
            hds_url="https://www.hdsentinel.com/hdslin/hdsentinel-020c-x64.zip"
            hds_zip="hdsentinel-020c-x64.zip"
        fi
    fi

    echo "正在下载 HDSentinel (${hds_arch})..."
    mkdir -p "$tmp_dir"

    # 阶段 1：尝试网络下载
    local use_local=0
    local fail_reason=""
    if ! wget_retry -q "$hds_url" -O "$tmp_dir/$hds_zip"; then
        echo "警告：下载 HDSentinel (${hds_arch}) 失败，尝试本地副本..." >&2
        use_local=1
        fail_reason="wget failed"
    fi

    # 阶段 2：验证文件有效性（大小 + zip 格式）
    if [[ "$use_local" -eq 0 ]]; then
        local dl_size
        dl_size=$(stat -c%s "$tmp_dir/$hds_zip" 2>/dev/null || echo 0)
        if [[ "$dl_size" -lt 524288 ]]; then
            echo "警告：下载的 HDSentinel 过小 (${dl_size} bytes)，转用本地副本..." >&2
            use_local=1
            fail_reason="too small (${dl_size} bytes)"
        elif ! unzip -tq "$tmp_dir/$hds_zip" 2>/dev/null; then
            echo "警告：下载的 HDSentinel 不是有效 zip，转用本地副本..." >&2
            use_local=1
            fail_reason="invalid zip"
        fi
    fi

    # 阶段 3：本地副本回退（统一入口）
    if [[ "$use_local" -eq 1 ]]; then
        if [[ -f "$local_zip/$hds_zip" ]]; then
            echo "使用本地副本: $local_zip/$hds_zip"
            \cp -f "$local_zip/$hds_zip" "$tmp_dir/$hds_zip"
            _mark_ok "hdsentinel" "fallback to local copy (${fail_reason})"
        else
            echo "警告：本地副本也不存在 ($local_zip/$hds_zip)，跳过 HDSentinel 集成" >&2
            _mark_fail "hdsentinel" "no local backup (${fail_reason})"
            rm -rf "$tmp_dir"
            return 0
        fi
    fi

    if ! unzip -q -o "$tmp_dir/$hds_zip" -d "$tmp_dir"; then
        echo "警告：解压 HDSentinel 失败，跳过 HDSentinel 集成" >&2
        rm -rf "$tmp_dir"
        return 0
    fi

    local extracted
    extracted=$(find "$tmp_dir" -maxdepth 1 -type f -executable -o -name "HDSentinel" -o -name "hdsentinel" 2>/dev/null | head -1)
    if [[ -z "$extracted" ]]; then
        # 尝试查找任何非目录、非 zip 的文件
        extracted=$(find "$tmp_dir" -maxdepth 1 -type f ! -name "*.zip" | head -1)
    fi

    if [[ -n "$extracted" ]]; then
        install -Dm755 "$extracted" "$hds_dest"
        echo "HDSentinel 已安装到 $hds_dest"

        # ⭐ 创建全局包装脚本：输入 hdsentinel 即可直接调用（内部自动通过 glibc-run 加载）
        local wrapper_path="$BUILD_DIR/files/usr/bin/hdsentinel"
        mkdir -p "$(dirname "$wrapper_path")"
        cat > "$wrapper_path" << 'HDSEOF'
#!/bin/sh
# ⭐ HDSentinel 全局包装脚本：自动通过 glibc-run 加载 glibc 二进制
exec glibc-run /bin/HDSentinel "$@"
HDSEOF
        chmod +x "$wrapper_path"
        echo "全局包装脚本已创建: $wrapper_path（终端输入 hdsentinel 即可使用）"

        # ⭐ 设置 HDSENTINEL 全局环境变量，供脚本检测
        local profile_d="$BUILD_DIR/files/etc/profile.d"
        mkdir -p "$profile_d"
        cat > "$profile_d/hdsentinel.sh" << 'ENVEOF'
# ⭐ HDSentinel 环境变量
export HDSENTINEL="/bin/HDSentinel"
ENVEOF
        chmod +x "$profile_d/hdsentinel.sh"
        echo "环境变量已设置: HDSENTINEL=/bin/HDSentinel"
        _mark_ok "hdsentinel" "installed ${hds_arch} $(stat -c%s "$hds_dest") bytes"
    else
        echo "警告：未找到解压后的 HDSentinel 二进制文件，跳过 HDSentinel 集成" >&2
        ls -la "$tmp_dir"
        _mark_fail "hdsentinel" "binary not found after unzip"
        rm -rf "$tmp_dir"
        return 0
    fi

    rm -rf "$tmp_dir"
    _mark_ok "hdsentinel" "installed ${hds_arch}" 2>/dev/null || true  # 兜底：如果上面没写标记
}

install_prebuilt_ipks() {
    local pkg_dir="$BASE_PATH/prebuilt_packages/pkgs"
    local target_dir="$BUILD_DIR/files"
    local count=0

    if [[ ! -d "$pkg_dir" ]]; then
        echo "警告：预编译包目录不存在 ($pkg_dir)" >&2
        return 0
    fi

    local ipk_files=(
        "$pkg_dir/qbittorrent_"*.ipk
    )

    echo "正在注入预编译 IPK 到固件..."
    for ipk in "${ipk_files[@]}"; do
        [[ -f "$ipk" ]] || continue
        local name
        name=$(basename "$ipk")
        echo "  [${name}] 解压中..."

        local tmp_dir
        tmp_dir=$(mktemp -d)

        # 解压 .ipk — 标准格式为 ar 归档，但部分 IPK 为 gzip 包裹的 tar 归档
        # 策略：优先 7zz/7z 直接提取；若未得到 debian-binary 则尝试管道二次提取
        local extracted=0
        if command -v 7zz &>/dev/null; then
            (cd "$tmp_dir" && 7zz x "$ipk" -y -bso0 -bsp0) 2>/dev/null
            extracted=1
        elif command -v 7z &>/dev/null; then
            (cd "$tmp_dir" && 7z x "$ipk" -y -bso0 -bsp0) 2>/dev/null
            extracted=1
        else
            echo "  警告: 无法解压 ${name}（7zz/7z 均不可用）" >&2
            rm -rf "$tmp_dir"
            continue
        fi

        # 若直接解压未产生 debian-binary，说明可能是 gzip+tarball 格式
        # 此时 7zz/7z 只解了 gzip 层，还需提取内层 tar
        if [ ! -f "$tmp_dir/debian-binary" ] && [ "$extracted" -eq 1 ]; then
            local tar_file
            tar_file=$(find "$tmp_dir" -maxdepth 1 -type f | head -1)
            if [[ -n "$tar_file" ]]; then
                # 通过管道传递内层 tar 给 7zz/7z 以 -ttar 模式解压
                if command -v 7zz &>/dev/null; then
                    7zz x "$tar_file" -y -bso0 -bsp0 -o"$tmp_dir" 2>/dev/null
                elif command -v 7z &>/dev/null; then
                    7z x "$tar_file" -y -bso0 -bsp0 -o"$tmp_dir" 2>/dev/null
                fi
                rm -f "$tar_file" 2>/dev/null
            fi
        fi

        # 验证解压是否成功
        if [ ! -f "$tmp_dir/debian-binary" ]; then
            echo "  警告: 解压 ${name} 失败，未找到 debian-binary" >&2
            rm -rf "$tmp_dir"
            continue
        fi

        # 解压 data.tar.* 到目标目录
        local data_tar
        for data_tar in "$tmp_dir/data.tar."*; do
            if [[ -f "$data_tar" ]]; then
                tar -xf "$data_tar" -C "$target_dir" 2>/dev/null || {
                    echo "  警告: 解压 data 包失败 (${name})" >&2
                }
            fi
        done

        rm -rf "$tmp_dir"
        count=$((count + 1))
    done

    echo "结果: ${count} 个预编译 IPK 已注入固件"
    _mark_ok "prebuilt_ipks" "${count} injected"
}

install_led_control() {
    echo "正在安装 RGB LED 互联网状态指示灯（led-ctrl 服务方案）..."
    local count=0

    # 安装 led-ctl CLI 调试工具到 /sbin/
    install -Dm755 "$BASE_PATH/patches/led-ctl" "$BUILD_DIR/package/base-files/files/sbin/led-ctl" && {
        ((++count))
        echo "  → /sbin/led-ctl（CLI 调试工具）"
        _mark_ok "file_led-ctl"
    } || _mark_fail "file_led-ctl" "install failed"

    # 安装 led-ctrl 互联网监测服务
    install -Dm755 "$BASE_PATH/patches/led-ctrl.init" "$BUILD_DIR/package/base-files/files/etc/init.d/led-ctrl" && {
        ((++count))
        echo "  → /etc/init.d/led-ctrl（互联网监测服务）"
        _mark_ok "file_led-ctrl.init"
    } || _mark_fail "file_led-ctrl.init" "install failed"

    # 安装 UCI defaults 首次启动配置
    install -Dm544 "$BASE_PATH/patches/994_led_config" "$BUILD_DIR/package/base-files/files/etc/uci-defaults/994_led_config" && {
        ((++count))
        echo "  → /etc/uci-defaults/994_led_config"
        _mark_ok "file_994_led_config"
    } || _mark_fail "file_994_led_config" "install failed"

    echo "完成: led-ctrl 服务 + UCI LED 条目已安装"
    _mark_ok "led_control" "${count}/3 files"
}

# ⭐ 本地定制：本地独有的 uci-defaults（上游 fix_default_set 只装 991/992，993/995 为本仓库新增）
install_local_uci_defaults() {
    install -Dm544 "$BASE_PATH/patches/993_run-custom-boot-scripts" \
        "$BUILD_DIR/package/base-files/files/etc/uci-defaults/993_run-custom-boot-scripts" && \
        _mark_ok "file_993_custom_boot" || _mark_fail "file_993_custom_boot" "install failed"
    install -Dm544 "$BASE_PATH/patches/995_disable_unused_services" \
        "$BUILD_DIR/package/base-files/files/etc/uci-defaults/995_disable_unused_services" && \
        _mark_ok "file_995_disable_services" || _mark_fail "file_995_disable_services" "install failed"
    _mark_ok "local_uci_defaults" "993,995"
}

# ═══════════════════════════════════════════════════════════
# ⭐ 本地定制：APK 软件源与包/服务修正（上游已移除或重构的部分）
# ═══════════════════════════════════════════════════════════

install_opkg_distfeeds() {
    local emortal_def_dir="$BUILD_DIR/package/emortal/default-settings"
    local distfeeds_conf="$emortal_def_dir/files/99-distfeeds.conf"

    if [ -d "$emortal_def_dir" ] && [ ! -f "$distfeeds_conf" ]; then
        # ⭐ 本地定制：PACKAGE_MANAGER=apk 时生成 apk 格式 repositories（全面转向 APK）。
        # apk 模式：/etc/apk/repositories.d/distfeeds.list，URL 指向 packages.adb；
        # ImmortalWRT 25.12-SNAPSHOT 官方源已全面切换为 APK（含 packages.adb + packages.adb.sig）。
        if [[ "${PACKAGE_MANAGER:-apk}" == "apk" ]]; then
            cat <<'EOF' >"$distfeeds_conf"
# ImmortalWRT 25.12-SNAPSHOT 官方源
https://downloads.immortalwrt.org/releases/25.12-SNAPSHOT/packages/aarch64_cortex-a53/base/packages.adb
https://downloads.immortalwrt.org/releases/25.12-SNAPSHOT/packages/aarch64_cortex-a53/luci/packages.adb
https://downloads.immortalwrt.org/releases/25.12-SNAPSHOT/packages/aarch64_cortex-a53/packages/packages.adb
https://downloads.immortalwrt.org/releases/25.12-SNAPSHOT/packages/aarch64_cortex-a53/routing/packages.adb
https://downloads.immortalwrt.org/releases/25.12-SNAPSHOT/packages/aarch64_cortex-a53/telephony/packages.adb

# ⭐ 本地定制：国内镜像（北京大学开源镜像站，同步官方未重新签名，同一 25.12 公钥可验证）
https://mirrors.pku.edu.cn/immortalwrt/releases/25.12-SNAPSHOT/packages/aarch64_cortex-a53/base/packages.adb
https://mirrors.pku.edu.cn/immortalwrt/releases/25.12-SNAPSHOT/packages/aarch64_cortex-a53/luci/packages.adb
https://mirrors.pku.edu.cn/immortalwrt/releases/25.12-SNAPSHOT/packages/aarch64_cortex-a53/packages/packages.adb
https://mirrors.pku.edu.cn/immortalwrt/releases/25.12-SNAPSHOT/packages/aarch64_cortex-a53/routing/packages.adb
https://mirrors.pku.edu.cn/immortalwrt/releases/25.12-SNAPSHOT/packages/aarch64_cortex-a53/telephony/packages.adb
EOF
        else
            cat <<'EOF' >"$distfeeds_conf"
src/gz openwrt_base https://downloads.immortalwrt.org/releases/24.10-SNAPSHOT/packages/aarch64_cortex-a53/base/
src/gz openwrt_luci https://downloads.immortalwrt.org/releases/24.10-SNAPSHOT/packages/aarch64_cortex-a53/luci/
src/gz openwrt_packages https://downloads.immortalwrt.org/releases/24.10-SNAPSHOT/packages/aarch64_cortex-a53/packages/
src/gz openwrt_routing https://downloads.immortalwrt.org/releases/24.10-SNAPSHOT/packages/aarch64_cortex-a53/routing/
src/gz openwrt_telephony https://downloads.immortalwrt.org/releases/24.10-SNAPSHOT/packages/aarch64_cortex-a53/telephony/
EOF
        fi

        sed -i "/define Package\/default-settings\/install/a\\
\\t\$(INSTALL_DIR) \$(1)/etc\\n\
\t\$(INSTALL_DATA) ./files/99-distfeeds.conf \$(1)/etc/99-distfeeds.conf\n" $emortal_def_dir/Makefile

        if [[ "${PACKAGE_MANAGER:-apk}" == "apk" ]]; then
            # apk 模式：repositories.d 保留签名校验（官方源带 packages.adb.sig，keyring 提供公钥）
            sed -i "/exit 0/i\\
mkdir -p '/etc/apk/repositories.d'\\n\
[ -f '/etc/99-distfeeds.conf' ] && mv '/etc/99-distfeeds.conf' '/etc/apk/repositories.d/distfeeds.list'\\n" $emortal_def_dir/files/99-default-settings
        else
            sed -i "/exit 0/i\\
[ -f \'/etc/99-distfeeds.conf\' ] && mv \'/etc/99-distfeeds.conf\' \'/etc/opkg/distfeeds.conf\'\\n\\
sed -ri \'/check_signature/s@^[^#]@#&@\' /etc/opkg.conf\\n" $emortal_def_dir/files/99-default-settings
        fi
    fi
}

fix_openwrt_keyring_25_12() {
    # ⭐ 本地定制：ImmortalWRT 25.12-SNAPSHOT 官方源改用 25.12 专属签名公钥
    #（immortalwrt-25.12.pem，签名 key 467a35c14d7fbc5c），但 main 分支 openwrt-keyring
    # 仅安装 immortalwrt-snapshots.pem / openwrt-snapshots.pem（旧快照密钥）→
    # apk update 报 UNTRUSTED signature（软件源密钥未更新）。
    # 构建期给 openwrt-keyring 追加安装 25.12 专属公钥（keyring 源仓库 14e1f88 的 apk/ 已含）。
    local keyring_makefile="$BUILD_DIR/package/system/openwrt-keyring/Makefile"
    if [ -f "$keyring_makefile" ] && ! grep -q 'immortalwrt-25.12.pem' "$keyring_makefile"; then
        sed -i 's#\t\$(INSTALL_DATA) \$(PKG_BUILD_DIR)/apk/immortalwrt-snapshots.pem \$(1)/etc/apk/keys/#&\n\t\$(INSTALL_DATA) \$(PKG_BUILD_DIR)/apk/immortalwrt-25.12.pem \$(1)/etc/apk/keys/\n\t\$(INSTALL_DATA) \$(PKG_BUILD_DIR)/apk/openwrt-25.12.pem \$(1)/etc/apk/keys/#' "$keyring_makefile"
        echo "已为 openwrt-keyring 追加安装 25.12 专属签名公钥。"
    fi
}

update_adguardhome() {
    # 2026-08-01: 切换回官方 openwrt/luci 源，不再使用 ZqinKing fork
    # 保留函数体作为占位，如需再次启用自定义版本，取消下方注释
    :
    # local adguardhome_dir="$(get_custom_feed_package_dir)/luci-app-adguardhome"
    # local repo_url="https://github.com/ZqinKing/luci-app-adguardhome.git"
    #
    # echo "正在更新 luci-app-adguardhome..."
    # rm -rf "$adguardhome_dir" 2>/dev/null
    #
    # if ! git_retry clone --depth 1 "$repo_url" "$adguardhome_dir"; then
    #     echo "错误：从 $repo_url 克隆 luci-app-adguardhome 仓库失败" >&2
    #     exit 1
    # fi
}

fix_easytier_lua() {
    local file_path="$(get_custom_feed_package_dir)/luci-app-easytier/luasrc/model/cbi/easytier.lua"
    if [ -f "$file_path" ]; then
        sed -i 's/util.pcdata/xml.pcdata/g' "$file_path"
    fi
}
