#!/bin/bash

# 定义全局开关变量（true/false）
RTC_SAMPLE_TEST=false

pwd_dir=$(dirname $0)
source "$pwd_dir/lib/config_loader.sh"
load_product_config "${CFG_FILE:-$pwd_dir/../config.mk}" || { echo "cannot found config, aborting ... "; exit 1; }

# 导出 BOOT/GLASS 形态开关: 空/未export 时, create_squashfs/create_jffs2fs 等子脚本
# (./xxx.sh 新进程) 看不到 CONFIG_SYS_GLASS_MODE, 导致玻璃剥离守卫静默失效。
export CONFIG_SYS_GLASS_MODE CONFIG_SYS_BOOT_MODE
export CONFIG_ROOTFS_DIR

get_config_info()
{
	FLASH_TYPE=$CONFIG_FLASH_TYPE
	SCREEN_TYPE=$SCREEN_TYPE
	WIFI_TYPE=$CONFIG_WIFI_TYPE
	CHIP_SERIES=$CONFIG_CHIP_SERIES
	SYS_BOOT_MODE=$CONFIG_SYS_BOOT_MODE
    WIFI_5G_MODE=$CONFIG_WIFI_5G_MODE
    WIFI_MIN_TXPOWER_MODE=$CONFIG_WIFI_MIN_TXPOWER_MODE
    rootfs_src_dir=$CONFIG_TOP_DIR/rootfs
    if [ "$CHIP_SERIES" = "AK3918AV200" ]; then
        rootfs_dir=$CONFIG_TOP_DIR/rootfs.work
    else
        rootfs_dir=$CONFIG_TOP_DIR/rootfs
    fi
    # wifi ko 清单: process_wifi_driver 按 WIFI_TYPE 精选时生成, 打包层按此收货
    wifi_ko_list=$rootfs_dir/.wifi_ko.list
    driver_install_dir=$CONFIG_TOP_DIR/os/driver
    image_install_dir=$CONFIG_IMAGE_OUTPUT_DIR
    sample_install_dir=$rootfs_dir/samples
    
  if [ $CHIP_SERIES = "AK3918AV200" ];then
  	if [ "$SYS_BOOT_MODE" = "FAST" ];then
      	driver_ko_dir=$CONFIG_TOP_DIR/os/driver/external/fast
  	else
		driver_ko_dir=$CONFIG_TOP_DIR/os/driver/external/normal
  	fi     
  else
  	driver_ko_dir=$CONFIG_TOP_DIR/os/driver/external/
  fi

    echo "FLASH_TYPE=$FLASH_TYPE, WIFI_TYPE=$WIFI_TYPE, CHIP_SERIES=$CHIP_SERIES"
}

# AV200 rootfs/ is the complete release input.  Rebuild from a staging copy so
# one product cannot delete scripts/models needed by another product.
prepare_rootfs_work()
{
	if [ "$CHIP_SERIES" != "AK3918AV200" ]; then
		return 0
	fi

	rm -rf "$rootfs_dir"
	mkdir -p "$rootfs_dir"
	cp -a "$rootfs_src_dir/." "$rootfs_dir/"

	# OTA packaging extracts the product version.  Copy it into the staging
	# rootfs/etc because create_ramfs.sh packages that tree into ramfs.
	if [ "$CHIP_SERIES" = "AK3918AV200" ]; then
		if [ ! -f "$rootfs_src_dir/utils/etc/Version" ]; then
			echo "ERROR: AV200 Version file missing: $rootfs_src_dir/utils/etc/Version" >&2
			return 1
		fi
		mkdir -p "$rootfs_dir/etc"
		cp -f "$rootfs_src_dir/utils/etc/Version" "$rootfs_dir/etc/Version"
	fi

	CONFIG_ROOTFS_DIR="$rootfs_dir"
	export CONFIG_ROOTFS_DIR

	# rootfs/ 是多产品共享的完整交付输入。这里只清理 staging 副本：
	# ai_glass 应用和其专属运行配置只允许进入 glass 形态，避免
	# workspace 复用时残留在 quickstart_ipc / 常电 IPC 的 usr.jffs2。
	if [ "$CONFIG_SYS_GLASS_MODE" != "y" ]; then
		local config_dir="$rootfs_dir/utils/etc/config"
		# umtprd 是 IPC/quickstart 的 usr.sqsh4 输入，不能删；
		# create_squashfs.sh 自己会在 glass 模式下剔除它。
		rm -f "$rootfs_dir/ai_glass_demo"
		rm -f "$config_dir/app_main_config.ini" \
			"$config_dir/debug_app.ini" \
			"$config_dir/mtp.conf" \
			"$config_dir/mtp.sh" \
			"$config_dir/format_sdnand_dual_fs.sh" \
			"$config_dir/camera.ini" \
			"$config_dir"/camera_*.ini \
			"$config_dir/eis_config.ini" \
			"$config_dir"/eis_*.ini
	fi
}

resolve_rootfs_product_form()
{
	if [ "$CONFIG_SYS_GLASS_MODE" = "y" ]; then
		echo "ai_glass"
	elif [ "$SYS_BOOT_MODE" = "FAST" ]; then
		echo "quickstart_ipc"
	else
		echo "ipc"
	fi
}

# 产品专属文件(源码树 rootfs/products/<form>/)按当前形态 merge 回 staging 的
# scripts/utils 等共享目录, 使 process_*/create_* 按 config 分支引用的相对路径保持不变。
# 必须在 extract_fs 之后(否则被 tar.gz 解压覆盖)、install_scripts 之前。
overlay_product_files()
{
	local form

	[ "$CHIP_SERIES" = "AK3918AV200" ] || return 0
	form=$(resolve_rootfs_product_form)
	[ -d "products/$form" ] || {
		echo "ERROR: AV200 product overlay missing: products/$form" >&2
		return 1
	}
	cp -a "products/$form/." "./"
	# products/ 是形态源材料, merge 后即从 staging 丢弃, 避免被 create_* 误打包进镜像
	rm -rf "./products"
	echo ">>> applied product overlay: products/$form"
}

# Profiles are deny lists applied only to rootfs.work.  New customer files stay
# included unless explicitly listed here.
apply_rootfs_profile()
{
	local form
	local target_root="$rootfs_dir/rootfs"
	local source_profile_dir="$CONFIG_TOP_DIR/../chips/$CHIP_SERIES/configs/rootfs_profile"
	local profile_dir="$CONFIG_TOP_DIR/configs/rootfs_profile"
	local profile
	local pattern

	[ "$CHIP_SERIES" = "AK3918AV200" ] || return 0
	[ -d "$target_root" ] || {
		echo "ERROR: AV200 staging rootfs missing: $target_root" >&2
		return 1
	}
	if [ -d "$source_profile_dir" ]; then
		profile_dir="$source_profile_dir"
	fi
	[ -d "$profile_dir" ] || {
		echo "ERROR: AV200 rootfs profile directory missing: $profile_dir" >&2
		return 1
	}

	form=$(resolve_rootfs_product_form)
	for profile in common.remove "$form.remove"; do
		[ -f "$profile_dir/$profile" ] || {
			echo "ERROR: AV200 rootfs profile missing: $profile_dir/$profile" >&2
			return 1
		}

		while IFS= read -r pattern || [ -n "$pattern" ]; do
			pattern=${pattern%$'\r'}
			pattern=${pattern#"${pattern%%[![:space:]]*}"}
			pattern=${pattern%"${pattern##*[![:space:]]}"}
			case "$pattern" in
				''|'#'*) continue ;;
				/*|*..*|-*)
					echo "ERROR: unsafe rootfs profile pattern '$pattern' in $profile" >&2
					return 1
					;;
			esac
			# AV200 的实际 staging rootfs 是 rootfs.work/rootfs；profile 路径
			# 按 staging rootfs 内部相对路径书写。
			rm -rf -- "$target_root/$pattern"
		done < "$profile_dir/$profile"
	done

	echo ">>> applied rootfs profile: $form"
}

extract_fs()
{
    # 解压缩根文件系统
#    if [ -d "resource" ]; then
#        echo "delete the resource folder !"
#        rm "resource" -rf
#    fi


    if 	test $CHIP_SERIES = "AK3918AV200" ; then
        if [ -d "resource" ]; then
            echo "delete the resource folder !"
            rm "resource" -rf
        fi
        rm -rf rootfs.tar.gz 
        if test "$CONFIG_CROSS_COMPILE" = "riscv64-anyka-linux-musl-" ; then
            echo "musl rootfs!"
            tar zxvf rootfs_av200_musl.tar.gz  -C $rootfs_dir
            ln -s busybox_av200_musl.tar.gz rootfs.tar.gz
        elif test "$CONFIG_CROSS_COMPILE" = "riscv64-anyka-linux-gnu-"; then
            echo "glibc rootfs!"
            tar zxvf rootfs_av200_glibc.tar.gz -C $rootfs_dir
            ln -s busybox_av200_glibc.tar.gz rootfs.tar.gz
        else
            echo "The toochain $CONFIG_CROSS_COMPILE did not match the file system!"
            exit 1
        fi
    else
        echo "extract basic resource"
 #       tar zxvf resouce.tar.gz -C $rootfs_dir
    fi

    ./extract.sh
}

cp_wifi_ko()
{
    # 拷入 rootfs/usr/modules 并记录到 .wifi_ko.list(打包层按清单收货,
    # 新增 WIFI_TYPE 无需改打包脚本)。本类型依赖哪些 ko 就在此声明哪些:
    # 驱动包配套版/内核版 cfg80211 等均可, 内核树源用 modules/*/ 通配保芯片兼容。
    # $1: ko 源路径; $2: 可选落盘文件名(重命名场景, 如 atbm6162 的 5G ko)
    if [ -n "$2" ]; then
        cp -rf "$1" "rootfs/usr/modules/$2"
        basename "$2" >> "$wifi_ko_list"
    else
        cp -rf "$1" rootfs/usr/modules/
        basename "$1" >> "$wifi_ko_list"
    fi
}

process_wifi_driver()
{
    rm -f "$wifi_ko_list"
    rm -rf rootfs/usr/modules/rtl*
    rm -rf rootfs/usr/modules/atbm*
    rm -rf rootfs/usr/modules/ssv*
    rm -rf rootfs/usr/modules/cfg*
    rm -rf rootfs/usr/modules/ATBM*
    # mini_defconfig 内核 CONFIG_FB=m, ak_lcd.ko 依赖 fb core, 常电 ipc 形态须拷入;
    # ai_glass(GLASS=y)/quickstart_ipc(FAST) 不用, 不拷
    if [ "$CONFIG_SYS_GLASS_MODE" != "y" ] && [ "$CONFIG_SYS_BOOT_MODE" != "FAST" ]; then
        cp -f rootfs/lib/modules/*/kernel/drivers/video/fbdev/core/fb.ko rootfs/usr/modules/
    fi
    rm -fr rootfs/usr/modules/aic*.ko

    # 根据选择的WIFI类型，清理掉无用的驱动
    if test $WIFI_TYPE = "NO_WIFI" ; then
		true
    elif test $WIFI_TYPE = "rtl8188ftv" ; then
      if 	test $CHIP_SERIES = "AK3918AV200" ; then
        cp_wifi_ko $driver_ko_dir/rtl8188fu.ko
      else
        cp_wifi_ko $driver_ko_dir/rtl8188ftv.ko
      fi
    elif test $WIFI_TYPE = "rtl8189ftv" ; then
        cp_wifi_ko $driver_ko_dir/rtl8189ftv.ko
    elif test $WIFI_TYPE = "atbm6031" ; then
		cp_wifi_ko $driver_ko_dir/atbm6031.ko
  elif test $WIFI_TYPE = "atbm6032" ; then
		cp_wifi_ko $driver_ko_dir/atbm6032.ko
  elif test $WIFI_TYPE = "atbm6012b" ; then
		cp_wifi_ko $driver_ko_dir/atbm6032.ko
  elif test $WIFI_TYPE = "atbm6132" ; then
    cp_wifi_ko $driver_ko_dir/atbm6132_wifi_usb.ko
	elif test $WIFI_TYPE = "atbm6031x" ; then
		cp_wifi_ko $driver_ko_dir/atbm6031x.ko
    elif test $WIFI_TYPE = "atbm6132c" ; then
            cp_wifi_ko $driver_ko_dir/atbm6132c_sdio_wifi.ko
            cp_wifi_ko $driver_ko_dir/cfg80211.ko
	elif test $WIFI_TYPE = "atbm6012bx" ; then
		cp_wifi_ko $driver_ko_dir/atbm6012bx.ko
	elif test $WIFI_TYPE = "atbm6062u" ; then
		cp_wifi_ko $driver_ko_dir/ATBM606x_wifi_usb.ko
		cp_wifi_ko $driver_ko_dir/cfg80211.ko
	elif test $WIFI_TYPE = "atbm6062s" ; then
		cp_wifi_ko $driver_ko_dir/ATBM606x_wifi_sdio.ko
		cp_wifi_ko $driver_ko_dir/cfg80211.ko
    elif test $WIFI_TYPE = "atbm6162" ; then
        if [ "$WIFI_5G_MODE" = "n" ]; then
            cp_wifi_ko $driver_ko_dir/ATBM6162_wifi_sdio.ko ATBM6162_wifi_sdio.ko
        else
            cp_wifi_ko $driver_ko_dir/ATBM6162_5g_wifi_sdio.ko ATBM6162_wifi_sdio.ko
        fi
        cp_wifi_ko $driver_ko_dir/cfg80211.ko
    elif test $WIFI_TYPE = "ssv6x5x" ; then
        cp_wifi_ko $driver_ko_dir/ssv6x5x.ko
    elif test $WIFI_TYPE = "aic8800" ; then
        cp_wifi_ko $driver_ko_dir/aic8800_netdrv.ko
    elif test $WIFI_TYPE = "aic8800d40l" ; then
        cp_wifi_ko $driver_ko_dir/aic8800_bsp.ko
        cp_wifi_ko $driver_ko_dir/aic8800_fdrv.ko

        mkdir -p rootfs/usr/lib/firmware
        cp -rf $driver_install_dir/external/firmware/aic8800D80/fmacfw_8800d80_u02.bin \
              $driver_install_dir/external/firmware/aic8800D80/fw_adid_8800d80_u02.bin \
              $driver_install_dir/external/firmware/aic8800D80/fw_patch_8800d80_u02.bin \
              $driver_install_dir/external/firmware/aic8800D80/fw_patch_8800d80_u02_ext0.bin \
              $driver_install_dir/external/firmware/aic8800D80/fw_patch_table_8800d80_u02.bin \
              $driver_install_dir/external/firmware/aic8800D80/aic_userconfig_8800d80.txt \
              rootfs/usr/lib/firmware/
    elif test $WIFI_TYPE = "aic8800dl" ; then
        cp_wifi_ko $driver_ko_dir/aic8800_bsp.ko
        cp_wifi_ko $driver_ko_dir/aic8800_fdrv.ko
        # userconfig 的功率档先定版再整体落地, 避免"先拷默认档、后覆盖"导致镜像里仍是默认档
        if [ "$WIFI_MIN_TXPOWER_MODE" = "y" ]; then
            cp -f $driver_install_dir/external/firmware/aic8800DC/aic_userconfig_8800dc_0dbm.txt \
                  $driver_install_dir/external/firmware/aic8800DC/aic_userconfig_8800dc.txt
        else
            cp -f $driver_install_dir/external/firmware/aic8800DC/aic_userconfig_8800dc_default.txt \
                  $driver_install_dir/external/firmware/aic8800DC/aic_userconfig_8800dc.txt
        fi
        mkdir -p rootfs/usr/lib/firmware
        cp -rf $driver_install_dir/external/firmware/aic8800DC/* rootfs/usr/lib/firmware/
    fi
}

process_screen_driver()
{
    rm -rf rootfs/usr/modules/ts_*

    if test -z $SCREEN_TYPE ; then
        return
    fi

    if test $SCREEN_TYPE = "NO_SCREEN" ; then
        true
    elif test $SCREEN_TYPE = "RGB" ; then
        cp -rf $driver_ko_dir/ts_icn85xx.ko rootfs/usr/modules/
        true
    elif test $SCREEN_TYPE = "MIPI" ; then
        cp -rf $driver_ko_dir/ts_icn85xx.ko rootfs/usr/modules/
        true
    else
        echo "Screen Type Error, please check!"
        exit 1
    fi
}

# LCD 变体板载 FT5426G 电容触摸, ko 随 rootfs 出货, 免每次开机手动 insmod。
# 消费者是 apps 的 ENABLE_TOUCH_AF 宏(局部AF画框), 两者须同版本部署。
process_touch_driver()
{
    if [[ "${CONFIG_DTB_NAME^^}" == *LCD* || "${CONFIG_KERN_DTB_NAME^^}" == *LCD* ]]; then
        cp -f $driver_ko_dir/ts_ft5426g.ko rootfs/usr/modules/
    fi
}

# 生成 zram swap 配置到 /etc/config（jffs2 可写分区）
# 内核已内建 zram(=y)，无独立 zram.ko；此处仅按产品配置生成参数文件。
process_zram_swap_driver()
{
    if [ "$CONFIG_ZRAM_SWAP" != "y" ]; then
        return 0
    fi

    # 已配置写生效行；未配置写注释行(前缀 #)，与 defconfig 一致。
    local SIZE_LINE="SIZE_MB=$CONFIG_ZRAM_SIZE_MB"
    local LIMIT_LINE="MEM_LIMIT_MB=$CONFIG_ZRAM_MEM_LIMIT_MB"
    local COMP_LINE="COMP=${CONFIG_ZRAM_COMP:-lzo-rle}"
    [ -z "$CONFIG_ZRAM_SIZE_MB" ] && SIZE_LINE="# $SIZE_LINE"
    [ -z "$CONFIG_ZRAM_MEM_LIMIT_MB" ] && LIMIT_LINE="# $LIMIT_LINE"
    [ -z "$CONFIG_ZRAM_COMP" ] && COMP_LINE="# $COMP_LINE"

    mkdir -p rootfs/etc/config
    {
        echo "# zram swap 配置(由 build 按 defconfig 生成；main.sh 以 . 加载本文件)"
        echo ""
        echo "# disksize(MB)：zram 块设备虚拟容量，swap 可用空间上限；默认为MemTotal 大小"
        echo "$SIZE_LINE"
        echo ""
        echo "# mem_limit(MB)：zram 实际占用内存上限(0=不限)；默认为MemTotal 的 1/2"
        echo "$LIMIT_LINE"
        echo ""
        echo "# 压缩算法：写入 /sys/block/zramX/comp_algorithm，可选 lzo-rle(默认)/lz4"
        echo "$COMP_LINE"
    } > rootfs/etc/config/zram_swap.conf
}

process_sensor_driver()
{
    rm -rf rootfs/usr/modules/sensor_*

    #cp -rf ko/external/sensor_*.ko rootfs/usr/modules/
    if test $CHIP_SERIES = "AK37E" ; then
    	cp -rf $driver_install_dir/external/sensor_gc0308.ko rootfs/usr/modules/
    	cp -rf $driver_install_dir/external/sensor_tp9950.ko rootfs/usr/modules/
    elif 	test $CHIP_SERIES = "AK37D" ; then
        cp -rf $driver_install_dir/external/sensor_ar0230.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_pr2000.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_ps5268.ko rootfs/usr/modules/
    elif 	test $CHIP_SERIES = "AK39EV33X" ; then
        cp -rf $driver_install_dir/external/sensor_f22_f23_f28_f35_f37.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_sc3335.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_gc4653.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_gc2063.ko rootfs/usr/modules/
	elif 	test $CHIP_SERIES = "KM01A" ; then
        cp -rf $driver_install_dir/external/sensor_sc431ai.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_sc2337p.ko rootfs/usr/modules/
		cp -rf $driver_install_dir/external/sensor_sc2337x.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_sc3336p.ko rootfs/usr/modules/
		cp -rf $driver_install_dir/external/sensor_sc2336p.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_sc200ai.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_cv2005.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_sc532ai.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_virtual.ko rootfs/usr/modules/
		cp -rf $driver_install_dir/external/sensor_gc20c3.ko rootfs/usr/modules/
		cp -rf $driver_install_dir/external/sensor_gc4023.ko rootfs/usr/modules/
		cp -rf $driver_install_dir/external/sensor_sc231hai.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_gc4053.ko rootfs/usr/modules/
    elif 	test $CHIP_SERIES = "AK3918AV100" ; then
        cp -rf $driver_install_dir/external/sensor_sc3336.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_gc4653.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_gc2063.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_sc2336.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_sc2336x.ko rootfs/usr/modules/
		cp -rf $driver_install_dir/external/sensor_sc1346.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_mis2008.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_sc223a.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_sc401ai.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_gc3003.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_sc5238.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_h63_h63p.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_gc2083.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/ak_tsensor.ko rootfs/usr/modules/
    elif 	test $CHIP_SERIES = "AK3918EV300L" ; then
        cp -rf $driver_install_dir/external/sensor_gc2063.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_gc2083.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_sc2336.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_sc223a.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_sc3336.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_gc3003.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_h63_h63p.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_sc1346.ko rootfs/usr/modules/
        cp -rf $driver_install_dir/external/sensor_mis2006.ko rootfs/usr/modules/
    elif 	test $CHIP_SERIES = "AK3918AV200" ; then
        cp $driver_ko_dir/sensor*.ko rootfs/usr/modules/
    else
    	exit 1
    fi
}

# 安装驱动到文件系统
install_driver()
{
    # 删除文件统中遗留的文件
	if test -d rootfs/usr/modules ; then
        rm -rf rootfs/usr/modules/*
        rm -rf rootfs/lib/modules/*
    else
		mkdir rootfs/usr/modules
	fi

    #拷贝driver ko
    cp -rf $driver_ko_dir/*.ko rootfs/usr/modules

    #拷贝kernel ko
    cp -rf $driver_install_dir/internal/lib rootfs/
    # firmware_class.ko 是 ak_npu 依赖(内核未内建 request_firmware/release_firmware 符号),
    # 由 rcS/main.sh 从 /usr/modules insmod。常电 usr.sqsh4=mksquashfs rootfs/usr, 须在此拷入
    # rootfs/usr/modules, 否则 /dev/npu0 不生成→AK_MPI_NPU_Init err263→AI降噪/SVP 全挂。
    # (快启另由 create_squashfs.sh 单独补 tmpfs_usr/modules, 此处统一后两路均就绪)
    cp -rf rootfs/lib/modules/*/kernel/drivers/base/firmware_loader/firmware_class.ko rootfs/usr/modules/
    rm -rf rootfs/lib/modules/4.4.*/kernel/crypto/
    rm -rf rootfs/lib/modules/4.4.*/kernel/drivers/staging/rtl8188eu
    rm -rf rootfs/lib/modules/4.4.*/kernel/net/wireless/mac80211.ko
    rm -rf rootfs/lib/modules/4.4.*/kernel/net/bridge/*.ko
    rm -rf rootfs/lib/modules/4.4.*/kernel/net/llc/llc.ko
    rm -rf rootfs/lib/modules/4.4.*/kernel/net/802/stp.ko

    process_zram_swap_driver

    process_wifi_driver

    process_screen_driver

    process_touch_driver

    process_sensor_driver
}

