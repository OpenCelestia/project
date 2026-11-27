#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
pwd_dir=$(dirname $0)

BUILD_SRC_DIR=$1
REL_SOC_PLATFORM_DIR=$2
RESOURCE_INSTALL_DIR=$3
SOC_PLATFORM_INSTALL_DIR=$4


image_md5_write() {

    if [[ "$CONFIG_CELESTIA_FASTSYS" = "y" ]]; then
        if [[ -n "$CONFIG_KERN_DTB_NAME" && "$CONFIG_KERN_DTB_NAME" == *ACTION_FASTSYS* ]]; then
            CONFIG_SOC_DTB=${CONFIG_KERN_DTB_NAME}.dtb
        elif [[ "$CONFIG_BOARD_SUPPORT_LCD" = "y" ]]; then
            if [[ "$CONFIG_BOARD_SUPPORT_DMIC" = "y" ]]; then
                CONFIG_SOC_DTB=EVB_CBDM_KM02X_FASTSYS_LCD_DMIC_V1.0.0.dtb
            else
                CONFIG_SOC_DTB=EVB_CBDM_KM02X_FASTSYS_LCD_V1.0.0.dtb
            fi
        fi
    else
        if [[ "$CONFIG_BOARD_SUPPORT_LCD" = "y" ]]; then
            if [[ "$CONFIG_BOARD_SUPPORT_DMIC" = "y" ]]; then
                CONFIG_SOC_DTB=EVB_CBDM_KM02X_LCD_DMIC_V1.0.0.dtb
            else
                CONFIG_SOC_DTB=EVB_CBDM_KM02X_LCD_V1.0.0.dtb
            fi
        else
            CONFIG_SOC_DTB=EVB_CBDM_KM02X_V1.0.0.dtb
        fi
    fi


    if [ $CONFIG_CHIP_TYPE = "KM02D" ]; then
        md5_output_file="env_av200_128MB_fastsys.img"
        md5_files=("env_md5.img"
                "dss_anyka_av200_fastsys_sc450ai.bin"
                "fastsys_uImage"
                "fw_jump_header.bin"
                "uImage"
                "initfs.img"
                $CONFIG_SOC_DTB)
    fi

    if [ $CONFIG_CHIP_TYPE = "KM02X" ]; then
        if [[ -n "$CONFIG_KERN_DTB_NAME" && "$CONFIG_KERN_DTB_NAME" == *ACTION_FASTSYS* ]]; then
            # Same name as patch_fastsys/tools/burntool + spl_fastsys burntool config
            md5_output_file="env_av200_256MB_action_camera_spinor_spl_fastsys.img"
        else
            md5_output_file="env_av200_256MB_fastsys.img"
        fi
        md5_files=("env_md5.img"
                "dss_anyka_av200_fastsys_sc450ai.bin"
                "fastsys_uImage"
                "fw_jump_header.bin"
                "uImage"
                "initfs.img"
                $CONFIG_SOC_DTB)
    fi

    echo "******************************"
    echo $CONFIG_SOC_DTB

    offset=0xe00
    structure_size=40
    total_size=$((structure_size * ${#md5_files[@]}))
    cd $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/tools/burntool

    offset=$((${offset}))
    dd if=${md5_output_file} of=env_md5.img bs=1 count="$offset" 2>/dev/null
    dd if=/dev/zero of="$md5_output_file" bs=1 seek="$offset" count="$total_size" 2>/dev/null

    for file in "${md5_files[@]}"; do
        file_size=$(stat -c%s "$file")
        if [ $file = "fastsys_uImage" ] || [  $file = "fw_jump_header.bin" ]; then
            file_size=$((file_size - 64))
            dd if="$file" of=temp_output.bin bs=1 skip=64 count="$file_size" conv=notrunc 2>/dev/null
            md5_value=$(md5sum temp_output.bin | awk '{print $1}')
            rm temp_output.bin
        else
            md5_value=$(md5sum "$file" | awk '{print $1}')
        fi
        file_size_hex=$(printf "%08x" "$file_size")
        md5_value_hex=$(echo -n "$md5_value")

        echo -n "$file_size_hex$md5_value_hex" | dd of="$md5_output_file" bs=1 seek="$offset" conv=notrunc 2>/dev/null

        echo "File: $file"
        echo " Size $file_size bytes $file_size_hex"
        echo " MD5: $md5_value"
        echo " Written to offset: $offset"
        echo ""
        offset=$((offset + structure_size))
    done
    rm env_md5.img

    cd -
}


cd $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR

source ./config.mk

# SDK 版本判定：V3.00 快启是双系统（SPL+FASTSYS+ISPCONF+ARGS），
# 且 uboot 是 out-of-tree 构建（产物在 build/ubd），镜像/烧录配置按新布局装配。
SDK_IS_V300=n
case "$REL_SOC_PLATFORM_DIR" in
    *V3.00*) SDK_IS_V300=y ;;
esac

# build_rootfs stage_tslib_to_install() needs third-party install path from top-level build.sh
export THIRD_PARTY_INSTALL_DIR

#cp -rf $(RESOURCE_INSTALL_DIR)/* rootfs/rootfs/usr/


# 将驱动KO安装到文件系统中
mkdir -p rootfs/ko
cp -rf os/driver/* rootfs/ko/

# 制作文件系统（tslib 在 build_rootfs.sh prepare_install_pack 内打入 install/）
./scripts/build_rootfs.sh all

# 把 usr.sqsh4 中裁掉、改由 U 盘提供的库同步进 install/lib，
# 现场插上 U 盘后由 start_ipc_main.sh 的 LD_LIBRARY_PATH(/mnt/install/lib) 加载。
# 校验烧录镜像不超出分区表声明的容量（V3.00 快启专用；超出即整包报错，避免烧废片）
check_partition_images() {
    local def=$1 bdir=$2
    [ -f "$def" ] || return 0
    local flash=0 rest_idx=-1 idx=0
    local names=() sizes=() files=()
    while IFS= read -r line; do
        line=${line%%#*}
        line=$(echo "$line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        [ -z "$line" ] && continue
        if echo "$line" | grep -q '^PART[[:space:]]'; then
            set -- $line
            names+=("$2"); sizes+=("$3"); files+=("$4")
        else
            case "$line" in
                FLASH_SIZE*) flash=$(( ${line#*=} )) ;;
            esac
        fi
    done < "$def"
    # 剩余空间分区（APP）
    local other=0
    for i in "${!sizes[@]}"; do
        [ "${sizes[$i]}" = "-" ] && { rest_idx=$i; continue; }
        other=$(( other + sizes[i] ))
    done
    local rest=0
    [ $rest_idx -ge 0 ] && [ "$flash" -gt 0 ] && rest=$(( flash - other ))
    local fail=0
    for i in "${!names[@]}"; do
        local n=${names[$i]} f=${files[$i]} s=${sizes[$i]}
        case "$n" in ENV|ENVBAK) continue ;; esac
        [ "$s" = "-" ] && s=$rest
        s=$(( s ))
        local img="$bdir/$f"
        if [ ! -f "$img" ]; then
            echo "[check] 缺少烧录镜像: $f ($n)"
            fail=1
            continue
        fi
        local real=$(stat -c%s "$img")
        if [ "$real" -gt "$s" ]; then
            printf "[check] %s 镜像 %d B 超出分区 %s 容量 %d B\n" "$n" "$real" "$n" "$s"
            fail=1
        else
            printf "[check] %-8s %9d / %9d B\n" "$n" "$real" "$s"
        fi
    done
    if [ $fail -ne 0 ]; then
        echo "ERROR: 镜像与分区表不匹配，停止打包"
        return 1
    fi
    return 0
}

stage_install_libs_for_udisk() {
    # 仅 V3.00 裁剪方案用到：板级 install.exclude 不存在时（如 V1.04，自带
    # prepare_install_pack_and_exclude_list）直接跳过，保证旧版本构建行为不变。
    #
    # 注意：下一行必须换行。曾误写成 `|| return 0    local libsrc=...`，
    # 导致 exclude 存在时 libsrc 从未赋值，freetype/png/multimedia/apps
    # 全被裁出 flash 却进不了 install_pack → 中文缺字、settings 进不去。
    [ -f rootfs/install.exclude ] || return 0

    local libsrc=rootfs/utils/usr/lib
    local platsrc=platform/lib
    local libdst=rootfs/install/lib
    local modsrc=rootfs/utils/usr/modules
    local moddst=rootfs/install/modules
    local appsrc=""
    local appdst=rootfs/install/apps
    local staged=0
    local apps_staged=0
    local name app_id

    mkdir -p "$libdst" "$appdst" "$moddst"
    if [ -d rootfs/utils/usr/apps ]; then
        appsrc=rootfs/utils/usr/apps
    elif [ -d rootfs/rootfs/usr/apps ]; then
        appsrc=rootfs/rootfs/usr/apps
    fi

    while read -r item; do
        case "$item" in
            lib/*)
                name=${item#lib/}
                [ -e "$libdst/$name" ] && continue
                if [ -e "$libsrc/$name" ] || [ -L "$libsrc/$name" ]; then
                    cp -af "$libsrc/$name" "$libdst/" && staged=$((staged + 1))
                elif [ -e "$platsrc/$name" ] || [ -L "$platsrc/$name" ]; then
                    cp -af "$platsrc/$name" "$libdst/" && staged=$((staged + 1))
                else
                    echo "[package] WARN: exclude lib missing in utils/platform: $name" >&2
                fi
                ;;
            apps/*)
                # setting 留在 usr.sqsh4；其余 app 必须进 SD install/，否则桌面图标
                # 指向 /mnt/install/apps/<id> 时会出现 app entry not found。
                app_id=${item#apps/}
                [ "$app_id" = "setting" ] && continue
                if [ -n "$appsrc" ] && [ -d "$appsrc/$app_id" ]; then
                    rm -rf "$appdst/$app_id"
                    cp -af "$appsrc/$app_id" "$appdst/"
                    apps_staged=$((apps_staged + 1))
                else
                    echo "[package] WARN: exclude app missing under utils: $app_id" >&2
                fi
                ;;
            modules/*)
                name=${item#modules/}
                [ -e "$moddst/$name" ] && continue
                if [ -e "$modsrc/$name" ]; then
                    cp -af "$modsrc/$name" "$moddst/" && staged=$((staged + 1))
                elif [ -e "rootfs/ko/external/normal/$name" ]; then
                    cp -af "rootfs/ko/external/normal/$name" "$moddst/" && staged=$((staged + 1))
                elif [ -e "rootfs.work/rootfs/usr/modules/$name" ]; then
                    cp -af "rootfs.work/rootfs/usr/modules/$name" "$moddst/" && staged=$((staged + 1))
                else
                    echo "[package] WARN: exclude module missing: $name" >&2
                fi
                ;;
        esac
    done < rootfs/install.exclude

    # tips / ak_font：真文件进 install/（SD）；只在 flash 输入树 rootfs/usr 留 0 字节占位。
    # 禁止截断 utils/ 源树——否则下次打包只能抄到空文件，install/ 也会变成 0 字节。
    {
        local tips_src="" f base font_src="" font_name=ak_font_16.bin
        for tips_src in rootfs/utils/usr/tips rootfs/rootfs/usr/tips rootfs/usr/tips; do
            if [ -d "$tips_src" ] && ls "$tips_src"/*.wav >/dev/null 2>&1; then
                # Prefer a tree that still has real wavs.
                if ls "$tips_src"/*.wav >/dev/null 2>&1; then
                    _any_real=0
                    for f in "$tips_src"/*.wav; do
                        [ -f "$f" ] || continue
                        [ "$(wc -c < "$f")" -gt 32 ] || continue
                        _any_real=1
                        break
                    done
                    [ "$_any_real" = 1 ] && break
                fi
            fi
            tips_src=""
        done
        if [ -n "$tips_src" ]; then
            mkdir -p rootfs/install/tips rootfs/usr/tips
            for f in "$tips_src"/*.wav; do
                [ -f "$f" ] || continue
                [ "$(wc -c < "$f")" -gt 32 ] || continue
                cp -af "$f" rootfs/install/tips/
            done
            for f in rootfs/install/tips/*.wav; do
                [ -f "$f" ] || continue
                base=$(basename "$f")
                : > "rootfs/usr/tips/$base"
            done
            echo "[package] staged tips -> install/tips (+ 0-byte placeholders in rootfs/usr/tips)"
        fi
        for font_src in \
            rootfs/utils/usr/gui/font/$font_name \
            rootfs/install/gui/font/$font_name \
            rootfs/usr/gui/font/$font_name
        do
            if [ -f "$font_src" ] && [ "$(wc -c < "$font_src")" -gt 32 ]; then
                break
            fi
            font_src=""
        done
        if [ -n "$font_src" ]; then
            mkdir -p rootfs/install/gui/font rootfs/usr/gui/font
            cp -af "$font_src" "rootfs/install/gui/font/$font_name"
            : > "rootfs/usr/gui/font/$font_name"
            echo "[package] staged gui/font/$font_name -> install/ (+ placeholder in rootfs/usr/gui/font)"
        else
            echo "[package] WARN: $font_name real source missing; install/ may stay empty" >&2
        fi
    }

    # 字库 / FT / png / z / multimedia：flash 常驻（settings 无卡可用），同时拷进
    # install/ 供 U 盘同步与 LD_LIBRARY_PATH 兜底。
    if [ -f rootfs/utils/usr/gui/font/Chinese.ttf ]; then
        mkdir -p rootfs/install/gui/font
        cp -af rootfs/utils/usr/gui/font/Chinese.ttf rootfs/install/gui/font/
    fi
    for name in libfreetype.so libfreetype.so.6 libfreetype.so.6.18.2 \
                libpng.so libpng16.so libz.so libz.so.1 libz.so.1.3.1 \
                libmultimedia.so libstorage.so; do
        [ -e "$libdst/$name" ] || [ -L "$libdst/$name" ] && continue
        if [ -e "$libsrc/$name" ] || [ -L "$libsrc/$name" ]; then
            cp -af "$libsrc/$name" "$libdst/" && staged=$((staged + 1))
        elif [ -e "$platsrc/$name" ] || [ -L "$platsrc/$name" ]; then
            cp -af "$platsrc/$name" "$libdst/" && staged=$((staged + 1))
        fi
    done

    # 防呆：flash 或 install 至少一处有关键库（优先 flash /usr/lib）。
    for name in libfreetype.so libpng.so libmultimedia.so libz.so; do
        if { [ -e "$libsrc/$name" ] || [ -L "$libsrc/$name" ]; }; then
            continue
        fi
        if [ ! -e "$libdst/$name" ] && [ ! -L "$libdst/$name" ]; then
            echo "ERROR: flash/install 均缺少 $name" >&2
            return 1
        fi
    done
    if [ ! -f rootfs/utils/usr/gui/font/Chinese.ttf ] && \
       [ ! -f rootfs/install/gui/font/Chinese.ttf ]; then
        echo "ERROR: flash/install 均缺少 Chinese.ttf" >&2
        return 1
    fi

    echo "[package] staged $staged libs + $apps_staged apps (+font) into install/ for U-disk runtime"
}
# U 盘化裁剪只在 V3.00 快启方案下启用；V1.04 的 install 打包由 SDK 自带
# prepare_install_pack_and_exclude_list 负责，不能被这里改动。
if [[ "$SDK_IS_V300" = "y" ]]; then
    stage_install_libs_for_udisk || exit 1
fi

if [[ "$CONFIG_CELESTIA_FASTSYS" = "y" ]]; then
    # SPL 路径随 SDK 版本不同：V1.04 在 os/ubd/spl，V3.00 uboot 为 out-of-tree（build/ubd/spl）
    spl_bin=""
    for cand in os/ubd/spl/u-boot-spl_spi_boot.bin build/ubd/spl/u-boot-spl_spi_boot.bin ; do
        if test -f "$cand" ; then
            spl_bin=$cand
            break
        fi
    done
    if test -n "$spl_bin" ; then
        cp -f "$spl_bin" image/
    else
        echo "WARN: u-boot-spl_spi_boot.bin not found (checked os/ubd/spl 与 build/ubd/spl)"
    fi
fi

# V3.00 快启：把烧录表需要的其余镜像凑齐（V1.04 无这些产物，自动跳过）
if [[ "$SDK_IS_V300" = "y" && "$CONFIG_SYS_BOOT_MODE" = "FAST" ]]; then
    # 第二阶段 uboot（UBOOT 分区）
    if test -f build/ubd/u-boot.bin ; then
        cp -f build/ubd/u-boot.bin image/u-boot.bin
    else
        echo "WARN: build/ubd/u-boot.bin missing (UBOOT partition)"
    fi
    # 根文件系统镜像（ROOTFS 分区）：V3.00 快启用 romfs（romfs.img，genromfs+lz4），
    # squashfs 的 root.sqsh4 在 V3.00 SPL 下会走 initfs 分支（本布局无 INITFS/RAMFS2）。
    romfs_bin=""
    for cand in rootfs.work/romfs.img image/romfs.img ; do
        if test -f "$cand" ; then
            romfs_bin=$cand
            break
        fi
    done
    if test -n "$romfs_bin" ; then
        cp -f "$romfs_bin" image/romfs.img
        rm -f image/root.sqsh4
    else
        echo "WARN: romfs.img missing (ROOTFS partition)"
    fi
fi

# 添加md5校验信息
cd image
md5sum * > burnfile.md5
cd -

# 安装镜像：install/ 必须整目录替换，否则 cp -rf 合并会留下旧 weather/icon 等文件
if [ -d tools/burntool/install ]; then
    rm -rf tools/burntool/install
    echo "[package] removed stale tools/burntool/install before copy"
fi
cp -rf image/* tools/burntool

# V3.00 快启：nova 版烧录配置 + env 镜像 + ISP 参数 + 板参 dtb 一起放进 burntool，
# 保证一次整包构建即可直接烧录（V1.04 走原有 patch/tools/burntool 文件）。
if [[ "$SDK_IS_V300" = "y" && "$CONFIG_SYS_BOOT_MODE" = "FAST" ]]; then
    nova_bt=configs/burntool/nova
    if test -d "$nova_bt" ; then
        cp -f "$nova_bt"/*.txt "$nova_bt"/*.img tools/burntool/ 2>/dev/null || true
    fi
    # ISPCONF 分区烧录文件名固定为 isp.conf（快启时 fastsys 从该分区取 ISP 参数）
    isp_src=""
    if test -n "$CONFIG_ISP_CONF" ; then
        for cand in "configs/isp/$CONFIG_ISP_CONF" "image/$CONFIG_ISP_CONF" "rootfs/utils/etc/config/$CONFIG_ISP_CONF" ; do
            if test -f "$cand" ; then
                isp_src=$cand
                break
            fi
        done
    fi
    if test -n "$isp_src" ; then
        cp -f "$isp_src" tools/burntool/isp.conf
        echo "[package] ISPCONF partition image: $isp_src -> burntool/isp.conf"
    elif test -f tools/burntool/isp.conf ; then
        echo "WARN: no isp conf source, reuse existing burntool/isp.conf"
    else
        echo "WARN: isp.conf missing (ISPCONF partition), CONFIG_ISP_CONF=$CONFIG_ISP_CONF"
    fi
    # 烧录工具运行依赖（SDK_CPU_DDR2.ini / producer_39xx.bin / DDR 参数 bin / logo）：缺
    # SDK_CPU_DDR2.ini 时 Anyka_USB_Burn_Tool 直接报 "Failed to find SDK_CPU_DDR2.ini"
    for sup in SDK_CPU_DDR2.ini producer_39xx.bin anyka_logo.rgb init_1k_data.bin \
               DDR3_256MB_PHY0_PHY1_900MHZ_U_P.bin DDR3_128MB_PHY1_900MHZ_U_P.bin ; do
        for cand in "configs/burntool/quickstart_ipc/$sup" "configs/burntool/nova/$sup" ; do
            if test -f "$cand" ; then
                cp -f "$cand" "tools/burntool/$sup"
                break
            fi
        done
    done
    if test ! -f tools/burntool/SDK_CPU_DDR2.ini ; then
        echo "ERROR: SDK_CPU_DDR2.ini 未找到，烧录工具会报错退出（检查 configs/burntool/quickstart_ipc/）"
        exit 1
    fi
    echo "[package] burntool runtime files ready: SDK_CPU_DDR2.ini / producer_39xx.bin / DDR bin"
    # burn.ini 里记录工具默认加载的烧录配置，V1.04 遗留指向 action_camera 那份，必须改成 nova
    if test -f tools/burntool/burn.ini ; then
        sed -i 's|^File Name=.*|File Name=config_av200_256MB_nova_fast_sqsh4.txt|' tools/burntool/burn.ini
        echo "[package] burn.ini -> $(grep '^File Name=' tools/burntool/burn.ini)"
    fi
    check_partition_images configs/partition/parts_nova_fast.def tools/burntool || exit 1
fi

# 添加env*文件的md5校验信息
cd tools/burntool
md5sum env* >> burnfile.md5

if test "$CONFIG_CHIP_SERIES" = "AK3918AV200" ; then
  # V1.04 的 env_md5 表写在 V1.04 版 env 镜像里（含 initfs.img）；V3.00 双系统快启的
  # env 由 gen_partition 用 fw_setenv 生成，不带该表，改为只产出 burnfile.md5。
  if test "$CONFIG_SYS_BOOT_MODE" = "FAST" && test "$SDK_IS_V300" != "y" ; then
    image_md5_write
  fi
fi

# 将 burntool（烧录工具+镜像）复制一份到 out 目录，便于直接使用或发布
cd $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR
PLATFORM_DIR=$(pwd)
# OUT_TOP 使用绝对路径，避免相对路径导致复制到错误位置
OUT_TOP=$(cd "$(dirname "$BUILD_SRC_DIR")" && pwd)
mkdir -p "$OUT_TOP/burntool"
if [ -d "$PLATFORM_DIR/tools/burntool" ]; then
    # Same replace semantics for out/burntool/install
    if [ -d "$OUT_TOP/burntool/install" ]; then
        rm -rf "$OUT_TOP/burntool/install"
        echo "[package] removed stale $OUT_TOP/burntool/install before copy"
    fi
    cp -rf "$PLATFORM_DIR/tools/burntool/"* "$OUT_TOP/burntool/"
    echo "Copied burntool to $OUT_TOP/burntool"
    # 防呆：交付目录里的烧录表必须与本次构建产物一致。
    # 曾经出过 out/burntool 里残留旧布局 txt（DTB 0x172000 / root.sqsh4），
    # 烧完后 SPL 按 env 里的新偏移去读，读到擦除态的 0xFFFFFFFF。
    if [[ "$SDK_IS_V300" = "y" && "$CONFIG_SYS_BOOT_MODE" = "FAST" && -f "$OUT_TOP/burntool/config_av200_256MB_nova_fast_sqsh4.txt" ]]; then
        if ! cmp -s "$PLATFORM_DIR/tools/burntool/config_av200_256MB_nova_fast_sqsh4.txt" \
                    "$OUT_TOP/burntool/config_av200_256MB_nova_fast_sqsh4.txt" ; then
            echo "ERROR: out/burntool 烧录表与构建产物不一致（残留旧布局），停止打包"
            exit 1
        fi
        if ! iconv -f UTF-16LE -t UTF-8 "$OUT_TOP/burntool/config_av200_256MB_nova_fast_sqsh4.txt" | grep -q "romfs.img" ; then
            echo "ERROR: out/burntool 烧录表缺 romfs.img（不是 romfs 布局），停止打包"
            exit 1
        fi
        # 防呆：必须是当前 parts_nova_fast.def 布局（ROOTFS=0x3c0000 / APP@0x91a000）。
        # 若残留旧表（ROOTFS=0x400000 / APP@0x95a000），usr.sqsh4 会 OVERFLOW 且与 ENV 错位。
        _bt_utf8=$(iconv -f UTF-16LE -t UTF-8 "$OUT_TOP/burntool/config_av200_256MB_nova_fast_sqsh4.txt")
        echo "$_bt_utf8" | grep -q "romfs.img, ROOTFS, 0x4fa000, 0x3c0000" || {
            echo "ERROR: out/burntool ROOTFS 分区大小不是 0x3c0000（疑似旧烧录表）"
            exit 1
        }
        echo "$_bt_utf8" | grep -q "usr.sqsh4, APP, 0x91a000, 0x6de000" || {
            echo "ERROR: out/burntool APP 不是 0x91a000/0x6de000（疑似旧烧录表）"
            exit 1
        }
        echo "[package] out/burntool 烧录表校验通过（romfs 布局 + 当前分区偏移）"
    fi
else
    echo "Warning: $PLATFORM_DIR/tools/burntool not found, skip copy to out"
fi

# U 盘运行包：把 install/ 整目录导出一份，直接拷到 U 盘根目录（设备侧即 /mnt/install）
if [ -d "$PLATFORM_DIR/rootfs/install" ]; then
    rm -rf "$OUT_TOP/install_pack"
    mkdir -p "$OUT_TOP/install_pack"
    cp -af "$PLATFORM_DIR/rootfs/install/." "$OUT_TOP/install_pack/"
    echo "Copied install pack to $OUT_TOP/install_pack (sync to U-disk root)"
    # 同时放进 burntool 目录，烧录/发布时与镜像一起交付
    rm -rf "$PLATFORM_DIR/tools/burntool/install"
    mkdir -p "$PLATFORM_DIR/tools/burntool/install"
    cp -af "$PLATFORM_DIR/rootfs/install/." "$PLATFORM_DIR/tools/burntool/install/"
    cp -af "$PLATFORM_DIR/rootfs/install/." "$OUT_TOP/burntool/install/" 2>/dev/null || {
        mkdir -p "$OUT_TOP/burntool/install"
        cp -af "$PLATFORM_DIR/rootfs/install/." "$OUT_TOP/burntool/install/"
    }
    echo "Copied install pack to burntool/install"
fi

cd ${ROOT:-$OUT_TOP/..}