# 安装平台中间件的库文件到文件系统
# 裁剪策略(常电 NORMAL): webRtspDemo 已静态链接(-static 解析到 platform/lib 的 .a), 生产启动链
# (静态 app + busybox)不再依赖这些 SDK .so; 但常电 *_sample 调试工具仍动态链接它们, 需保留全部
# sample 的依赖闭包(44 个), 仅剪 5 个完全零引用的(libakAIdenoise/libak_eis/libakg722/libapp_ats/
# libplat_uuid, 非任何 sample/库的依赖)。FAST 端由 create_squashfs.sh 另行全剪。musl 库在 rootfs/lib。
install_platform()
{
    cp -rf $CONFIG_TOP_DIR/platform/lib/*.so rootfs/usr/lib
    # 剪 5 个零引用 SD K .so(常电 sample 全生效, 省约 0.5MB)。需恢复时删掉下方 rm 即可。
    rm -f rootfs/usr/lib/libakAIdenoise.so
    rm -f rootfs/usr/lib/libak_eis.so
    rm -f rootfs/usr/lib/libakg722.so
    rm -f rootfs/usr/lib/libapp_ats.so
    rm -f rootfs/usr/lib/libplat_uuid.so
    # Celestia: force V1.04 MPI (vi/vpss/isp_sdk) from utils overlay for camera A/B
    for f in libplat_vi.so libplat_vpss.so libplat_isp_sdk.so; do
        if [ -f "utils/usr/lib/$f" ]; then
            cp -af "utils/usr/lib/$f" "rootfs/usr/lib/$f"
            echo "[celestia] install_platform: overlay $f from utils/usr/lib (V1.04 MPI)"
        fi
    done
}

process_flash_scripts()
{
    if test $FLASH_TYPE = "NOR" ; then
		cp ./scripts/flash/rc.local.nor rootfs/etc/init.d/rc.local
		cp ./scripts/flash/update.nor.sh rootfs/sbin/update.sh
		cp ./scripts/flash/sd_nand_file_path_init.sh rootfs/sbin/sd_nand_file_path_init.sh

    elif test $FLASH_TYPE = "NAND" ; then
        cp ./scripts/flash/rc.local.nand rootfs/etc/init.d/rc.local
        cp ./scripts/flash/update.nand.sh rootfs/sbin/update.sh
		cp ./scripts/flash/nand_update rootfs/bin/nand_update
		cp ./scripts/flash/sd_nand_file_path_init.sh rootfs/sbin/sd_nand_file_path_init.sh
    elif test $FLASH_TYPE = "MMC" ; then
        echo "update.sh didn't support now!"
        cp ./scripts/flash/rc.local.mmc rootfs/etc/init.d/rc.local
    else
        echo "Flash type error, please check!"
        exit 1
    fi
    
    if test "$CONFIG_SYS_BOOT_MODE" = "FAST" ; then
		if [ $CHIP_SERIES = "AK3918AV200" ]  && [ $CONFIG_SYS_GLASS_MODE = "y" ];then
			# 根据 CONFIG_KERN_DTB_NAME 自动判断 CONFIG_FAST_FS
			if [ "$CONFIG_CHIP_TYPE" == "KM02G2" ] || [ "$CONFIG_CHIP_TYPE" == "KM02G1" ]; then
				cp ./scripts/flash/fast_glass_romfs.rcS rootfs/etc/init.d/rcS
			else
				cp ./scripts/flash/fast_glass.rcS rootfs/etc/init.d/rcS
			fi
		else
			cp ./scripts/flash/quickstart_ipc.rcS rootfs/etc/init.d/rcS
		fi
		if [ $CHIP_SERIES = "AK3918AV200" ] && [ $CONFIG_SYS_GLASS_MODE != "y" ]; then
			# IPC 快启: romfs 驻首帧关键内容, APP(squashfs) 后台挂 /usr 提供 webRtspDemo 和维护工具
			cp ./scripts/flash/rc.local.quickstart_ipc.nor rootfs/etc/init.d/rc.local
		else
			cp ./scripts/flash/rc.local.glass.nor rootfs/etc/init.d/rc.local
		fi
    fi
    cp ./scripts/flash/update_ddr.sh rootfs/sbin/update_ddr.sh
}

process_sensor_scripts()
{
    if [ "$CHIP_SERIES" = "AK3918AV200" ]; then
        local sensor
        local sensor_type_list
        local -a sensor_types
        sensor_type_list=$(echo "$CONFIG_SENSOR_TYPE" | tr -d ' ' | tr ',' ' ')
        read -r -a sensor_types <<< "$sensor_type_list"

        # 多 CIS 自动适配由 CONFIG_SENSOR_TYPE 多型号触发，不提供独立启用开关。
        if [ "${#sensor_types[@]}" -gt 1 ]; then
            cp scripts/sensor/sensor_auto_detect.sh rootfs/usr/sbin/
        fi
        for sensor in $sensor_type_list; do
            cp -rf scripts/sensor/${sensor}*.sh rootfs/usr/sbin/ 2>/dev/null
        done
        return
    fi

    if test "$CONFIG_SYS_BOOT_MODE" = "FAST" ; then
        cp scripts/sensor/*.sh rootfs/usr/sbin/
    else
        cp scripts/sensor/sensor_auto_detect.sh rootfs/usr/sbin/
        sensor_type_list=$(echo "$CONFIG_SENSOR_TYPE" | tr -d ' ' | tr ',' ' ')
        for sensor in $sensor_type_list; do
            cp -rf scripts/sensor/${sensor}*.sh rootfs/usr/sbin/ 2>/dev/null
        done
    fi
}

process_screen_scripts()
{
    if test -z $SCREEN_TYPE ; then
        return
    fi

    if test $SCREEN_TYPE = "NO_SCREEN" ; then
        true
    elif test $SCREEN_TYPE = "RGB" ; then
        sed -i 's/ts_icn86xx/ts_icn85xx/' scripts/screen/screen.sh
        cp scripts/screen/screen.sh rootfs/usr/sbin/
    elif test $SCREEN_TYPE = "MIPI" ; then
        sed -i 's/ts_icn86xx/ts_icn85xx/' scripts/screen/screen.sh
        cp scripts/screen/screen.sh rootfs/usr/sbin/
    else
        echo "Screen Type Error, please check!"
        exit 1
    fi
}

process_lcd_scripts()
{
    cp $driver_ko_dir/ak_lcd.ko rootfs/usr/modules/
    cp scripts/screen/lcd.sh rootfs/usr/sbin/
}

process_wifi_scripts()
{
    if [ "$WIFI_TYPE" != "atbm6162" ]; then
        rm ./wifi/etc/config/*_6162*
        rm ./wifi/etc/config/hostapd_5g.conf
    fi
    # 根据选择的WIFI类型，清理掉无用的驱动
    if test $WIFI_TYPE = "NO_WIFI" ; then
        true
    elif test $WIFI_TYPE = "rtl8188ftv" ; then
        cp scripts/wifi/rtl8188.sh rootfs/usr/sbin/wifi_driver.sh
        cp -rf ./wifi/* rootfs/
        rm rootfs/usr/sbin/atbm_cli_6062
        rm rootfs/usr/sbin/atbm_tool_6062
        rm rootfs/usr/sbin/nimble_linux_6062
        rm rootfs/usr/sbin/atbm_cli_6132
        rm rootfs/usr/sbin/atbm_tool_6132
        rm rootfs/usr/sbin/nimble_linux_6132
        rm rootfs/usr/sbin/atbm_cli_6031x_300w
        rm rootfs/usr/sbin/atbm_tool_6031x_300w
        rm rootfs/usr/sbin/nimble_linux_6031x_300w
        rm rootfs/usr/sbin/custom_msg
        rm rootfs/usr/sbin/fasync_user
    elif test $WIFI_TYPE = "rtl8189ftv" ; then
        cp scripts/wifi/rtl8189.sh rootfs/usr/sbin/wifi_driver.sh
        cp -rf ./wifi/* rootfs/
        rm rootfs/usr/sbin/atbm_cli_6062
        rm rootfs/usr/sbin/atbm_tool_6062
        rm rootfs/usr/sbin/nimble_linux_6062
        rm rootfs/usr/sbin/atbm_cli_6132
        rm rootfs/usr/sbin/atbm_tool_6132
        rm rootfs/usr/sbin/nimble_linux_6132
        rm rootfs/usr/sbin/atbm_cli_6031x_300w
        rm rootfs/usr/sbin/atbm_tool_6031x_300w
        rm rootfs/usr/sbin/nimble_linux_6031x_300w
        rm rootfs/usr/sbin/custom_msg
        rm rootfs/usr/sbin/fasync_user
    elif test $WIFI_TYPE = "atbm6031" ; then
        cp scripts/wifi/atbm6031.sh rootfs/usr/sbin/wifi_driver.sh
        cp -rf ./wifi/* rootfs/
        rm rootfs/usr/sbin/atbm_cli_6062
        rm rootfs/usr/sbin/atbm_tool_6062
        rm rootfs/usr/sbin/nimble_linux_6062
        rm rootfs/usr/sbin/atbm_cli_6132
        rm rootfs/usr/sbin/atbm_tool_6132
        rm rootfs/usr/sbin/nimble_linux_6132
        rm rootfs/usr/sbin/atbm_cli_6031x_300w
        rm rootfs/usr/sbin/atbm_tool_6031x_300w
        rm rootfs/usr/sbin/nimble_linux_6031x_300w
        rm rootfs/usr/sbin/custom_msg
        rm rootfs/usr/sbin/fasync_user
    elif test $WIFI_TYPE = "atbm6032" ; then
        cp scripts/wifi/atbm6032.sh rootfs/usr/sbin/wifi_driver.sh
        cp -rf ./wifi/* rootfs/
        rm rootfs/usr/sbin/atbm_cli_6062
        rm rootfs/usr/sbin/atbm_tool_6062
        rm rootfs/usr/sbin/nimble_linux_6062
        rm rootfs/usr/sbin/atbm_cli_6132
        rm rootfs/usr/sbin/atbm_tool_6132
        rm rootfs/usr/sbin/nimble_linux_6132
        rm rootfs/usr/sbin/atbm_cli_6031x_300w
        rm rootfs/usr/sbin/atbm_tool_6031x_300w
        rm rootfs/usr/sbin/nimble_linux_6031x_300w
        rm rootfs/usr/sbin/custom_msg
        rm rootfs/usr/sbin/fasync_user
    elif test $WIFI_TYPE = "atbm6012b" ; then
        cp scripts/wifi/atbm6032.sh rootfs/usr/sbin/wifi_driver.sh
        cp -rf ./wifi/* rootfs/
        rm rootfs/usr/sbin/atbm_cli_6062
        rm rootfs/usr/sbin/atbm_tool_6062
        rm rootfs/usr/sbin/nimble_linux_6062
        rm rootfs/usr/sbin/atbm_cli_6132
        rm rootfs/usr/sbin/atbm_tool_6132
        rm rootfs/usr/sbin/nimble_linux_6132
        rm rootfs/usr/sbin/atbm_cli_6031x_300w
        rm rootfs/usr/sbin/atbm_tool_6031x_300w
        rm rootfs/usr/sbin/nimble_linux_6031x_300w
        rm rootfs/usr/sbin/custom_msg
        rm rootfs/usr/sbin/fasync_user
    elif test $WIFI_TYPE = "atbm6132" ; then
        cp scripts/wifi/atbm6132.sh rootfs/usr/sbin/wifi_driver.sh
        cp scripts/wifi/wifi_bt_driver_6132.sh rootfs/usr/sbin/
        cp scripts/wifi/connect_ap.sh rootfs/usr/sbin/
        cp -rf ./wifi/* rootfs/
        rm rootfs/usr/sbin/atbm_cli
        rm rootfs/usr/sbin/atbm_tool
        rm rootfs/usr/sbin/nimble_linux
        rm rootfs/usr/sbin/atbm_cli_6062
        rm rootfs/usr/sbin/atbm_tool_6062
        rm rootfs/usr/sbin/nimble_linux_6062
        rm rootfs/usr/sbin/atbm_cli_6031x_300w
        rm rootfs/usr/sbin/atbm_tool_6031x_300w
        rm rootfs/usr/sbin/nimble_linux_6031x_300w
        mv rootfs/usr/sbin/atbm_cli_6132 rootfs/usr/sbin/atbm_cli
        mv rootfs/usr/sbin/atbm_tool_6132 rootfs/usr/sbin/atbm_tool
        mv rootfs/usr/sbin/nimble_linux_6132 rootfs/usr/sbin/nimble_linux
        rm rootfs/usr/sbin/custom_msg
        rm rootfs/usr/sbin/fasync_user
    elif test $WIFI_TYPE = "atbm6031x" ; then
        cp scripts/wifi/atbm6031x.sh rootfs/usr/sbin/wifi_driver.sh
        cp scripts/wifi/wifi_bt_driver_6031x.sh rootfs/usr/sbin/
        cp scripts/wifi/connect_ap.sh rootfs/usr/sbin/
        cp -rf ./wifi/* rootfs/
        rm rootfs/usr/sbin/atbm_cli_6062
        rm rootfs/usr/sbin/atbm_tool_6062
        rm rootfs/usr/sbin/nimble_linux_6062
        rm rootfs/usr/sbin/atbm_cli_6132
        rm rootfs/usr/sbin/atbm_tool_6132
        rm rootfs/usr/sbin/nimble_linux_6132
        rm rootfs/usr/sbin/custom_msg
        rm rootfs/usr/sbin/fasync_user
        if 	test $CONFIG_CHIP_TYPE = "AK3918EV300W" ; then
            echo "chip type is AK3918EV300W!"
            rm rootfs/usr/sbin/atbm_cli
            rm rootfs/usr/sbin/atbm_tool
            rm rootfs/usr/sbin/nimble_linux
            mv rootfs/usr/sbin/atbm_cli_6031x_300w rootfs/usr/sbin/atbm_cli
            mv rootfs/usr/sbin/atbm_tool_6031x_300w rootfs/usr/sbin/atbm_tool
            mv rootfs/usr/sbin/nimble_linux_6031x_300w rootfs/usr/sbin/nimble_linux
        else
        	  echo "chip type is not AK3918EV300W!"
            rm rootfs/usr/sbin/atbm_cli_6031x_300w
            rm rootfs/usr/sbin/atbm_tool_6031x_300w
            rm rootfs/usr/sbin/nimble_linux_6031x_300w
        fi
    elif test $WIFI_TYPE = "atbm6012bx" ; then
        cp scripts/wifi/atbm6012bx.sh rootfs/usr/sbin/wifi_driver.sh
        cp scripts/wifi/wifi_bt_driver_6012bx.sh rootfs/usr/sbin/
        cp scripts/wifi/connect_ap.sh rootfs/usr/sbin/
        cp -rf ./wifi/* rootfs/
        rm rootfs/usr/sbin/atbm_cli_6062
        rm rootfs/usr/sbin/atbm_tool_6062
        rm rootfs/usr/sbin/nimble_linux_6062
        rm rootfs/usr/sbin/atbm_cli_6132
        rm rootfs/usr/sbin/atbm_tool_6132
        rm rootfs/usr/sbin/nimble_linux_6132
        rm rootfs/usr/sbin/atbm_cli_6031x_300w
        rm rootfs/usr/sbin/atbm_tool_6031x_300w
        rm rootfs/usr/sbin/nimble_linux_6031x_300w
        rm rootfs/usr/sbin/custom_msg
        rm rootfs/usr/sbin/fasync_user
    elif test $WIFI_TYPE = "atbm6062u" ; then
        cp scripts/wifi/atbm6062u.sh rootfs/usr/sbin/wifi_driver.sh
        cp scripts/wifi/wifi_bt_driver_6062u.sh rootfs/usr/sbin/
        cp scripts/wifi/connect_ap.sh rootfs/usr/sbin/
        cp -rf ./wifi/* rootfs/
        rm rootfs/usr/sbin/atbm_cli
        rm rootfs/usr/sbin/atbm_tool
        rm rootfs/usr/sbin/nimble_linux
        rm rootfs/usr/sbin/atbm_cli_6132
        rm rootfs/usr/sbin/atbm_tool_6132
        rm rootfs/usr/sbin/nimble_linux_6132
        rm rootfs/usr/sbin/atbm_cli_6031x_300w
        rm rootfs/usr/sbin/atbm_tool_6031x_300w
        rm rootfs/usr/sbin/nimble_linux_6031x_300w
        mv rootfs/usr/sbin/atbm_cli_6062 rootfs/usr/sbin/atbm_cli
        mv rootfs/usr/sbin/atbm_tool_6062 rootfs/usr/sbin/atbm_tool
        mv rootfs/usr/sbin/nimble_linux_6062 rootfs/usr/sbin/nimble_linux
        rm rootfs/usr/sbin/custom_msg
        rm rootfs/usr/sbin/fasync_user
    elif test $WIFI_TYPE = "atbm6062s" ; then
        cp scripts/wifi/atbm6062s.sh rootfs/usr/sbin/wifi_driver.sh
        cp scripts/wifi/wifi_bt_driver_6062s.sh rootfs/usr/sbin/
        cp scripts/wifi/connect_ap.sh rootfs/usr/sbin/
        cp -rf ./wifi/* rootfs/
        rm rootfs/usr/sbin/atbm_cli
        rm rootfs/usr/sbin/atbm_tool
        rm rootfs/usr/sbin/nimble_linux
        rm rootfs/usr/sbin/atbm_cli_6132
        rm rootfs/usr/sbin/atbm_tool_6132
        rm rootfs/usr/sbin/nimble_linux_6132
        rm rootfs/usr/sbin/atbm_cli_6031x_300w
        rm rootfs/usr/sbin/atbm_tool_6031x_300w
        rm rootfs/usr/sbin/nimble_linux_6031x_300w
        mv rootfs/usr/sbin/atbm_cli_6062 rootfs/usr/sbin/atbm_cli
        mv rootfs/usr/sbin/atbm_tool_6062 rootfs/usr/sbin/atbm_tool
        mv rootfs/usr/sbin/nimble_linux_6062 rootfs/usr/sbin/nimble_linux
        rm rootfs/usr/sbin/custom_msg
        rm rootfs/usr/sbin/fasync_user
    elif test $WIFI_TYPE = "atbm6162" ; then
        cp scripts/wifi/atbm6162.sh rootfs/usr/sbin/wifi_driver.sh
        cp -rf ./wifi/* rootfs/
        rm rootfs/usr/sbin/atbm_cli_6062
        rm rootfs/usr/sbin/atbm_tool_6062
        rm rootfs/usr/sbin/nimble_linux_6062
        rm rootfs/usr/sbin/atbm_cli_6132
        rm rootfs/usr/sbin/atbm_tool_6132
        rm rootfs/usr/sbin/nimble_linux_6132
        rm rootfs/usr/sbin/atbm_cli_6031x_300w
        rm rootfs/usr/sbin/atbm_tool_6031x_300w
        rm rootfs/usr/sbin/nimble_linux_6031x_300w
        rm rootfs/usr/sbin/custom_msg
        rm rootfs/usr/sbin/fasync_user
        rm rootfs/usr/sbin/nimble_linux
        rm rootfs/usr/sbin/atbm_cli
        rm rootfs/usr/sbin/atbm_tool
        if [ "$WIFI_5G_MODE" = "n" ]; then
            #关闭5g
            cp -rf $driver_ko_dir/ATBM6162_wifi_sdio.ko rootfs/usr/modules/ATBM6162_wifi_sdio.ko
            rm rootfs/etc/config/hostapd_5g.conf
            rm rootfs/etc/config/wpa_p2p_group_5g.conf
            cp -rf rootfs/etc/config/wpa_p2p_group.conf rootfs/etc/config/wpa_p2p_group_bak.conf
        else
            cp -rf $driver_ko_dir/ATBM6162_5g_wifi_sdio.ko rootfs/usr/modules/ATBM6162_wifi_sdio.ko
            rm rootfs/etc/config/hostapd.conf
            rm rootfs/etc/config/wpa_p2p_group.conf
            cp -rf rootfs/etc/config/wpa_p2p_group_5g.conf rootfs/etc/config/wpa_p2p_group_bak.conf
            mv rootfs/etc/config/wpa_p2p_group_5g.conf rootfs/etc/config/wpa_p2p_group.conf
            mv rootfs/etc/config/hostapd_5g.conf rootfs/etc/config/hostapd.conf
        fi

        if [ "$WIFI_MIN_TXPOWER_MODE" = "y" ]; then
            #发射功率最低
            rm rootfs/etc/config/set_rate_power_6162.txt
            rm rootfs/etc/config/set_rate_power_6162_5g.txt
            mv rootfs/etc/config/set_rate_power_min_6162.txt rootfs/etc/config/set_rate_power.txt
            mv rootfs/etc/config/set_rate_power_min_6162_5g.txt rootfs/etc/config/set_rate_power_5g.txt
        else
            rm rootfs/etc/config/set_rate_power_min_6162.txt
            rm rootfs/etc/config/set_rate_power_min_6162_5g.txt
            mv rootfs/etc/config/set_rate_power_6162.txt rootfs/etc/config/set_rate_power.txt
            mv rootfs/etc/config/set_rate_power_6162_5g.txt rootfs/etc/config/set_rate_power_5g.txt
        fi
    elif test $WIFI_TYPE = "ssv6x5x" ; then
        cp scripts/wifi/ssv6x5x.sh rootfs/usr/sbin/wifi_driver.sh
        cp -rf ./wifi/* rootfs/
        rm rootfs/usr/sbin/atbm_cli_6062
        rm rootfs/usr/sbin/atbm_tool_6062
        rm rootfs/usr/sbin/nimble_linux_6062
        rm rootfs/usr/sbin/atbm_cli_6132
        rm rootfs/usr/sbin/atbm_tool_6132
        rm rootfs/usr/sbin/nimble_linux_6132
        rm rootfs/usr/sbin/atbm_cli_6031x_300w
        rm rootfs/usr/sbin/atbm_tool_6031x_300w
        rm rootfs/usr/sbin/nimble_linux_6031x_300w
        rm rootfs/usr/sbin/custom_msg
        rm rootfs/usr/sbin/fasync_user
    elif test $WIFI_TYPE = "aic8800" ; then
        cp scripts/wifi/aic8800.sh rootfs/usr/sbin/wifi_driver.sh
        cp -rf ./wifi/* rootfs/
        rm rootfs/usr/sbin/atbm_cli_6062
        rm rootfs/usr/sbin/atbm_tool_6062
        rm rootfs/usr/sbin/nimble_linux_6062
        rm rootfs/usr/sbin/atbm_cli_6132
        rm rootfs/usr/sbin/atbm_tool_6132
        rm rootfs/usr/sbin/nimble_linux_6132
        rm rootfs/usr/sbin/atbm_cli_6031x_300w
        rm rootfs/usr/sbin/atbm_tool_6031x_300w
        rm rootfs/usr/sbin/nimble_linux_6031x_300w
    elif test $WIFI_TYPE = "aic8800d40l" || test $WIFI_TYPE = "aic8800dl" ; then

        echo "$WIFI_TYPE: ko/firmware only, no wifi_driver.sh (manual insmod)"
        cp -rf ./wifi/* rootfs/
        rm rootfs/usr/sbin/atbm_cli
        rm rootfs/usr/sbin/nimble_linux
        rm rootfs/usr/sbin/atbm_cli_6062
        rm rootfs/usr/sbin/atbm_tool_6062
        rm rootfs/usr/sbin/nimble_linux_6062
        rm rootfs/usr/sbin/atbm_cli_6132
        rm rootfs/usr/sbin/atbm_tool_6132
        rm rootfs/usr/sbin/nimble_linux_6132
        rm rootfs/usr/sbin/atbm_cli_6031x_300w
        rm rootfs/usr/sbin/atbm_tool_6031x_300w
        rm rootfs/usr/sbin/nimble_linux_6031x_300w
    elif test $WIFI_TYPE = "atbm6132c" ; then
        cp scripts/wifi/atbm6132c.sh rootfs/usr/sbin/wifi_driver.sh
        cp scripts/wifi/connect_ap.sh rootfs/usr/sbin/
        cp -rf ./wifi/* rootfs/
        rm rootfs/usr/sbin/atbm_cli
        rm rootfs/usr/sbin/atbm_tool
        rm rootfs/usr/sbin/nimble_linux
        rm rootfs/usr/sbin/atbm_cli_6062
        rm rootfs/usr/sbin/atbm_tool_6062
        rm rootfs/usr/sbin/nimble_linux_6062
        rm rootfs/usr/sbin/atbm_cli_6031x_300w
        rm rootfs/usr/sbin/atbm_tool_6031x_300w
        rm rootfs/usr/sbin/nimble_linux_6031x_300w
        mv rootfs/usr/sbin/atbm_cli_6132 rootfs/usr/sbin/atbm_cli
        mv rootfs/usr/sbin/atbm_tool_6132 rootfs/usr/sbin/atbm_tool
        mv rootfs/usr/sbin/nimble_linux_6132 rootfs/usr/sbin/nimble_linux
        rm rootfs/usr/sbin/custom_msg
        rm rootfs/usr/sbin/fasync_user
    else
        echo "Wifi Type Error, please check!"
        exit 1
    fi

    if test $CHIP_SERIES = "KM01A" ; then
        if test "$CONFIG_FAST_MODE" = "no_fast"; then
            rm rootfs/etc/config/wpa_p2p*.conf
            rm rootfs/etc/config/udhcpd_ap.conf
            rm rootfs/etc/config/udhcpd_p2p.conf
        else
            rm rootfs/etc/config/wpa*.conf
            rm rootfs/etc/config/hostapd.conf
            rm rootfs/etc/config/udhcpd_ap.conf
            rm rootfs/etc/config/udhcpd_p2p.conf
        fi
    fi
    
    rm -rf rootfs/usr/sbin/wpa3
    if [ -z "$CONFIG_SYS_GLASS_MODE" ] || [ "$CONFIG_SYS_GLASS_MODE" != "y" ] ; then 
        rm -rf rootfs/usr/sbin/p2p_wpa_cli
        rm -rf rootfs/usr/sbin/p2p_wpa_supplicant
        rm -rf rootfs/usr/sbin/dnsmasq
    fi
}

process_fs_scripts()
{
    cp -rf scripts/fs/* rootfs/usr/sbin/
}

process_other_scripts()
{
    cp -rf scripts/others/* rootfs/usr/sbin/
    if [ -z "$CONFIG_SYS_GLASS_MODE" ] || [ "$CONFIG_SYS_GLASS_MODE" != "y" ] ; then 
        rm -f rootfs/usr/sbin/glass_main.sh
    fi
}

process_utils()
{
	UTILS_SUPPORT=1

    if test $UTILS_SUPPORT -eq 1 ; then
        if [ "$CHIP_SERIES" = "AK3918AV200" ]; then
            if [ -z "$CONFIG_ISP_CONF" ]; then
                echo "ERROR: AV200 CONFIG_ISP_CONF is empty" >&2
                return 1
            fi
            # SDK rootfs 是完整交付输入，切换产品/传感器后必须只保留当前 ISP 配置；
            # 多 CIS 的 initfs/fast 专属配置由 create_initfs.sh 从 configs/isp 单独选择。
            # 仅快启与常电: ISP conf 在 utils/etc/config (可写 jffs2, CA20000001682);
            # AI 眼镜不改: conf 仍在 utils/etc (旧路径), 走 ISPCONF 分区。
            if [ "$CONFIG_SYS_GLASS_MODE" = "y" ]; then
                if [ ! -f "utils/etc/$CONFIG_ISP_CONF" ]; then
                    echo "ERROR: current AV200 ISP config missing: utils/etc/$CONFIG_ISP_CONF" >&2
                    return 1
                fi
                find utils/etc -maxdepth 1 -type f -name 'isp_*.conf' \
                    ! -name "$CONFIG_ISP_CONF" -delete 2>/dev/null
            else
                if [ ! -f "utils/etc/config/$CONFIG_ISP_CONF" ]; then
                    echo "ERROR: current AV200 ISP config missing: utils/etc/config/$CONFIG_ISP_CONF" >&2
                    return 1
                fi
                find utils/etc/config -maxdepth 1 -type f -name 'isp_*.conf' \
                    ! -name "$CONFIG_ISP_CONF" -delete 2>/dev/null
                find utils/etc -maxdepth 1 -type f -name 'isp_*.conf' \
                    ! -name "$CONFIG_ISP_CONF" -delete 2>/dev/null
                rm -f rootfs/etc/isp_*.conf
            fi
        fi
        # Re-apply project overlays on every package (same as V1.04). Without this,
        # bare `build.sh -p` keeps stale out/.../rootfs/utils from the last -k copy.
        if [ -n "${PROJECT_PATCH_UTILS:-}" ] && [ -d "$PROJECT_PATCH_UTILS" ]; then
            cp -rf "$PROJECT_PATCH_UTILS"/* utils/
            echo "copy PROJECT_PATCH_UTILS (project patch) to utils"
            # Keep create_squashfs.sh in sync (tips placeholders etc.); not under utils/.
            if [ -f "$PROJECT_PATCH_UTILS/../create_squashfs.sh" ]; then
                cp -f "$PROJECT_PATCH_UTILS/../create_squashfs.sh" ./create_squashfs.sh
                echo "copy PROJECT_PATCH create_squashfs.sh"
            fi
        fi
        if [ -n "${PROJECT_PATCH_FASTSYS_UTILS:-}" ] && [ -d "$PROJECT_PATCH_FASTSYS_UTILS" ]; then
            cp -rf "$PROJECT_PATCH_FASTSYS_UTILS"/* utils/
            echo "copy PROJECT_PATCH_FASTSYS_UTILS (project patch_fastsys) to utils"
        fi
        find utils -name '*.sh' -exec sed -i 's/\r$//' {} + 2>/dev/null || true
        find utils -name '*.sh' -exec chmod +x {} + 2>/dev/null || true

        cp -rf utils/* rootfs/
        # / is read-only romfs. create_romfs.sh will recreate this as
        # config/resolv.conf (CONFIG jffs2); keep the same link here so intermediate
        # trees match. udhcpc_wlan.sh / wifi_driver seed /etc/config/resolv.conf.
        # Wrong target (/tmp) + RO root → weather curl res=6 (Couldn't resolve host).
        rm -f rootfs/etc/resolv.conf
        ln -snf config/resolv.conf rootfs/etc/resolv.conf
        if [ "$CONFIG_SYS_GLASS_MODE" = "y" ]; then
            # 眼镜: ISP conf 只经 /fast/isp_<sensor>_subfiles.conf 走 ISPCONF 分区
            # (sensor_auto_detect.sh), /etc/isp_* 无消费者; cp utils/* 已把
            # utils/etc 下唯一保留的 CONFIG_ISP_CONF 带入 rootfs/etc, 此处剔除,
            # 防止 create_romfs.sh:453 cp -af rootfs/etc/isp_* 再送进 romfs (318KB 冗余)
            rm -f rootfs/etc/isp_*.conf
        fi
        if 	test $CHIP_SERIES = "AK3918AV100" || test $CHIP_SERIES = "KM01A"; then
		
			#快启需要保留模型文件
			if test "$CONFIG_FAST_MODE" = "no_fast"; then
				rm rootfs/usr/sbin/model_0x0A000000_V1.1.01.bin
			fi
			
			if test "$CONFIG_FAST_MODE" = "fast" || test "$CONFIG_FAST_MODE" = "fast_aov" || test "$CONFIG_FAST_MODE" = "fast_uvc"; then
				rm rootfs/usr/sbin/mobilenetv1_crydet*
			fi
			
			if test $CHIP_SERIES = "KM01A" && test "$CONFIG_FAST_MODE" = "no_fast"; then
				rm rootfs/etc/isp_sc2336*.conf
				rm rootfs/etc/isp_sc431*.conf
				rm rootfs/etc/isp_cv2005*.conf
				rm rootfs/etc/isp_cv4006*.conf
				rm rootfs/etc/isp_sc4336*.conf
				rm rootfs/etc/isp_sc200ai*.conf
				rm rootfs/etc/isp_sc231hai*.conf
				rm rootfs/etc/isp_sc501ai*.conf
				rm rootfs/etc/isp_sc532ai*.conf
				rm rootfs/etc/isp_sc3336_mipi*.conf
				#rm rootfs/etc/isp_sc2337p_mipi_2lane_km01a.conf
				#rm rootfs/etc/isp_sc2337p_mipi_2lane_km01a_triple.conf
			fi
			
			rm rootfs/etc/config/ssv6x5x-wifi.cfg
			rm rootfs/usr/sbin/dt320_param.bin
			rm rootfs/usr/sbin/dt480_param.bin
			rm rootfs/usr/sbin/dt640_param.bin
			rm rootfs/usr/sbin/fr224_param.bin
			rm rootfs/usr/sbin/fas224_param.bin
			rm rootfs/usr/sbin/model_0x0A000002_V1.1.02.bin
			rm rootfs/usr/sbin/model_0x0A00000D_V1.0.00.bin
			rm rootfs/usr/sbin/crydet*.bin
			rm rootfs/usr/sbin/model_0x0A00000A_V1.0.01.bin
			rm rootfs/usr/sbin/model_0x0A00000B_V1.0.00.bin
			rm rootfs/usr/sbin/model_0x0A00000C_V1.0.0.bin
			rm rootfs/usr/sbin/model_0x0A00000C_V1.0.00.bin
			rm rootfs/usr/sbin/model_0x0A000009_V1.0.00.bin
			rm rootfs/usr/sbin/model_0x0A000000_V1.1.01.bin
			rm rootfs/usr/sbin/model_0x0A000008_V2.0.00.bin
			rm rootfs/usr/sbin/model_0x0A000023_V1.00.00.bin
			rm rootfs/usr/sbin/model_0x0A000023_V1.00.01.bin
			rm rootfs/usr/sbin/model_aicrydet_V1.00.02.bin
			  
        elif 	test $CHIP_SERIES = "AK3918AV200" ; then        
			rm rootfs/usr/sbin/yolov5n_*640*
			rm rootfs/usr/sbin/yolov5c_*480*
			rm rootfs/usr/sbin/ak_ddr_param
			rm rootfs/usr/sbin/model*
			rm rootfs/usr/sbin/upperbody640_opt
			# AI 降噪模型: 眼镜/常电 IPC 保留; 快启 IPC 不再打包(webRtspDemo 有缺失守卫)。
			# utils/ 是跨产品共享输入; 只裁剪 staging rootfs, 不删除 utils 源。
			if [ "$CONFIG_SYS_GLASS_MODE" = "y" ] || [ "$SYS_BOOT_MODE" != "FAST" ]; then
				cp -rf utils/usr/sbin/model_aidenoise_V1.00.03 rootfs/usr/sbin
			fi
			# 眼镜形态: ISP 调参配置已在 romfs/fast(/fast/isp_<sensor>_subfiles.conf,
			# sensor_auto_detect.sh 运行时读取), 无需再占 CONFIG 分区可写 jffs2。
			# 快启/常电(无 /fast)才需要 isp 进 utils/etc/config(CA20000001682)。
			# 防止 318KB 的 subfiles 撑爆 CONFIG 分区(仅 0x20000=128K)。
			if [ "$CONFIG_SYS_GLASS_MODE" = "y" ]; then
				rm -f rootfs/etc/config/isp_*.conf
				rm -f utils/etc/config/isp_*.conf
			fi
		fi
    fi
}

#安装samples
install_samples()
{
    if [ -d $sample_install_dir ];then
        cp -rf $sample_install_dir/* rootfs/usr/bin
    fi

    # Samples are development tools.  Keep them only for debug builds; FAST IPC
    # still needs the static ak_fast_sample for its ramfs/romfs payload.
    if [ "$CHIP_SERIES" = "AK3918AV200" ] && [ "$CONFIG_DEBUG_MODE" != "1" ]; then
        # 常电(NORMAL)IPC: 保留全部 platform sample 供开发/客户参考, 仅剔除
        # 快启专用静态 ak_fast_sample; 快启/眼镜维持原状, release 不装载 sample。
        if [ "$SYS_BOOT_MODE" = "NORMAL" ]; then
            rm -f rootfs/usr/bin/ak_fast_sample
        else
            find rootfs/usr/bin -maxdepth 1 -type f -name '*_sample' \
                ! -name 'ak_fast_sample' -delete
            if [ "$SYS_BOOT_MODE" != "FAST" ] || [ "$CONFIG_SYS_GLASS_MODE" = "y" ]; then
                rm -f rootfs/usr/bin/ak_fast_sample
            fi
        fi
    fi

    # 双目拼接样例的默认参数与二进制同源: samples 步骤产出的 ak_stitch_sample
    # 装进 usr/bin 后, 参数落到可写 /etc/config, 现场直接
    # ak_stitch_sample -f /etc/config/dual_stitch_par.json 即可运行。
    # 快启/眼镜不需要该样例, 由 configs/rootfs_profile/<form>.remove 统一剔除
    # 二进制与参数; 编译步骤按 STITCH/SCA 统一编, 不按形态跳编。
    local stitch_json="$CONFIG_TOP_DIR/platform/sample/stitch/dual_stitch_par.json"
    if [ -f rootfs/usr/bin/ak_stitch_sample ]; then
        if [ -f "$stitch_json" ]; then
            mkdir -p rootfs/etc/config
            cp -f "$stitch_json" rootfs/etc/config/dual_stitch_par.json
            echo ">>> install dual_stitch_par.json (etc/config)"
        else
            echo "WARN: ak_stitch_sample 已打包但缺少 $stitch_json, /etc/config 下没有默认参数" >&2
        fi
    fi
}

# 安装应用程序(webrtsp)到 rootfs
# - 二进制 webRtspDemo -> rootfs/usr/bin/ (进 usr.sqsh4 APP 分区 -> /usr, 只读)
# - parameter.json -> rootfs/etc/config/ (进 usr.jffs2 CONFIG 分区 -> /etc/config, 可写)
# - OSD 字库不打包; 用户放 T 卡根目录, 运行时路径为 /mnt/ak_font_16.bin
# - 配置以 json 为唯一源; ini 仅调试用, 由 app_param/param_convert.py 互转
install_apps()
{
	# CORE_VOL_CONTROL=y: 将动态调压程序、脚本放入文件系统 所有形态(ipc/quickstart/glass)通用。
	if [ "$CONFIG_CORE_VOL_CONTROL" = "y" ]; then
		local vol_dir=""
		# 双路径兼容(与下方 webrtsp 同序): 源码树(CONFIG_TOP_DIR=workbench/workspace/)
		# 优先, 避免 release 残留的 workspace/apps/core_vol_controller 盖过本次编译结果;
		# 客户侧 SDK(CONFIG_TOP_DIR=SDK 根)走 apps/core_vol_controller(随 SDK 包交付);
		# apps/test/core_vol_controller 仅作旧 demo.tar.gz 布局的兼容回退。
		if [ -d "$CONFIG_TOP_DIR/../../apps/test/core_vol_controller" ]; then
			vol_dir=$CONFIG_TOP_DIR/../../apps/test/core_vol_controller
		elif [ -d "$CONFIG_TOP_DIR/apps/core_vol_controller" ]; then
			vol_dir=$CONFIG_TOP_DIR/apps/core_vol_controller
		elif [ -d "$CONFIG_TOP_DIR/apps/test/core_vol_controller" ]; then
			vol_dir=$CONFIG_TOP_DIR/apps/test/core_vol_controller
		fi
		if [ -f "$vol_dir/core_vol_ctrl" ]; then
			mkdir -p rootfs/usr/sbin
			cp -f "$vol_dir/core_vol_ctrl" rootfs/usr/sbin/
			touch rootfs/etc/enable_core_vol_flag
			echo ">>> install core_vol_ctrl (usr/sbin) + tsensor scripts"
		else
			# core_vol_ctrl 随 SDK 包交付(apps/core_vol_controller), 缺失时仍须能出镜像,
			# 这里降级为告警并清掉启用标记(否则会留下指向不存在程序的 flag)。
			echo ">>> WARN: CONFIG_CORE_VOL_CONTROL=y but core_vol_ctrl not found; 跳过动态调压装载" >&2
			echo ">>>       检查 SDK/apps/core_vol_controller/core_vol_ctrl 是否存在(应随 SDK 包交付)" >&2
			rm -f rootfs/etc/enable_core_vol_flag
		fi
	else
		# 开关关闭: 剔除产品 overlay 带入的功能文件(脚本+INI), 不进文件系统;
		# 并清理 y 切 n 时残留在 staging 的启用标记
		rm -f rootfs/usr/sbin/core_vol_init.sh rootfs/usr/sbin/tsensor_temp_show.sh
		rm -f rootfs/etc/config/core_vol_controller.ini
		rm -f rootfs/etc/enable_core_vol_flag
	fi

	# 眼镜模式: 眼镜跑 romfs 的 /etc/ai_glass_demo, 不装 IPC 的 webRtspDemo(usr/bin +
	# etc/config 的 parameter.json)。否则 2.71MB 二进制进 rootfs/usr/bin, 被打进
	# 1280KB 的 APP 分区(usr.sqsh4)直接溢出。
	if [ "$CONFIG_SYS_GLASS_MODE" = "y" ]; then
		echo ">>> skip webRtspDemo install (glass mode)"
		return 0
	fi
	# 双路径兼容: 源码树(CONFIG_TOP_DIR=workbench/workspace/) vs SDK(CONFIG_TOP_DIR=SDK 根)
	local ipc_dir=""
	if [ -d "$CONFIG_TOP_DIR/../../apps/webrtsp" ]; then
		ipc_dir=$CONFIG_TOP_DIR/../../apps/webrtsp
	elif [ -d "$CONFIG_TOP_DIR/apps/webrtsp" ]; then
		ipc_dir=$CONFIG_TOP_DIR/apps/webrtsp
	fi
	local ipc_bin=$ipc_dir/build/webRtspDemo
	if [ -f "$ipc_bin" ]; then
		mkdir -p rootfs/usr/bin rootfs/usr/sbin rootfs/etc/config
		cp -f "$ipc_bin" rootfs/usr/bin/
		# 统一多目 parameter.json -> CONFIG 分区(/etc/config, jffs2 可写)
		# 优先从 chips configs/app_param (经 prepare_rootfs 暂存于 utils/),
		# 回退 apps/webrtsp/json (旧路径兼容)。app_param/ 还含等价 parameter.ini
		# 和 param_convert.py 互转工具, 方便用 INI 编辑后转回 JSON 再编译。
		local param_src=""
		if [ -f "utils/etc/config/parameter.json" ]; then
			param_src="utils/etc/config/parameter.json"
		elif [ -f "$ipc_dir/json/parameter.json" ]; then
			param_src="$ipc_dir/json/parameter.json"
		fi
		if [ -n "$param_src" ]; then
			cp -f "$param_src" rootfs/etc/config/
			echo ">>> install parameter.json from: $param_src"
		else
			echo ">>> WARN: parameter.json not found"
		fi
		# OSD 字库改由用户放 T 卡根目录, 不进 APP/CONFIG 分区。
		rm -f rootfs/usr/sbin/ak_font_16.bin
		echo ">>> OSD font: expect /mnt/ak_font_16.bin on TF card"
		# 浏览器 OTA 页面: 运行期按 <exe>/web/ota.html 查找, 只打包入口页
		# (web/legacy 是历史 UI, 1.9MB, 不随 APP 分区下发)。
		if [ -f "$ipc_dir/web/ota.html" ]; then
			mkdir -p rootfs/usr/bin/web
			cp -f "$ipc_dir/web/ota.html" rootfs/usr/bin/web/
			echo ">>> install webrtsp web ota page (usr/bin/web/ota.html)"
		fi
		# ota_flasher: web OTA 触发烧写的执行体, 随 webRtspDemo 一起装, 烧录基线
		# 自带 /usr/bin/ota_flasher 后, NFS 开发跑 app 也能命中 rootfs 内的 flasher。
		# FAST 链由 create_romfs/create_squashfs 各自拷入(romfs/usr/bin 与 APP), 此处
		# 只补常电 NORMAL(usr.sqsh4=mksquashfs rootfs/usr)。
		local flasher_src=""
		if [ -f "$CONFIG_TOP_DIR/tools/ota_flasher/ota_flasher" ]; then
			flasher_src="$CONFIG_TOP_DIR/tools/ota_flasher/ota_flasher"
		elif [ -f "$CONFIG_TOP_DIR/../chips/$CHIP_SERIES/tools/ota_flasher/ota_flasher" ]; then
			flasher_src="$CONFIG_TOP_DIR/../chips/$CHIP_SERIES/tools/ota_flasher/ota_flasher"
		fi
		if [ -n "$flasher_src" ]; then
			cp -f "$flasher_src" rootfs/usr/bin/
			echo ">>> install ota_flasher (usr/bin)"
		else
			echo ">>> WARN: ota_flasher not found (web OTA fallback to app-same-dir)"
		fi
		echo ">>> install webRtspDemo (usr/bin + etc/config)"
	else
		echo ">>> skip webRtspDemo install (not built yet)"
	fi
}

# Phase 2 USB burn: install fw_setenv/fw_printenv (built by build_uboot.sh)
# and the reboot-to-burn-mode.sh entry script. fw_env.config is NOT baked in
# at build time -- the ENV mtd number/size vary with each product's partition
# layout, so the device-side script regenerates /etc/config/fw_env.config
# from /proc/mtd at runtime.
install_uboot_envtools()
{
	local src_dir=$CONFIG_IMAGE_OUTPUT_DIR/envtools
	if [ ! -f "$src_dir/fw_printenv" ]; then
		echo ">>> skip envtools install (run 'build_uboot.sh spl' first)"
		return 0
	fi

	mkdir -p rootfs/usr/sbin
	cp -f "$src_dir/fw_printenv" rootfs/usr/sbin/fw_printenv
	chmod +x rootfs/usr/sbin/fw_printenv
	# 与 fw_printenv 同一二进制按 argv[0] 区分读写; 相对软链接, 同目录有效
	ln -sf fw_printenv rootfs/usr/sbin/fw_setenv

	# 运行态入口: 解析 /proc/mtd 生成 /etc/config/fw_env.config + /var/lock,
	# fw_setenv burn_mode 1 后重启进 scsi_upgrade
	# 源码工程树脚本在 chips/<series>/tools/burntool; SDK 包(release_sdk.sh)将其
	# 随 usb_burn_cli.exe 交付到 tools/burntool, 故两处都探测, SDK 侧无 ../chips 目录
	local burntool_dir
	for burntool_dir in $CONFIG_TOP_DIR/../chips/$CHIP_SERIES/tools/burntool \
			$CONFIG_TOP_DIR/tools/burntool; do
		if [ -f "$burntool_dir/reboot-to-burn-mode.sh" ]; then
			break
		fi
	done
	if [ -f "$burntool_dir/reboot-to-burn-mode.sh" ]; then
		cp -f "$burntool_dir/reboot-to-burn-mode.sh" rootfs/usr/sbin/
		chmod +x rootfs/usr/sbin/reboot-to-burn-mode.sh
		echo ">>> installed envtools + reboot-to-burn-mode.sh"
	else
		echo ">>> installed envtools (no reboot-to-burn-mode.sh in $burntool_dir)"
	fi
}

# 诊断/性能工具(chips/<series>/tools/benchmark/): 只读内存等现场排查脚本, 装到
# /usr/sbin 随 usr.sqsh4 进 APP 分区(快启模式由 create_squashfs 的 *.sh 恢复循环带入)。
# 源码工程树在 chips/<series>/tools/benchmark; SDK 包(release_sdk.sh)交付到
# tools/benchmark, SDK 侧无 ../chips 目录, 故两处都探测(同 install_uboot_envtools)。
install_benchmark_tools()
{
	local src_dir
	local tool

	for src_dir in $CONFIG_TOP_DIR/../chips/$CHIP_SERIES/tools/benchmark \
			$CONFIG_TOP_DIR/tools/benchmark; do
		[ -d "$src_dir" ] && break
	done
	if [ ! -d "$src_dir" ]; then
		echo ">>> skip benchmark tools (no tools/benchmark)"
		return 0
	fi

	mkdir -p rootfs/usr/sbin
	for tool in "$src_dir"/*.sh; do
		[ -f "$tool" ] || continue
		cp -f "$tool" rootfs/usr/sbin/
		chmod +x "rootfs/usr/sbin/${tool##*/}"
	done
	echo ">>> installed benchmark tools from $src_dir"
}

# 安装各类脚本
install_scripts()
{
    process_flash_scripts
    
    process_lcd_scripts

    process_screen_scripts

    process_sensor_scripts

    process_wifi_scripts

    process_fs_scripts

    process_other_scripts

    process_utils || return 1
}

make_isp_cfg_cpio()
{
	#制作单目ispcfg.cpio
	if test "$CONFIG_FAST_SENSOR_NUM" = "1"; then
		mkdir isp_cfg
		
		if test $CONFIG_SENSOR_NAME = "sc2336"; then
			cp -rf $rootfs_dir/utils/etc/isp_sc2336_mipi_2lane_km01a.conf ./isp_cfg
		elif test $CONFIG_SENSOR_NAME = "sc2336p"; then
			cp -rf $rootfs_dir/utils/etc/isp_sc2336p_mipi_2lane_km01a.conf ./isp_cfg
		elif test $CONFIG_SENSOR_NAME = "sc2337p"; then
			cp -rf $rootfs_dir/utils/etc/isp_sc2337p_mipi_2lane_km01a.conf ./isp_cfg
		elif test $CONFIG_SENSOR_NAME = "gc2053"; then
			cp -rf $rootfs_dir/utils/etc/isp_gc2053_mipi_2lane_km01a.conf ./isp_cfg
		elif test $CONFIG_SENSOR_NAME = "gc4653"; then
			cp -rf $rootfs_dir/utils/etc/isp_gc4653_mipi_2lane_km01a.conf ./isp_cfg
		elif test $CONFIG_SENSOR_NAME = "sc200ai"; then
			cp -rf $rootfs_dir/utils/etc/isp_sc200ai_mipi_2lane_km01a.conf ./isp_cfg
		elif test $CONFIG_SENSOR_NAME = "cv2005"; then
			cp -rf $rootfs_dir/utils/etc/isp_cv2005_mipi_2lane_km01a.conf ./isp_cfg
		elif test $CONFIG_SENSOR_NAME = "sc431hai"; then
			cp -rf $rootfs_dir/utils/etc/isp_sc431hai_mipi_2lane_km01a.conf ./isp_cfg
		elif test $CONFIG_SENSOR_NAME = "gc20c3"; then
			cp -rf $rootfs_dir/utils/etc/isp_gc20c3_mipi_2lane_km01a.conf ./isp_cfg
		elif test $CONFIG_SENSOR_NAME = "sc532ai"; then
			cp -rf $rootfs_dir/utils/etc/isp_sc532ai_mipi_2lane_km01a.conf ./isp_cfg
		elif test $CONFIG_SENSOR_NAME = "sc231hai"; then
			cp -rf $rootfs_dir/utils/etc/isp_sc231hai_mipi_2lane_km01a.conf ./isp_cfg
		fi

		#构建ispcfg.cpio.lz4压缩文件
		cd isp_cfg
		find . | cpio -o -H newc > ../ispcfg.cpio
		cd ../
		lz4c -l -c0 -f ispcfg.cpio ispcfg.cpio.lz4
	elif test "$CONFIG_FAST_SENSOR_NUM" = "2"; then
	#制作双目ispcfg_dual.cpio
		mkdir ispcfg_dual
		
		if test $CONFIG_SENSOR_NAME = "sc2336"; then
			cp -rf $rootfs_dir/utils/etc/isp_sc2336_mipi_2lane_km01a_dual.conf ./ispcfg_dual
		elif test $CONFIG_SENSOR_NAME = "gc2053"; then
			cp -rf $rootfs_dir/utils/etc/isp_gc2053_mipi_2lane_km01a_dual.conf ./ispcfg_dual
		elif test $CONFIG_SENSOR_NAME = "gc4653"; then
			cp -rf $rootfs_dir/utils/etc/isp_gc4653_mipi_2lane_km01a_dual.conf ./ispcfg_dual
		elif test $CONFIG_SENSOR_NAME = "sc2337p"; then
			cp -rf $rootfs_dir/utils/etc/isp_sc2337p_mipi_2lane_km01a_dual.conf ./ispcfg_dual
		elif test $CONFIG_SENSOR_NAME = "sc2336p"; then
			cp -rf $rootfs_dir/utils/etc/isp_sc2336p_mipi_2lane_km01a_dual.conf ./ispcfg_dual
		fi
		
		#构建ispcfg_dual.cpio.lz4压缩文件
		cd ispcfg_dual
		find . | cpio -o -H newc > ../ispcfg_dual.cpio
		cd ../
		lz4c -l -c0 -f ispcfg_dual.cpio ispcfg_dual.cpio.lz4
	elif test "$CONFIG_FAST_SENSOR_NUM" = "3"; then
	#制作双目ispcfg_triple.cpio
		mkdir ispcfg_triple
		
		if test $CONFIG_SENSOR_NAME = "sc2336"; then
			cp -rf $rootfs_dir/utils/etc/isp_sc2336_mipi_2lane_km01a_dual.conf ./ispcfg_triple
		elif test $CONFIG_SENSOR_NAME = "gc2053"; then
			cp -rf $rootfs_dir/utils/etc/isp_gc2053_mipi_2lane_km01a_dual.conf ./ispcfg_triple
		elif test $CONFIG_SENSOR_NAME = "gc4653"; then
			cp -rf $rootfs_dir/utils/etc/isp_gc4653_mipi_2lane_km01a_dual.conf ./ispcfg_triple
		elif test $CONFIG_SENSOR_NAME = "sc2337p"; then
			cp -rf $rootfs_dir/utils/etc/isp_sc2337p_mipi_2lane_km01a_three.conf ./ispcfg_triple
		elif test $CONFIG_SENSOR_NAME = "sc2336p"; then
			cp -rf $rootfs_dir/utils/etc/isp_sc2336p_mipi_2lane_km01a_three.conf ./ispcfg_triple
		fi
		
		#构建ispcfg_triple.cpio.lz4压缩文件
		cd ispcfg_triple
		find . | cpio -o -H newc > ../ispcfg_triple.cpio
		cd ../
		lz4c -l -c0 -f ispcfg_triple.cpio ispcfg_triple.cpio.lz4
	elif test "$CONFIG_FAST_SENSOR_NUM" = "4"; then
	#制作双目ispcfg_quad.cpio
		mkdir ispcfg_quad
		
		if test $CONFIG_SENSOR_NAME = "gc20c3"; then
			cp -rf $rootfs_dir/utils/etc/isp_gc20c3_mipi_2lane_km01a_quad.conf ./ispcfg_quad
		elif test $CONFIG_SENSOR_NAME = "sc2337x"; then
			cp -rf $rootfs_dir/utils/etc/isp_sc2337x_mipi_2lane_km01a_quad.conf ./ispcfg_quad
		fi
		
		#构建ispcfg_quad.cpio.lz4压缩文件
		cd ispcfg_quad
		find . | cpio -o -H newc > ../ispcfg_quad.cpio
		cd ../
		lz4c -l -c0 -f ispcfg_quad.cpio ispcfg_quad.cpio.lz4
	fi
	
}

prepare_initfs()
{
	#拷贝initfs的必要文件
	echo "prepare initfs "
	rm -rf initfs/lib/*
	
	cp -rf $driver_install_dir/external/ak_i2c.ko initfs/lib/
	cp -rf $driver_install_dir/external/ak_ion.ko initfs/lib/
	cp -rf $driver_install_dir/external/ak_vi.ko initfs/lib/
	cp -rf $driver_install_dir/external/ak_vicap.ko initfs/lib/
	cp -rf $driver_install_dir/external/ak_isp.ko initfs/lib/
	cp -rf $driver_install_dir/external/ak_pp.ko initfs/lib/
	cp -rf $driver_install_dir/external/ak_saradc.ko initfs/lib/
	cp -rf $driver_install_dir/external/ak_ircut.ko initfs/lib/
	cp -rf $driver_install_dir/external/ak_npu.ko initfs/lib/
	cp -rf $driver_install_dir/external/ak_venc_adapter.ko initfs/lib/
	cp -rf $driver_install_dir/external/ak_venc_bridge.ko initfs/lib/
	cp -rf $driver_install_dir/external/ak_quick_start.ko initfs/lib/
	
	if test $CONFIG_FAST_SENSOR_NUM = "1"; then
		if test $CONFIG_SENSOR_NAME = "sc2336"; then
			cp -rf $driver_install_dir/external/sensor_sc2336.ko initfs/lib/
		elif test $CONFIG_SENSOR_NAME = "sc2336p"; then
			cp -rf $driver_install_dir/external/sensor_sc2336p.ko initfs/lib/
		elif test $CONFIG_SENSOR_NAME = "sc2337p"; then
			cp -rf $driver_install_dir/external/sensor_sc2337p.ko initfs/lib/
		elif test $CONFIG_SENSOR_NAME = "gc2053"; then
			cp -rf $driver_install_dir/external/sensor_gc2053.ko initfs/lib/
		elif test $CONFIG_SENSOR_NAME = "gc4653"; then
			cp -rf $driver_install_dir/external/sensor_gc4653.ko initfs/lib/
		elif test $CONFIG_SENSOR_NAME = "sc200ai"; then
			cp -rf $driver_install_dir/external/sensor_sc200ai.ko initfs/lib/
		elif test $CONFIG_SENSOR_NAME = "cv2005"; then
			cp -rf $driver_install_dir/external/sensor_cv2005.ko initfs/lib/
		elif test $CONFIG_SENSOR_NAME = "sc431hai"; then
			cp -rf $driver_install_dir/external/sensor_sc431ai.ko initfs/lib/
		elif test $CONFIG_SENSOR_NAME = "gc20c3"; then
			cp -rf $driver_install_dir/external/sensor_gc20c3.ko initfs/lib/
		elif test $CONFIG_SENSOR_NAME = "sc532ai"; then
			cp -rf $driver_install_dir/external/sensor_sc532ai.ko initfs/lib/
		elif test $CONFIG_SENSOR_NAME = "sc231hai"; then
			cp -rf $driver_install_dir/external/sensor_sc231hai.ko initfs/lib/
		fi
	elif test $CONFIG_FAST_SENSOR_NUM = "2"; then
		if test $CONFIG_SENSOR_NAME = "sc2336"; then
			cp -rf $driver_install_dir/external/sensor_sc2336.ko initfs/lib/
		elif test $CONFIG_SENSOR_NAME = "sc2336p"; then
			cp -rf $driver_install_dir/external/sensor_sc2336p.ko initfs/lib/
		elif test $CONFIG_SENSOR_NAME = "sc2337p"; then
			cp -rf $driver_install_dir/external/sensor_sc2337p.ko initfs/lib/
		elif test $CONFIG_SENSOR_NAME = "gc2053"; then
			cp -rf $driver_install_dir/external/sensor_gc2053.ko initfs/lib/
		elif test $CONFIG_SENSOR_NAME = "gc4653"; then
			cp -rf $driver_install_dir/external/sensor_gc4653.ko initfs/lib/
		fi
	elif test $CONFIG_FAST_SENSOR_NUM = "3"; then
		if test $CONFIG_SENSOR_NAME = "sc2336"; then
			cp -rf $driver_install_dir/external/sensor_sc2336.ko initfs/lib/
		elif test $CONFIG_SENSOR_NAME = "sc2336p"; then
			cp -rf $driver_install_dir/external/sensor_sc2336p.ko initfs/lib/
		elif test $CONFIG_SENSOR_NAME = "sc2337p"; then
			cp -rf $driver_install_dir/external/sensor_sc2337p.ko initfs/lib/
		elif test $CONFIG_SENSOR_NAME = "gc2053"; then
			cp -rf $driver_install_dir/external/sensor_gc2053.ko initfs/lib/
		fi
	elif test $CONFIG_FAST_SENSOR_NUM = "4"; then
		if test $CONFIG_SENSOR_NAME = "sc2337x"; then
			cp -rf $driver_install_dir/external/sensor_sc2337x.ko initfs/lib/
		elif test $CONFIG_SENSOR_NAME = "gc20c3"; then
			cp -rf $driver_install_dir/external/sensor_gc20c3.ko initfs/lib/
		fi
	fi
}

prepare_ramfs4()
{
	echo "prepare  ramfs4"
	#拷贝第二阶段应用程序到rootfs/bin
	#cp -rf ak_fast_main rootfs/bin/
}

prepare_config()
{
	echo "prepare  config"
	#制作ispcfg.cpio
	make_isp_cfg_cpio
	
}

prepare_image()
{
    extract_fs
    overlay_product_files || return 1
    install_platform

    install_driver

    install_scripts || return 1

    install_samples

    install_apps

    apply_rootfs_profile || exit 1
	
	# Phase 2 USB burn: install fw_setenv/fw_printenv + reboot-to-burn-mode.sh
	install_uboot_envtools

	# chips/<series>/tools/benchmark 现场排查脚本(如 mem-stats.sh)
	install_benchmark_tools

	#安装快启需要的一些文件
	if test "$CONFIG_FAST_MODE" = "fast" || test "$CONFIG_FAST_MODE" = "fast_aov" || test "$CONFIG_FAST_MODE" = "fast_uvc"; then
		#准备initfs所需文件
		prepare_initfs   
		
		#准备ramfs4所需文件
		prepare_ramfs4
		
		#准备/etc/config所需文件
		prepare_config
	fi
	
}

make_ramfs4()
{
	#删除已有的ramfs4
	rm -rf ramfs4.cpio ramfs4.cpio.lz4 ramfs
	
	mkdir -p ramfs
	cp -af rootfs/* ramfs
	
	#删除ramfs里不必要的文件 
	rm -rf ramfs/usr/lib/*
	
	
	rm -rf ramfs/usr/sbin/model*
	rm -rf ramfs/usr/sbin/host*
	rm -rf ramfs/usr/sbin/ubi*
	rm -rf ramfs/usr/modules/fb*.ko 
	rm -rf ramfs/usr/modules/sensor*.ko
	rm -rf ramfs/usr/sbin/wpa_supplicant ramfs/usr/sbin/wpa_cli ramfs/usr/sbin/iw*
	rm -rf ramfs/usr/modules/ak_venc_adapter.ko ramfs/usr/modules/ak_venc_bridge.ko ramfs/usr/modules/rtl8188ftv.ko
	rm -rf ramfs/usr/bin/*sample
	rm -rf ramfs/etc/config/*
	rm -rf ramfs/etc/isp*
	rm -rf ramfs/data ramfs/dev ramfs/lib ramfs/mnt ramfs/proc ramfs/sys ramfs/tmp ramfs/var

	rm -rf ramfs/usr/modules/*.ko 

	cp rootfs/usr/sbin/model_0x0A000000_V1.1.01.bin ramfs/usr/sbin/
 
    if [ "$RTC_SAMPLE_TEST" = "false" ]; then
        cp rootfs/usr/bin/ak_fast_aov_sample ramfs/usr/bin/
    fi
    
	mkdir -p ramfs/lib/modules/4.4.302-cip94/kernel/net/wireless/
	mkdir -p ramfs/lib/modules/4.4.302-cip94/kernel/net/sunrpc/
	mkdir -p ramfs/lib/modules/4.4.302-cip94/kernel/fs/nfs/
	mkdir -p ramfs/lib/modules/4.4.302-cip94/kernel/fs/lockd/
	mkdir -p ramfs/lib/modules/4.4.302-cip94/kernel/fs/nfs_common/
	mkdir -p ramfs/lib/modules/4.4.302-cip94/kernel/drivers/mmc/core/
	mkdir -p ramfs/lib/modules/4.4.302-cip94/kernel/drivers/mmc/card/
	
	
	if test $CONFIG_FAST_DEBUG = "1"; then
		#拷贝C库，支持mtd_debug gdb等
		mkdir -p ./debug/libc/
		cp resource/lib/ld-uClibc.so.0 debug/libc/
		cp resource/lib/libc.so.0      debug/libc/
		cp resource/lib/libiconv.so.2  debug/libc/
		cp resource/lib/libstdc++.so.6 debug/libc/
		cp resource/lib/libgcc_s.so.1  debug/libc/
		
		#支持usb转以太网
		mkdir -p ./debug/net_ko/
		cp $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/drivers/usb/common/usb-common.ko debug/net_ko/
		cp $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/drivers/usb/core/usbcore.ko      debug/net_ko/
		cp $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/drivers/net/usb/usbnet.ko        debug/net_ko/
		cp $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/drivers/net/usb/cdc_ether.ko     debug/net_ko/
		cp $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/drivers/net/mii.ko               debug/net_ko/
		cp $driver_install_dir/external/ak_hcd.ko                                                         debug/net_ko/
		cp $rootfs_dir/scripts/others/usb_net.sh                                                          debug/net_ko/
	fi
	
	cd $rootfs_dir
	
	#拷贝必要的ko
	cp -rf $driver_install_dir/external/ak_efuse.ko ramfs/usr/modules/
	cp -rf $driver_install_dir/external/ak_pwm_char.ko ramfs/usr/modules/
	cp -rf $driver_install_dir/external/ak_saradc.ko ramfs/usr/modules/
	cp -rf $driver_install_dir/external/ak_gpio_keys.ko ramfs/usr/modules/
	cp -rf $driver_install_dir/external/ak_npu.ko ramfs/usr/modules/
	cp -rf $driver_install_dir/external/ak_uio.ko ramfs/usr/modules/
	cp -rf $driver_install_dir/external/ak_rtc.ko ramfs/usr/modules/
	cp -rf $driver_install_dir/external/ak_leds.ko ramfs/usr/modules/
	cp -rf $driver_install_dir/external/ak_pcm.ko ramfs/usr/modules/
	cp -rf $driver_install_dir/external/ak_mci.ko ramfs/usr/modules/
	cp -rf $driver_install_dir/external/aic8800_netdrv.ko ramfs/usr/modules/
	#cp -rf $driver_install_dir/external/ak_eth.ko ramfs/usr/modules/
	cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/modules* ramfs/lib/modules/4.4.302-cip94/
	#cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/net/sunrpc/sunrpc.ko ramfs/lib/modules/4.4.302-cip94/kernel/net/sunrpc/
	#cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/fs/nfs/* ramfs/lib/modules/4.4.302-cip94/kernel/fs/nfs/
	cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/fs/lockd/* ramfs/lib/modules/4.4.302-cip94/kernel/fs/lockd/
	#cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/fs/nfs_common/* ramfs/lib/modules/4.4.302-cip94/kernel/fs/nfs_common/
	cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/drivers/mmc/core/mmc_core.ko ramfs/lib/modules/4.4.302-cip94/kernel/drivers/mmc/core/
	cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/drivers/mmc/card/mmc_block.ko ramfs/lib/modules/4.4.302-cip94/kernel/drivers/mmc/card/
	cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/net/wireless/cfg80211.ko ramfs/lib/modules/4.4.302-cip94/kernel/net/wireless/
	
	cp -rf $rootfs_dir/wifi/usr/sbin/custom_msg ramfs/usr/sbin/
    if [ "$RTC_SAMPLE_TEST" = "true" ]; then
        cp -rf $driver_install_dir/external/sample/ak_drv_rtc_sample/ak_drv_rtc_sample ramfs/usr/sbin/
    fi
    
    #uvc需要的ko
    if test "$CONFIG_FAST_MODE" = "fast_uvc"; then
        cp -rf $driver_install_dir/external/ak_udc.ko ramfs/usr/modules/
        cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/fs/configfs ramfs/lib/modules/4.4.302-cip94/kernel/fs/
        mkdir ramfs/lib/modules/4.4.302-cip94/kernel/drivers/
        cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/drivers/usb ramfs/lib/modules/4.4.302-cip94/kernel/drivers
        cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/drivers/media ramfs/lib/modules/4.4.302-cip94/kernel/drivers
        rm -rf ramfs/lib/modules/4.4.302-cip94/kernel/drivers/usb/storage
        rm -rf ramfs/lib/modules/4.4.302-cip94/kernel/drivers/usb/serial
        rm -rf ramfs/lib/modules/4.4.302-cip94/kernel/drivers/usb/mon
        rm -rf ramfs/lib/modules/4.4.302-cip94/kernel/drivers/usb/class
    fi

	#构建ramfs4文件系统
	if test ! -f ramfs4.cpio.lz4; then
		if test ! -f ramfs4.cpio; then
			cd ./ramfs
			find . | cpio -o -H newc > ../ramfs4.cpio
		fi
	cd ..
	lz4c -l -c0 -f ramfs4.cpio ramfs4.cpio.lz4
	fi
	
	cd $rootfs_dir
	#rm -rf ramfs
}

gen_ko_bin_sig()
{
	#ko装载顺序
	echo '[ak_i2c.ko]&' >> len.bin
	echo '0' >> len.bin

	echo '[ak_ion.ko]&' >> len.bin
	echo '0' >> len.bin

	echo '[ak_vi.ko]&' >> len.bin
	echo '0' >> len.bin
	
	echo '[ak_vicap.ko]&' >> len.bin
	echo '0' >> len.bin
	
	echo '[ak_isp.ko]&' >> len.bin
	echo '0' >> len.bin
	
	echo '[ak_pp.ko]&' >> len.bin
	echo '0' >> len.bin

	if test $CONFIG_SENSOR_NAME = "sc2336"; then
		echo '[sensor_sc2336.ko]&' >> len.bin
		echo '0' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc2336p"; then
		echo '[sensor_sc2336p.ko]&' >> len.bin
		echo '0' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc2337p"; then
		echo '[sensor_sc2337p.ko]&' >> len.bin
		echo '0' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc200ai"; then
		echo '[sensor_sc200ai.ko]&' >> len.bin
		echo '0' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "cv2005"; then
		echo '[sensor_cv2005.ko]&' >> len.bin
		#echo '[sensor_cv2005.ko ]&' >> len.bin
		echo '0' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc431hai"; then
		echo '[sensor_sc431ai.ko]&' >> len.bin
		echo '0' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "gc20c3"; then
		echo '[sensor_gc20c3.ko]&' >> len.bin
		echo '0' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc231hai"; then
		echo '[sensor_sc231hai.ko]&' >> len.bin
		echo '0' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc532ai"; then
		# echo '[sensor_sc532ai.ko SENSOR_I2C_ADDR=0x30 MIPI_LANES_SWAP=0x531A0 check_id=1]&' >> len.bin
		echo '[sensor_sc532ai.ko SENSOR_I2C_ADDR=0x30 MIPI_LANES_SWAP=0x52E20 check_id=1]&' >> len.bin
		echo '0' >> len.bin
	fi

	echo '[ak_saradc.ko]&' >> len.bin
	echo '0' >> len.bin
	
	echo '[ak_ircut.ko]&' >> len.bin
	echo '0' >> len.bin

	echo '[ak_venc_adapter.ko UseExtStreamBuf=1]&' >> len.bin
	echo '0' >> len.bin

	echo '[ak_venc_bridge.ko]&' >> len.bin
	echo '0' >> len.bin
	
	echo '[ak_npu.ko]&' >> len.bin
	echo '0' >> len.bin

	echo '[ak_quick_start.ko]&' >> len.bin
	echo '0' >> len.bin
}

#制作len.bin 单目
make_rootfs_ram_sig()
{
	##head info file list Start mark
	rm -f len.bin
	echo 'S' > len.bin
	##head initfs size
	wc -c initfs.cpio | awk '{print $1}' >> len.bin

	#isp.conf
	echo '[isp.conf]' >> len.bin
	if test $CONFIG_SENSOR_NAME = "sc200ai"; then
		wc -c $rootfs_dir/utils/etc/isp_sc200ai_mipi_2lane_km01a.conf | awk '{print $1}' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc2336"; then
		wc -c $rootfs_dir/utils/etc/isp_sc2336_mipi_2lane_km01a.conf | awk '{print $1}' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc2336p"; then
		wc -c $rootfs_dir/utils/etc/isp_sc2336p_mipi_2lane_km01a.conf | awk '{print $1}' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc2337p"; then
		wc -c $rootfs_dir/utils/etc/isp_sc2337p_mipi_2lane_km01a.conf | awk '{print $1}' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "cv2005"; then
		wc -c $rootfs_dir/utils/etc/isp_cv2005_mipi_2lane_km01a.conf | awk '{print $1}' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc431hai"; then
		wc -c $rootfs_dir/utils/etc/isp_sc431hai_mipi_2lane_km01a.conf | awk '{print $1}' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "gc20c3"; then
		wc -c $rootfs_dir/utils/etc/isp_gc20c3_mipi_2lane_km01a.conf | awk '{print $1}' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc532ai"; then
		wc -c $rootfs_dir/utils/etc/isp_sc532ai_mipi_2lane_km01a.conf | awk '{print $1}' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc231hai"; then
		wc -c $rootfs_dir/utils/etc/isp_sc231hai_mipi_2lane_km01a.conf | awk '{print $1}' >> len.bin
	fi
    
    if [ "$RTC_SAMPLE_TEST" = "false" ]; then
        gen_ko_bin_sig
    fi

	##rootfs file package
	echo '[ramfs4.cpio.lz4]#' >> len.bin
	#check info TAG
	echo '?' >> len.bin
	#check file info,option
	head -c 4 ramfs4.cpio.lz4 >> len.bin
	wc -c ramfs4.cpio.lz4 | awk '{print $1}' >> len.bin


	##ispconf backup cpio
	echo '[ispcfg.cpio.lz4]!' >> len.bin
	wc -c ispcfg.cpio.lz4 | awk '{print $1}' >> len.bin 

	##file list end mark
	echo 'E' >> len.bin
	##fast-run prog param
	echo 'v' >> len.bin

	echo -e -n "\x05\x02\x02\x04\x00\x1e\x00\x01" >> len.bin
	echo 'e' >> len.bin

	##file data add begin
	cat len.bin > rootfs.ram
	if test $CONFIG_SENSOR_NAME = "sc200ai"; then
		cat $rootfs_dir/utils/etc/isp_sc200ai_mipi_2lane_km01a.conf >> rootfs.ram
	elif test $CONFIG_SENSOR_NAME = "sc2336"; then
		cat $rootfs_dir/utils/etc/isp_sc2336_mipi_2lane_km01a.conf >> rootfs.ram
	elif test $CONFIG_SENSOR_NAME = "sc2336p"; then
		cat $rootfs_dir/utils/etc/isp_sc2336p_mipi_2lane_km01a.conf >> rootfs.ram
	elif test $CONFIG_SENSOR_NAME = "sc2337p"; then
		cat $rootfs_dir/utils/etc/isp_sc2337p_mipi_2lane_km01a.conf >> rootfs.ram
	elif test $CONFIG_SENSOR_NAME = "cv2005"; then
		cat $rootfs_dir/utils/etc/isp_cv2005_mipi_2lane_km01a.conf >> rootfs.ram
	elif test $CONFIG_SENSOR_NAME = "sc431hai"; then
		cat $rootfs_dir/utils/etc/isp_sc431hai_mipi_2lane_km01a.conf >> rootfs.ram
	elif test $CONFIG_SENSOR_NAME = "gc20c3"; then
		cat $rootfs_dir/utils/etc/isp_gc20c3_mipi_2lane_km01a.conf >> rootfs.ram
	elif test $CONFIG_SENSOR_NAME = "sc532ai"; then
		cat $rootfs_dir/utils/etc/isp_sc532ai_mipi_2lane_km01a.conf >> rootfs.ram
	elif test $CONFIG_SENSOR_NAME = "sc231hai"; then
		cat $rootfs_dir/utils/etc/isp_sc231hai_mipi_2lane_km01a.conf >> rootfs.ram
	fi
	

	cat ramfs4.cpio.lz4 >> rootfs.ram

	cat ispcfg.cpio.lz4 >> rootfs.ram


	rm -rf ./isp_cfg

	ls -tl ./rootfs.ram
	cp rootfs.ram ../tools/burntool/rootfs.ram

}

gen_ko_bin_dual()
{
	#ko装载顺序
	echo '[ak_i2c.ko]&' >> len.bin
	echo '0' >> len.bin

	echo '[ak_ion.ko]&' >> len.bin
	echo '0' >> len.bin

	echo '[ak_vi.ko mp_logic_open_num=2]&' >> len.bin
	echo '0' >> len.bin
	
	echo '[ak_vicap.ko]&' >> len.bin
	echo '0' >> len.bin
	
	echo '[ak_isp.ko]&' >> len.bin
	echo '0' >> len.bin
	
	echo '[ak_pp.ko]&' >> len.bin
	echo '0' >> len.bin

	if test $CONFIG_SENSOR_NAME = "sc2336"; then
		echo '[sensor_sc2336.ko addr0=0x32 addr1=0x30]&' >> len.bin
		echo '0' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc2337p"; then
		echo '[sensor_sc2337p.ko addr0=0x30 addr1=0x32]&' >> len.bin
		echo '0' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc2336p"; then
		echo '[sensor_sc2336p.ko addr0=0x30 addr1=0x32]&' >> len.bin
		echo '0' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "gc2053"; then
		echo '[sensor_gc2053.ko]&' >> len.bin
		echo '0' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "gc4653"; then
		echo '[sensor_gc4653.ko]&' >> len.bin
		echo '0' >> len.bin
	fi

	echo '[ak_saradc.ko]&' >> len.bin
	echo '0' >> len.bin

	echo '[ak_ircut.ko]&' >> len.bin
	echo '0' >> len.bin
	
	echo '[ak_venc_adapter.ko UseExtStreamBuf=1]&' >> len.bin
	echo '0' >> len.bin

	echo '[ak_venc_bridge.ko]&' >> len.bin
	echo '0' >> len.bin

	echo '[ak_npu.ko]&' >> len.bin
	echo '0' >> len.bin
	
	echo '[ak_quick_start.ko]&' >> len.bin
	echo '0' >> len.bin

}

gen_ko_bin_triple()
{
	#ko装载顺序
	echo '[ak_i2c.ko]&' >> len.bin
	echo '0' >> len.bin

	echo '[ak_ion.ko]&' >> len.bin
	echo '0' >> len.bin
	
	
	if test $CONFIG_MUTIL_SENSOR_SHARE_PWM = "1"; then
		echo '[ak_vi.ko mp_logic_open_num=3 pwm_same=1 pwm0=3 pwm1=2]&' >> len.bin
	elif test $CONFIG_MUTIL_SENSOR_SHARE_PWM = "0"; then
		echo '[ak_vi.ko mp_logic_open_num=3]&' >> len.bin
	fi
	echo '0' >> len.bin

	echo '[ak_vicap.ko]&' >> len.bin
	echo '0' >> len.bin
	
	echo '[ak_isp.ko]&' >> len.bin
	echo '0' >> len.bin
	
	echo '[ak_pp.ko]&' >> len.bin
	echo '0' >> len.bin

	if test $CONFIG_SENSOR_NAME = "sc2336"; then
		echo '[sensor_sc2336.ko addr0=0x32 addr1=0x30]&' >> len.bin
		echo '0' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc2337p"; then
		if test $CONFIG_MUTIL_SENSOR_SHARE_PWM = "1"; then
			if test $CONFIG_MUTIL_SENSOR_SHARE_PWM_STITCH = "1"; then
				echo '[sensor_sc2337p.ko addr0=0x30 addr1=0x32 addr2=0x30 MIPI_LANES_SWAP=0x31623 common_power=1]&' >> len.bin
			elif test $CONFIG_MUTIL_SENSOR_SHARE_PWM_STITCH = "0"; then
				echo '[sensor_sc2337p.ko addr0=0x32 addr1=0x30 addr2=0x30 MIPI_LANES_SWAP=0x31623 common_power=1]&' >> len.bin
			fi
		elif test $CONFIG_MUTIL_SENSOR_SHARE_PWM = "0"; then
			echo '[sensor_sc2337p.ko  addr0=0x30 addr1=0x32 addr2=0x30 MIPI_LANES_SWAP=0x31623 common_power=1]&' >> len.bin
		fi
		echo '0' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc2336p"; then
		if test $CONFIG_MUTIL_SENSOR_SHARE_PWM = "1"; then
			if test $CONFIG_MUTIL_SENSOR_SHARE_PWM_STITCH = "1"; then
				echo '[sensor_sc2336p.ko addr0=0x30 addr1=0x32 addr2=0x30 MIPI_LANES_SWAP=0x31623 common_power=1]&' >> len.bin
			elif test $CONFIG_MUTIL_SENSOR_SHARE_PWM_STITCH = "0"; then
				echo '[sensor_sc2336p.ko addr0=0x32 addr1=0x30 addr2=0x30 MIPI_LANES_SWAP=0x31623 common_power=1]&' >> len.bin
			fi
		elif test $CONFIG_MUTIL_SENSOR_SHARE_PWM = "0"; then
			echo '[sensor_sc2336p.ko  addr0=0x30 addr1=0x32 addr2=0x30 MIPI_LANES_SWAP=0x31623 common_power=1]&' >> len.bin
		fi
		echo '0' >> len.bin
	fi

	echo '[ak_saradc.ko]&' >> len.bin
	echo '0' >> len.bin

	echo '[ak_ircut.ko]&' >> len.bin
	echo '0' >> len.bin
	
	echo '[ak_venc_adapter.ko UseExtStreamBuf=1]&' >> len.bin
	echo '0' >> len.bin

	echo '[ak_venc_bridge.ko]&' >> len.bin
	echo '0' >> len.bin

	echo '[ak_npu.ko]&' >> len.bin
	echo '0' >> len.bin
	
	echo '[ak_quick_start.ko]&' >> len.bin
	echo '0' >> len.bin

}



gen_ko_bin_quad()
{
	#ko装载顺序
	echo '[ak_i2c.ko]&' >> len.bin
	echo '0' >> len.bin

	echo '[ak_ion.ko]&' >> len.bin
	echo '0' >> len.bin
	
	
	echo '[ak_vi.ko mp_logic_open_num=4 pwm_same=1 pwm0=0 pwm1=1 init_level0=1 init_level1=1 gc_f=1]&' >> len.bin
	echo '0' >> len.bin

	echo '[ak_vicap.ko]&' >> len.bin
	echo '0' >> len.bin
	
	echo '[ak_isp.ko]&' >> len.bin
	echo '0' >> len.bin
	
	echo '[ak_pp.ko]&' >> len.bin
	echo '0' >> len.bin

	if test $CONFIG_SENSOR_NAME = "sc2336"; then
		echo '[sensor_sc2336.ko addr0=0x32 addr1=0x30]&' >> len.bin
		echo '0' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc2337x"; then
		if test $CONFIG_MUTIL_SENSOR_SHARE_PWM_STITCH = "1"; then
			echo '[sensor_sc2337x.ko addr0=0x30 addr1=0x32 addr2=0x30 addr3=0x32 MIPI_LANES_SWAP=0x31623]&' >> len.bin
		elif test $CONFIG_MUTIL_SENSOR_SHARE_PWM_STITCH = "0"; then
			echo '[sensor_sc2337x.ko addr0=0x30 addr1=0x32 addr2=0x30 addr3=0x32 MIPI_LANES_SWAP=0x31623]&' >> len.bin
		fi
		echo '0' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "gc20c3"; then
		echo '[sensor_gc20c3.ko addr0=0x31 addr1=0x10 addr2=0x31 addr3=0x10 MAX_FPS=45 MIPI_LANES_SWAP=0x31623]&' >> len.bin
		echo '0' >> len.bin
	fi

	echo '[ak_saradc.ko]&' >> len.bin
	echo '0' >> len.bin

	echo '[ak_ircut.ko]&' >> len.bin
	echo '0' >> len.bin
	
	echo '[ak_venc_adapter.ko UseExtStreamBuf=1]&' >> len.bin
	echo '0' >> len.bin

	echo '[ak_venc_bridge.ko]&' >> len.bin
	echo '0' >> len.bin

	echo '[ak_npu.ko]&' >> len.bin
	echo '0' >> len.bin
	
	echo '[ak_quick_start.ko]&' >> len.bin
	echo '0' >> len.bin

}

#制作len.bin 双目
make_rootfs_ram_dual()
{
	##head info file list Start mark
	rm -f len.bin
	echo 'S' > len.bin
	##head initfs size
	wc -c initfs.cpio | awk '{print $1}' >> len.bin
	##dual_mode config
	echo 'dual:1' >> len.bin
	##############################

	echo '[isp.conf]' >> len.bin
	if test $CONFIG_SENSOR_NAME = "sc2336"; then
		wc -c $rootfs_dir/utils/etc/isp_sc2336_mipi_2lane_km01a_dual.conf | awk '{print $1}' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc2337p"; then
		wc -c $rootfs_dir/utils/etc/isp_sc2337p_mipi_2lane_km01a_dual.conf | awk '{print $1}' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc2336p"; then
		wc -c $rootfs_dir/utils/etc/isp_sc2336p_mipi_2lane_km01a_dual.conf | awk '{print $1}' >> len.bin
	fi

    if [ "$RTC_SAMPLE_TEST" = "false" ]; then
        gen_ko_bin_dual
	fi

	##rootfs file package
	echo '[ramfs4.cpio.lz4]#' >> len.bin
	#check info TAG
	echo '?' >> len.bin
	#check file info,option
	head -c 4 ramfs4.cpio.lz4 >> len.bin
	wc -c ramfs4.cpio.lz4 | awk '{print $1}' >> len.bin

	##support usr partition cpio
	#echo '[usr.cpio.lz4]@' >> len.bin
	#wc -c usr.cpio.lz4 | awk '{print $1}' >> len.bin 

	##ispconf backup cpio
	echo '[ispcfg_dual.cpio.lz4]!' >> len.bin
	wc -c ispcfg_dual.cpio.lz4 | awk '{print $1}' >> len.bin 

	##file list end mark
	echo 'E' >> len.bin
	##fast-run prog param
	echo 'v' >> len.bin
	# main_res, frame_fmt,  venc_mode,  thd[en],sub_res, venc_fps, drop_frame, fast_ae_enable
	# main[2~8] h265[0~3] , mode[1 or 2], 0/1, sub[0~2], fps[0~30], drop[0~30], fast_ae[0,1]
	#    720p yuv
	#echo -e -n "\x02\x03\x01\x01" >> len.bin
	#echo -e -n "\x01\x03\x01\x01" >> len.bin
	#     1080p, jpg, kernel_frame , drop 1, sub:720p, 30fps
	#echo -e -n "\x04\x01\x01\x01\x01\x2\x1e" >> len.bin
	#     main[2~8] h265[0~3] , mode[1 or 2], thd[en], sub[0~2], fps[0~30], drop[0~30], fast_ae[0,1]
	## run param fill in file 
	#echo "-Z /mnt/anyka_fast_app_run_param.ini &" >> len.bin
	#echo -e -n "\x05\x02\x02\x04\x00\x1e\x00\x01" >> len.bin
	echo -e -n "\x04\x02\x02\x02\x00\x0f\x00\x01" >> len.bin
	#echo -e -n "\x04\x02\x02\x02" >> len.bin
	#     1296p h265
	#echo -e -n "\x05\x02\x02\x04" >> len.bin
	##tail mark
	echo 'e' >> len.bin

	##file data add begin
	cat len.bin  > rootfs.ram


	if test $CONFIG_SENSOR_NAME = "sc2336"; then
		cat $rootfs_dir/utils/etc/isp_sc2336_mipi_2lane_km01a_dual.conf >> rootfs.ram
	elif test $CONFIG_SENSOR_NAME = "sc2337p"; then
		cat $rootfs_dir/utils/etc/isp_sc2337p_mipi_2lane_km01a_dual.conf >> rootfs.ram
	elif test $CONFIG_SENSOR_NAME = "sc2336p"; then
		cat $rootfs_dir/utils/etc/isp_sc2336p_mipi_2lane_km01a_dual.conf >> rootfs.ram
	fi


	cat ramfs4.cpio.lz4 >> rootfs.ram

	cat ispcfg_dual.cpio.lz4 >> rootfs.ram

	##APP1 config file
	#md5sum fast_config.ini.dual | awk '{print $1}'   >> config.fs
	#cat fast_config.ini.dual                         >> config.fs
	rm -rf ./ispcfg_dual

	ls -tl ./rootfs.ram
	cp rootfs.ram ../tools/burntool/rootfs.ram
	#cp config.fs ../tools/burntool/config_d.fs

	#mkdir -p ./rootfs/etc/jffs2
	#cp fast_config.ini.dual ./rootfs/etc/jffs2/fast_config.ini
	#cp fast_config.ini.dual ./rootfs/etc/config/fast_config.ini
	cd -
	
}

#制作len.bin 三目
make_rootfs_ram_triple()
{
	##head info file list Start mark
	rm -f len.bin
	echo 'S' > len.bin
	##head initfs size
	wc -c initfs.cpio | awk '{print $1}' >> len.bin
	##dual_mode config
	echo 'dual:1' >> len.bin
	##############################

	echo '[isp.conf]' >> len.bin
	if test $CONFIG_SENSOR_NAME = "sc2336"; then
		wc -c $rootfs_dir/utils/etc/isp_sc2336_mipi_2lane_km01a_dual.conf | awk '{print $1}' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc2337p"; then
		wc -c $rootfs_dir/utils/etc/isp_sc2337p_mipi_2lane_km01a_triple.conf | awk '{print $1}' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc2336p"; then
		wc -c $rootfs_dir/utils/etc/isp_sc2336p_mipi_2lane_km01a_triple.conf | awk '{print $1}' >> len.bin
	fi

    if [ "$RTC_SAMPLE_TEST" = "false" ]; then
        gen_ko_bin_triple
	fi

	##rootfs file package
	echo '[ramfs4.cpio.lz4]#' >> len.bin
	#check info TAG
	echo '?' >> len.bin
	#check file info,option
	head -c 4 ramfs4.cpio.lz4 >> len.bin
	wc -c ramfs4.cpio.lz4 | awk '{print $1}' >> len.bin


	##ispconf backup cpio
	echo '[ispcfg_triple.cpio.lz4]!' >> len.bin
	wc -c ispcfg_triple.cpio.lz4 | awk '{print $1}' >> len.bin 

	##file list end mark
	echo 'E' >> len.bin
	##fast-run prog param
	echo 'v' >> len.bin
	echo -e -n "\x04\x02\x02\x02\x00\x0f\x00\x01" >> len.bin

	##tail mark
	echo 'e' >> len.bin

	##file data add begin
	cat len.bin  > rootfs.ram


	if test $CONFIG_SENSOR_NAME = "sc2336"; then
		cat $rootfs_dir/utils/etc/isp_sc2336_mipi_2lane_km01a_dual.conf >> rootfs.ram
	elif test $CONFIG_SENSOR_NAME = "sc2337p"; then
		cat $rootfs_dir/utils/etc/isp_sc2337p_mipi_2lane_km01a_triple.conf >> rootfs.ram
	elif test $CONFIG_SENSOR_NAME = "sc2336p"; then
		cat $rootfs_dir/utils/etc/isp_sc2336p_mipi_2lane_km01a_triple.conf >> rootfs.ram
	fi


	cat ramfs4.cpio.lz4 >> rootfs.ram

	cat ispcfg_triple.cpio.lz4 >> rootfs.ram

	rm -rf ./ispcfg_triple

	ls -tl ./rootfs.ram
	cp rootfs.ram ../tools/burntool/rootfs.ram

	cd -
	
}

#制作len.bin 三目
make_rootfs_ram_quad()
{
	##head info file list Start mark
	rm -f len.bin
	echo 'S' > len.bin
	##head initfs size
	wc -c initfs.cpio | awk '{print $1}' >> len.bin
	##dual_mode config
	echo 'dual:1' >> len.bin
	##############################

	echo '[isp.conf]' >> len.bin
	if test $CONFIG_SENSOR_NAME = "sc2336"; then
		wc -c $rootfs_dir/utils/etc/isp_sc2336_mipi_2lane_km01a_dual.conf | awk '{print $1}' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "sc2337x"; then
		wc -c $rootfs_dir/utils/etc/isp_sc2337x_mipi_2lane_km01a_quad.conf | awk '{print $1}' >> len.bin
	elif test $CONFIG_SENSOR_NAME = "gc20c3"; then
		wc -c $rootfs_dir/utils/etc/isp_gc20c3_mipi_2lane_km01a_quad.conf | awk '{print $1}' >> len.bin
	fi

    if [ "$RTC_SAMPLE_TEST" = "false" ]; then
        gen_ko_bin_quad
	fi

	##rootfs file package
	echo '[ramfs4.cpio.lz4]#' >> len.bin
	#check info TAG
	echo '?' >> len.bin
	#check file info,option
	head -c 4 ramfs4.cpio.lz4 >> len.bin
	wc -c ramfs4.cpio.lz4 | awk '{print $1}' >> len.bin


	##ispconf backup cpio
	echo '[ispcfg_quad.cpio.lz4]!' >> len.bin
	wc -c ispcfg_quad.cpio.lz4 | awk '{print $1}' >> len.bin 

	##file list end mark
	echo 'E' >> len.bin
	##fast-run prog param
	echo 'v' >> len.bin
	echo -e -n "\x04\x02\x02\x02\x00\x0f\x00\x01" >> len.bin

	##tail mark
	echo 'e' >> len.bin

	##file data add begin
	cat len.bin  > rootfs.ram


	if test $CONFIG_SENSOR_NAME = "sc2336"; then
		cat $rootfs_dir/utils/etc/isp_sc2336_mipi_2lane_km01a_dual.conf >> rootfs.ram
	elif test $CONFIG_SENSOR_NAME = "sc2337x"; then
		cat $rootfs_dir/utils/etc/isp_sc2337x_mipi_2lane_km01a_quad.conf >> rootfs.ram
	elif test $CONFIG_SENSOR_NAME = "gc20c3"; then
		cat $rootfs_dir/utils/etc/isp_gc20c3_mipi_2lane_km01a_quad.conf >> rootfs.ram
	fi


	cat ramfs4.cpio.lz4 >> rootfs.ram

	cat ispcfg_quad.cpio.lz4 >> rootfs.ram

	rm -rf ./ispcfg_quad

	ls -tl ./rootfs.ram
	cp rootfs.ram ../tools/burntool/rootfs.ram

	cd -
	
}

make_rootfs_ram()
{
	#删除上一次的rootfs.ram
	if [ -f "rootfs.ram" ]; then
		rm -rf rootfs.ram
	fi
	#删除上一次的len.bin
	if [ -f "len.bin" ]; then
		rm -rf len.bin
	fi

	if [ "$1" = sig ]; then
		echo "make sig sensor file system"
		make_rootfs_ram_sig
	elif [ "$1" = dual ]; then
		echo "make dual sensor file system"
		make_rootfs_ram_dual
	elif [ "$1" = triple ]; then
		echo "make triple sensor file system"
		make_rootfs_ram_triple
	elif [ "$1" = quad ]; then
		echo "make triple sensor file system"
		make_rootfs_ram_quad
	fi
}

make_initfs()
{
	cd ./initfs
	find . | cpio -o -H newc > ../initfs.cpio

	cd ..
	
	cp -rf ./initfs.cpio $image_install_dir
	cp -rf ./initfs.cpio $image_install_dir/../tools/burntool/
}

make_fast4()
{
	
	cd $rootfs_dir

	#制作ramfs文件系统
	make_ramfs4

	#制作len.bin文件, 生成rootfs.ram文件系统
	if test $CONFIG_FAST_SENSOR_NUM = "1"; then
		make_rootfs_ram "sig"
	elif test $CONFIG_FAST_SENSOR_NUM = "2"; then
		make_rootfs_ram "dual"
	elif test $CONFIG_FAST_SENSOR_NUM = "3"; then
		make_rootfs_ram "triple"
	elif test $CONFIG_FAST_SENSOR_NUM = "4"; then
		make_rootfs_ram "quad"
	fi
	
}

make_romfs()
{
	#删除已有的romfs4
	rm -rf romfs root_fast.sqsh4

	mkdir -p romfs
	cp -af rootfs/* romfs

	mkdir romfs/init
	cp -af initfs/lib/* romfs/init

	if test $CONFIG_SENSOR_NAME = "sc200ai"; then
		cp utils/etc/isp_sc200ai_mipi_2lane_km01a.conf romfs/init/isp.conf
	elif test $CONFIG_SENSOR_NAME = "sc2337p"; then
		if test $CONFIG_FAST_SENSOR_NUM = "1"; then
			cp utils/etc/isp_sc2337p_mipi_2lane_km01a.conf romfs/init/isp.conf
		elif test $CONFIG_FAST_SENSOR_NUM = "2"; then
			cp utils/etc/isp_sc2337p_mipi_2lane_km01a_dual.conf romfs/init/isp.conf
		elif test $CONFIG_FAST_SENSOR_NUM = "3"; then
			cp utils/etc/isp_sc2337p_mipi_2lane_km01a_triple.conf romfs/init/isp.conf
		elif test $CONFIG_FAST_SENSOR_NUM = "4"; then
			cp utils/etc/isp_sc2337x_mipi_2lane_km01a_quad.conf romfs/init/isp.conf
		fi
	elif test $CONFIG_SENSOR_NAME = "sc2336p"; then
		if test $CONFIG_FAST_SENSOR_NUM = "1"; then
			cp utils/etc/isp_sc2336p_mipi_2lane_km01a.conf romfs/init/isp.conf
		elif test $CONFIG_FAST_SENSOR_NUM = "2"; then
			cp utils/etc/isp_sc2336p_mipi_2lane_km01a_dual.conf romfs/init/isp.conf
		elif test $CONFIG_FAST_SENSOR_NUM = "3"; then
			cp utils/etc/isp_sc2336p_mipi_2lane_km01a_triple.conf romfs/init/isp.conf
		fi
	elif test $CONFIG_SENSOR_NAME = "sc2337x"; then
		if test $CONFIG_FAST_SENSOR_NUM = "1"; then
			cp utils/etc/isp_sc2337p_mipi_2lane_km01a.conf romfs/init/isp.conf
		elif test $CONFIG_FAST_SENSOR_NUM = "2"; then
			cp utils/etc/isp_sc2337p_mipi_2lane_km01a_dual.conf romfs/init/isp.conf
		elif test $CONFIG_FAST_SENSOR_NUM = "3"; then
			cp utils/etc/isp_sc2337p_mipi_2lane_km01a_triple.conf romfs/init/isp.conf
		elif test $CONFIG_FAST_SENSOR_NUM = "4"; then
			cp utils/etc/isp_sc2337x_mipi_2lane_km01a_quad.conf romfs/init/isp.conf
		fi
    elif test $CONFIG_SENSOR_NAME = "cv2005"; then
		cp utils/etc/isp_cv2005_mipi_2lane_km01a.conf romfs/init/isp.conf
	elif test $CONFIG_SENSOR_NAME = "sc431hai"; then
		cp utils/etc/isp_sc431hai_mipi_2lane_km01a.conf romfs/init/isp.conf
	elif test $CONFIG_SENSOR_NAME = "sc231hai"; then
		cp utils/etc/isp_sc231hai_mipi_2lane_km01a.conf romfs/init/isp.conf
	elif test $CONFIG_SENSOR_NAME = "gc20c3"; then
		if test $CONFIG_FAST_SENSOR_NUM = "1"; then
			cp utils/etc/isp_gc20c3_mipi_2lane_km01a.conf romfs/init/isp.conf
		elif test $CONFIG_FAST_SENSOR_NUM = "4"; then
			cp utils/etc/isp_gc20c3_mipi_2lane_km01a_quad.conf romfs/init/isp.conf
		fi
    elif test $CONFIG_SENSOR_NAME = "sc532ai"; then
		cp utils/etc/isp_sc532ai_mipi_2lane_km01a.conf romfs/init/isp.conf
	fi

	##生成len.bin
	rm -f len.bin
	echo 'S' > len.bin
    if [ "$RTC_SAMPLE_TEST" = "false" ]; then
	if test $CONFIG_FAST_SENSOR_NUM = "1"; then
		gen_ko_bin_sig
	elif test $CONFIG_FAST_SENSOR_NUM = "2"; then
		gen_ko_bin_dual
	elif test $CONFIG_FAST_SENSOR_NUM = "3"; then
		gen_ko_bin_triple
	elif test $CONFIG_FAST_SENSOR_NUM = "4"; then
		gen_ko_bin_quad
	fi
     fi
	
	
	echo 'e' >> len.bin
	cp len.bin romfs/init

	#删除romfs里不必要的文件 
	rm -rf romfs/usr/lib/*
	
	rm -rf romfs/usr/sbin/model*
	rm -rf romfs/usr/sbin/host*
	rm -rf romfs/usr/sbin/ubi*
	rm -rf romfs/usr/modules/fb*.ko 
	rm -rf romfs/usr/modules/sensor*.ko
	rm -rf romfs/usr/sbin/wpa_supplicant romfs/usr/sbin/wpa_cli romfs/usr/sbin/iw*
	rm -rf romfs/usr/modules/ak_venc_adapter.ko romfs/usr/modules/ak_venc_bridge.ko romfs/usr/modules/rtl8188ftv.ko
	rm -rf romfs/usr/bin/*sample
	rm -rf romfs/etc/config/*
	rm -rf romfs/etc/isp*
	#rm -rf romfs/data romfs/dev romfs/lib romfs/mnt romfs/proc romfs/sys romfs/tmp romfs/var
	rm -rf romfs/lib 

	rm -rf romfs/usr/modules/*.ko 

	cp rootfs/usr/sbin/model_0x0A000000_V1.1.01.bin romfs/usr/sbin/
    if [ "$RTC_SAMPLE_TEST" = "false" ]; then
        cp rootfs/usr/bin/ak_fast_aov_sample romfs/usr/bin/
    fi

	mkdir -p romfs/lib/modules/4.4.302-cip94/kernel/net/wireless/
	mkdir -p romfs/lib/modules/4.4.302-cip94/kernel/net/sunrpc/
	mkdir -p romfs/lib/modules/4.4.302-cip94/kernel/fs/nfs/
	mkdir -p romfs/lib/modules/4.4.302-cip94/kernel/fs/lockd/
	mkdir -p romfs/lib/modules/4.4.302-cip94/kernel/fs/nfs_common/
	mkdir -p romfs/lib/modules/4.4.302-cip94/kernel/drivers/mmc/core/
	mkdir -p romfs/lib/modules/4.4.302-cip94/kernel/drivers/mmc/card/
	
	#拷贝C库，支持mtd_debug
	#cp resource/lib/ld-uClibc.so.0 romfs/lib/
	#cp resource/lib/libc.so.0 romfs/lib/
	#cp resource/lib/libiconv.so.2 romfs/lib/
	
	cd $rootfs_dir
	
	#拷贝必要的ko
	cp -rf $driver_install_dir/external/ak_efuse.ko romfs/usr/modules/
	cp -rf $driver_install_dir/external/ak_pwm_char.ko romfs/usr/modules/
	cp -rf $driver_install_dir/external/ak_saradc.ko romfs/usr/modules/
	cp -rf $driver_install_dir/external/ak_gpio_keys.ko romfs/usr/modules/
	cp -rf $driver_install_dir/external/ak_npu.ko romfs/usr/modules/
	cp -rf $driver_install_dir/external/ak_uio.ko romfs/usr/modules/
	cp -rf $driver_install_dir/external/ak_rtc.ko romfs/usr/modules/
	cp -rf $driver_install_dir/external/ak_leds.ko romfs/usr/modules/
	cp -rf $driver_install_dir/external/ak_pcm.ko romfs/usr/modules/
	cp -rf $driver_install_dir/external/ak_mci.ko romfs/usr/modules/
	cp -rf $driver_install_dir/external/aic8800_netdrv.ko romfs/usr/modules/
	#cp -rf $driver_install_dir/external/ak_eth.ko romfs/usr/modules/
	cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/modules* romfs/lib/modules/4.4.302-cip94/
	#cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/net/sunrpc/sunrpc.ko romfs/lib/modules/4.4.302-cip94/kernel/net/sunrpc/
	#cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/fs/nfs/* romfs/lib/modules/4.4.302-cip94/kernel/fs/nfs/
	cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/fs/lockd/* romfs/lib/modules/4.4.302-cip94/kernel/fs/lockd/
	#cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/fs/nfs_common/* romfs/lib/modules/4.4.302-cip94/kernel/fs/nfs_common/
	cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/drivers/mmc/core/mmc_core.ko romfs/lib/modules/4.4.302-cip94/kernel/drivers/mmc/core/
	cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/drivers/mmc/card/mmc_block.ko romfs/lib/modules/4.4.302-cip94/kernel/drivers/mmc/card/
	cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/net/wireless/cfg80211.ko romfs/lib/modules/4.4.302-cip94/kernel/net/wireless/
	
	cp -rf $rootfs_dir/wifi/usr/sbin/custom_msg romfs/usr/sbin/
    if [ "$RTC_SAMPLE_TEST" = "true" ]; then
        cp -rf $driver_install_dir/external/sample/ak_drv_rtc_sample/ak_drv_rtc_sample romfs/usr/sbin/
    fi


    #uvc需要的ko
    if test "$CONFIG_FAST_MODE" = "fast_uvc"; then
        cp -rf $driver_install_dir/external/ak_udc.ko romfs/usr/modules/
        cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/fs/configfs romfs/lib/modules/4.4.302-cip94/kernel/fs/
        mkdir romfs/lib/modules/4.4.302-cip94/kernel/drivers/
        cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/drivers/usb romfs/lib/modules/4.4.302-cip94/kernel/drivers
        cp -rf $driver_install_dir/internal/lib/modules/4.4.302-cip94/kernel/drivers/media romfs/lib/modules/4.4.302-cip94/kernel/drivers
        rm -rf romfs/lib/modules/4.4.302-cip94/kernel/drivers/usb/storage
        rm -rf romfs/lib/modules/4.4.302-cip94/kernel/drivers/usb/serial
        rm -rf romfs/lib/modules/4.4.302-cip94/kernel/drivers/usb/mon
        rm -rf romfs/lib/modules/4.4.302-cip94/kernel/drivers/usb/class
    fi

	#flash空间不够时可以删掉一些文件
	#rm -rf romfs/usr/sbin/nimble_linux romfs/usr/sbin/atbm* romfs/usr/sbin/custom_msg romfs/usr/sbin/ak_secureboot_burn
	#rm -rf romfs/usr/bin/lrz romfs/usr/bin/lsz romfs/usr/bin/iperf* romfs/usr/bin/tree

	#./genromfs -d romfs -f rootfs.rom -V "romfs"
	names=$(find ./romfs -type f -size +100k | awk -F[/] '{print $NF}' | paste -sd/ )
	echo "names:$names"
	./genromfs -d romfs -f rootfs.rom -V "romfs" -t lz4 -b 4096 -n $names -c 1

	cp rootfs.rom ../tools/burntool/rootfs.rom
	cd $rootfs_dir
	#rm -rf romfs
}

# 制作烧录镜像
make_image()
{
    # 制作fast boot rootfs镜像
    if test "$SYS_BOOT_MODE" = "FAST" ; then
        if test "$FLASH_TYPE" = "NOR" ; then
            ./create_jffs2fs.sh || { echo "Error: create_jffs2fs.sh failed, usr.jffs2 (CONFIG) NOT regenerated"; exit 1; }
            ./create_squashfs.sh || { echo "Error: create_squashfs.sh failed, usr.sqsh4 (APP) NOT regenerated"; exit 1; }

			# romfs 判定: KM02G1/G2(眼镜) 固定用 romfs; nova V3.00 快启由 config.mk
			# 的内核 DTB 名(r...romfs...)驱动。config.mk 双分支写法下 CONFIG_KERN_DTB_NAME
			# 可能取到常启分支, 故直接读 config.mk 兜底判定。
			want_romfs=0
			case "$CONFIG_CHIP_TYPE" in KM02G2|KM02G1) want_romfs=1 ;; esac
			case "$CONFIG_KERN_DTB_NAME" in *romfs*) want_romfs=1 ;; esac
			if [ $want_romfs -eq 0 ] && [ -f ../config.mk ] && grep -q 'CONFIG_KERN_DTB_NAME=.*romfs' ../config.mk ; then
				want_romfs=1
			fi
			if [ $want_romfs -eq 1 ]; then
				./create_romfs.sh all || { echo "Error: create_romfs.sh failed, ROMFS image NOT regenerated"; exit 1; }
			fi

            # 将制作好的烧录镜像放到burntool下
            cp -rf usr.sqsh4 $image_install_dir
            cp -rf usr.sqsh4 ../tools/burntool/
            cp -rf usr.jffs2 $image_install_dir
	    	cp -rf usr.jffs2  ../tools/burntool/
        elif test "$FLASH_TYPE" = "NAND" ; then
            # AV200 FAST SPI-NAND variant uses the same ROMFS/CONFIG/APP split
            # as the NOR flow; its partition table and kernel DTS both mount
            # ROMFS from mtdblock9.  NORMAL NAND keeps the yaffs2 flow.
            if [ "$CONFIG_SYS_BOOT_MODE" != "FAST" ]; then
                ./create_yaffs2fs.sh || { echo "Error: create_yaffs2fs.sh failed"; exit 1; }
                cp -rf rootfs.yaffs2 $image_install_dir
                cp -rf usr.yaffs2 $image_install_dir
                cp -rf config.yaffs2 $image_install_dir
            else
                ./create_jffs2fs.sh || { echo "Error: create_jffs2fs.sh failed, usr.jffs2 (CONFIG) NOT regenerated"; exit 1; }
                ./create_squashfs.sh || { echo "Error: create_squashfs.sh failed, usr.sqsh4 (APP) NOT regenerated"; exit 1; }
                ./create_romfs.sh all || { echo "Error: create_romfs.sh failed, ROMFS image NOT regenerated"; exit 1; }
                cp -rf usr.sqsh4 $image_install_dir
                cp -rf usr.sqsh4 ../tools/burntool/
                cp -rf usr.jffs2 $image_install_dir
                cp -rf usr.jffs2 ../tools/burntool/
            fi
        fi
    else
        # 根据选择的Flash类型制作烧录镜像
		if test $FLASH_TYPE = "NOR" ; then
			./create_jffs2fs.sh || { echo "Error: create_jffs2fs.sh failed, usr.jffs2 (CONFIG) NOT regenerated"; exit 1; }
			./create_squashfs.sh || { echo "Error: create_squashfs.sh failed, usr.sqsh4 (APP) NOT regenerated"; exit 1; }

			# 将制作好的烧录镜像放到burntool下
			cp -rf usr.sqsh4 $image_install_dir
			
			#如果是快启，需将usr.jffs2重命名为config.jffs2
			if test "$CONFIG_FAST_MODE" = "fast" || test "$CONFIG_FAST_MODE" = "fast_aov" || test "$CONFIG_FAST_MODE" = "fast_uvc"; then
				cp -rf usr.jffs2 $image_install_dir/config.jffs2
				cp -rf usr.jffs2 $image_install_dir/../tools/burntool/config.jffs2
			else	
				cp -rf usr.jffs2 $image_install_dir
				cp -rf root.sqsh4 $image_install_dir
			fi
			
		elif test $FLASH_TYPE = "NAND" ; then
			./create_yaffs2fs.sh || { echo "Error: create_yaffs2fs.sh failed"; exit 1; }
			cp -rf *.yaffs2 $image_install_dir
		elif test $FLASH_TYPE = "MMC" ; then
			./create_fat32.sh || { echo "Error: create_fat32.sh failed"; exit 1; }
			./create_squashfs.sh || { echo "Error: create_squashfs.sh failed, usr.sqsh4 (APP) NOT regenerated"; exit 1; }

			# 将制作好的烧录镜像放到burntool下
			# MMC 分区映射: p6=ROOTFS(root.sqsh4) p7=CONFIG(usr.fat32) p8=APP(usr.sqsh4)
			cp -rf usr.sqsh4 $image_install_dir
			cp -rf usr.fat32 $image_install_dir
			cp -rf root.sqsh4 $image_install_dir
		fi
		
		# 制作快启rootfs镜像
		if test "$CONFIG_FAST_MODE" = "fast" || test "$CONFIG_FAST_MODE" = "fast_aov" || test "$CONFIG_FAST_MODE" = "fast_uvc"; then
			make_initfs
			make_fast4

			#制作romfs镜像
			if [ $CHIP_SERIES = "AK3918AV200" ]  && [ $CONFIG_SYS_GLASS_MODE = "y" ];then
				if [ "$CONFIG_CHIP_TYPE" == "KM02G2" ] || [ "$CONFIG_CHIP_TYPE" == "KM02G1" ]; then
					make_romfs
				fi
			else
				if test $CONFIG_FAST_FS = "romfs" ; then
					make_romfs
				fi
			fi
		fi
    fi

}

clean_image()
{
    echo "clean fs image..."
}

get_config_info

prepare_rootfs_work || exit 1
cd $rootfs_dir

case "$1" in
	all)
		prepare_image || exit 1
		make_image
		;;
	clean)
		if [ "$CHIP_SERIES" = "AK3918AV200" ]; then
			rm -rf "$rootfs_dir"
		else
			clean_image
		fi
		;;
	*)
		echo "Usage:"
		echo " $0 all  : build all"
		echo " $0 clean: clean all"
		;;
esac

cd -
