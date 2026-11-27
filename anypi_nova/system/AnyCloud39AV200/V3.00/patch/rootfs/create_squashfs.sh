#!/bin/bash

pwd_dir=$(dirname $0)

if [ -d `pwd`/../../workspace ]; then
  source $pwd_dir/../../config.mk
else
  source $pwd_dir/../config.mk
fi

IPC_MAIN_NAME="${CONFIG_APP_MAIN_TARGET:-ipc_main}"
IPC_MAIN_PATH=
# Prefer CONFIG_APP_MAIN_TARGET (nova_main), then legacy ipc_main / ipc_home aliases.
for cand in \
	"./$IPC_MAIN_NAME" "./rootfs/$IPC_MAIN_NAME" \
	"./nova_main" "./rootfs/nova_main" \
	"./ipc_main" "./rootfs/ipc_main" \
	"./ipc_home" "./rootfs/ipc_home"
do
	if [ -f "$cand" ]; then
		IPC_MAIN_PATH=$cand
		IPC_MAIN_NAME=$(basename "$cand")
		break
	fi
done
if [ -z "$IPC_MAIN_PATH" ]; then
	echo "Error: main app ($IPC_MAIN_NAME / nova_main / ipc_main) not found in ./ or ./rootfs/. Build application first (e.g. -a)." >&2
	exit 1
fi
echo "create_squashfs: using main binary $IPC_MAIN_PATH (name=$IPC_MAIN_NAME)" >&2

# ipc_main on flash usr.sqsh4 (/usr/sbin). SD install/ holds other apps + model.
INSTALL_IPC_PACKED=0
if [ -f "./install/$IPC_MAIN_NAME" ] && [ ! -f "rootfs/usr/sbin/$IPC_MAIN_NAME" ]; then
	INSTALL_IPC_PACKED=1
	echo "ipc_main packed in install/ only (legacy), skip flash usr.sqsh4 copy" >&2
fi

mkdir -p tmp_data
if [ -d rootfs/data ] && [ "$(ls -A rootfs/data 2>/dev/null)" ]; then
	cp -af rootfs/data/. tmp_data/
fi
if [ "$INSTALL_IPC_PACKED" = 0 ]; then
	cp -af "$IPC_MAIN_PATH" tmp_data/"$IPC_MAIN_NAME"
fi
./mksquashfs tmp_data/ data.sqsh4 -noappend -comp xz
rm -rf tmp_data
if [ -d rootfs/data ]; then
	rm -rf rootfs/data/*
fi

mkdir -p tmpfs
cp -af rootfs/* tmpfs
rm -rf tmpfs/usr/* tmpfs/etc/config/*
rm -rf tmpfs/etc/isp_*.conf

./mksquashfs tmpfs/ root.sqsh4 -noappend -comp xz

# External libs pack (application/framework/hardware/third_party .so on SD install/):
# - build_rootfs.sh prepares ./install/ and ./install.exclude
# - Do NOT squash install/; keep as directory tree for MSC copy
# - Exclude those libs from usr.sqsh4 via -ef
INSTALL_STAGE_DIR=install
INSTALL_EXCLUDE_FILE=install.exclude
if [ -d "$INSTALL_STAGE_DIR" ] && [ "$(ls -A "$INSTALL_STAGE_DIR" 2>/dev/null)" ]; then
    echo "install pack ready under ./$INSTALL_STAGE_DIR (directory, not squashfs)" >&2
fi

# APP ~100KB free when Chinese.ttf is on flash. Keep real ak_font_16.bin + tips
# on flash at V1.04 paths (/usr/gui/font, /usr/tips). Chinese.ttf (~1.7MB) is
# excluded from usr.sqsh4 (install.exclude) and staged to install/ for SD.
# No 0-byte placeholders, no mount --bind.
ensure_flash_osd_assets()
{
	local usr_root="$1"
	local font_name=ak_font_16.bin
	local src="" f

	[ -n "$usr_root" ] || return 0

	for src in rootfs/utils/usr/tips rootfs/usr/tips; do
		[ -d "$src" ] || continue
		mkdir -p "$usr_root/tips"
		for f in "$src"/*.wav; do
			[ -f "$f" ] || continue
			[ "$(wc -c < "$f")" -gt 32 ] || continue
			cp -af "$f" "$usr_root/tips/"
		done
		echo "tips: real wav -> $usr_root/tips" >&2
		break
	done

	for src in \
		rootfs/utils/usr/gui/font/$font_name \
		rootfs/usr/gui/font/$font_name \
		"$usr_root/gui/font/$font_name"
	do
		if [ -f "$src" ] && [ "$(wc -c < "$src")" -gt 32 ]; then
			mkdir -p "$usr_root/gui/font"
			cp -af "$src" "$usr_root/gui/font/$font_name"
			echo "font: real $font_name -> $usr_root/gui/font/" >&2
			break
		fi
	done

	for src in \
		"$usr_root/gui/font/Chinese.ttf" \
		rootfs/usr/gui/font/Chinese.ttf \
		rootfs/utils/usr/gui/font/Chinese.ttf
	do
		if [ -f "$src" ] && [ "$(wc -c < "$src")" -gt 32 ]; then
			mkdir -p "$INSTALL_STAGE_DIR/gui/font"
			cp -af "$src" "$INSTALL_STAGE_DIR/gui/font/Chinese.ttf"
			echo "Chinese.ttf: staged install/gui/font (excluded from APP)" >&2
			break
		fi
	done
}

# USB gadget (U-disk MSC): kernel modules may live under rootfs/lib/modules OR
# rootfs/ko/internal/lib/modules (V3.00). Copy essentials into usr/modules for
# insmod — board has no /lib/modules, so modprobe alone always fails.
copy_usb_gadget_modules()
{
    local dest="$1"
    local kdir=""
    local cand
    local n=0

    [ -d "$dest" ] || mkdir -p "$dest"
    # Prefer the tree that actually has g_mass_storage.ko (V3.00 often has an
    # incomplete rootfs/lib/modules stub that only holds a few kos).
    for cand in \
        rootfs/ko/internal/lib/modules/5.10.111/kernel \
        ko/internal/lib/modules/5.10.111/kernel \
        rootfs/lib/modules/5.10.111/kernel
    do
        if [ -f "$cand/drivers/usb/gadget/legacy/g_mass_storage.ko" ]; then
            kdir=$cand
            break
        fi
    done
    if [ -z "$kdir" ]; then
        echo "warn: USB gadget kernel dir missing, skip USB MSC modules" >&2
        return 1
    fi

    echo "copy USB gadget modules from $kdir -> $dest" >&2
    # MSC stack only (keep APP small); UVC/UAC stay on install/ when needed.
    for f in \
        "$kdir/drivers/usb/common/usb-common.ko" \
        "$kdir/drivers/usb/gadget/udc/udc-core.ko" \
        "$kdir/fs/configfs/configfs.ko" \
        "$kdir/drivers/usb/gadget/libcomposite.ko" \
        "$kdir/drivers/usb/gadget/function/usb_f_mass_storage.ko" \
        "$kdir/drivers/usb/gadget/legacy/g_mass_storage.ko"
    do
        if [ -f "$f" ]; then
            cp -f "$f" "$dest/" && n=$((n + 1))
        else
            echo "warn: missing USB MSC module: $f" >&2
        fi
    done
    if [ -f rootfs/usr/modules/ak_udc.ko ]; then
        cp -f rootfs/usr/modules/ak_udc.ko "$dest/" && n=$((n + 1))
    elif [ -f rootfs/ko/external/fast/ak_udc.ko ]; then
        cp -f rootfs/ko/external/fast/ak_udc.ko "$dest/" && n=$((n + 1))
    else
        echo "warn: missing ak_udc.ko" >&2
    fi
    echo "copied $n USB MSC modules" >&2
    [ "$n" -ge 6 ]
}

# Strip ELF before squashfs so usr.sqsh4 fits APP/mtd8 (~0x8AC000).
# Unstripped .so/.ko (esp. after zxing-cpp 3.x / jpeg) otherwise overrun burn size.
# Never use host /usr/bin/strip: when CROSS_COMPILE is unset, bare "strip" exists but
# cannot parse RISC-V ELF, and with stderr discarded every .so stays unstripped.
strip_usr_tree()
{
    local root="$1"
    local strip_bin=""
    if [ -n "${CROSS_COMPILE:-}" ] && command -v "${CROSS_COMPILE}strip" >/dev/null 2>&1; then
        strip_bin="${CROSS_COMPILE}strip"
    elif command -v riscv64-anyka-linux-musl-strip >/dev/null 2>&1; then
        strip_bin=riscv64-anyka-linux-musl-strip
    elif command -v arm-anycloud-linux-uclibcgnueabi-strip >/dev/null 2>&1; then
        strip_bin=arm-anycloud-linux-uclibcgnueabi-strip
    else
        echo "warn: cross strip not found, usr.sqsh4 may exceed APP partition" >&2
        return 0
    fi
    echo "strip usr tree with $strip_bin ..." >&2
    # Only real ELF candidates; skip scripts matched by -perm -111.
    find "$root" -type f \( -name '*.so*' -o -name '*.ko' -o -name 'nova_main' -o -name 'ipc_main' -o -name 'ipc_home' \) \
        -exec "$strip_bin" --strip-unneeded {} \; 2>/dev/null || true
    local sample
    sample=$(find "$root/lib" -type f -name 'libzxing.so*' 2>/dev/null | head -1)
    if [ -n "$sample" ] && command -v file >/dev/null 2>&1; then
        echo "strip check: $(file -b "$sample")" >&2
    fi
}

# Ensure shell helpers are executable in squashfs (otherwise board sees Permission denied).
chmod_usr_scripts()
{
    local root="$1"
    find "$root/sbin" "$root/bin" -type f -name '*.sh' -exec chmod +x {} + 2>/dev/null || true
    find "$root/sbin" -type f \( -name 'nova_main' -o -name 'ipc_main' -o -name 'ipc_home' -o -name 'service.sh' \) \
        -exec chmod +x {} + 2>/dev/null || true
}

# V3.00 romfs root has no /lib/modules tree; stage dep kos next to platform modules.
stage_usr_kdeps()
{
    local dest="$1/modules"
    local kdir=rootfs/lib/modules/5.10.111/kernel
    mkdir -p "$dest"
    for f in \
        "$kdir/drivers/video/fbdev/core/fb.ko" \
        "$kdir/drivers/mmc/core/mmc_core.ko" \
        "$kdir/drivers/mmc/core/mmc_block.ko" \
        "$kdir/drivers/base/firmware_loader/firmware_class.ko" \
        "$kdir/fs/nls/nls_cp437.ko" \
        "$kdir/fs/nls/nls_iso8859-1.ko"
    do
        if [ -f "$f" ]; then
            cp -f "$f" "$dest/"
            echo "stage kdep: $(basename "$f") -> $dest/" >&2
        else
            echo "warn: missing kdep $f" >&2
        fi
    done
}

# nova_main is C++ (musl); romfs /lib only ships libc — put libstdc++/libgcc on /usr/lib.
stage_usr_cxx_runtime()
{
    local dest="$1/lib"
    mkdir -p "$dest"
    for f in rootfs/lib/libstdc++.so* rootfs/lib/libgcc_s.so* resource/lib/libstdc++.so* resource/lib/libgcc_s.so*; do
        [ -e "$f" ] || continue
        cp -a "$f" "$dest/" 2>/dev/null || true
    done
    # Drop gdb python helper if present (large / useless on target)
    rm -f "$dest"/libstdc++.so*-gdb.py 2>/dev/null || true
    if [ -e "$dest/libstdc++.so.6" ] || ls "$dest"/libstdc++.so.6* >/dev/null 2>&1; then
        echo "staged C++ runtime into $dest (libstdc++/libgcc_s)" >&2
    else
        echo "ERROR: libstdc++.so.6 missing — nova_main will not start" >&2
        return 1
    fi
}

# Drop unused platform samples so usr.sqsh4 fits 16MB NOR APP after adding fb/mmc/C++ deps.
prune_usr_modules_for_nova()
{
    local dest="$1/modules"
    [ -d "$dest" ] || return 0
    # Dual-system FASTSYS is separate image; big-kernel usr 不需要 ak_quick_start.ko
    rm -f "$dest"/ak_quick_start.ko
    # Nova ACTCAM: only OV8856 (+ FP5510 VCM). Other sensor kos are dead weight.
    find "$dest" -maxdepth 1 -type f -name 'sensor_*.ko' ! -name 'sensor_ov8856.ko' -delete 2>/dev/null || true
    # No onboard Ethernet / USB-host / codec / motor on this product flash image
    rm -f "$dest"/ak_eth.ko \
          "$dest"/ak_hcd.ko \
          "$dest"/ak_motor.ko \
          "$dest"/ak_cs42l52.ko \
          "$dest"/ak_sc7i22.ko \
          "$dest"/ak_adc_key.ko \
          "$dest"/ak_ramdisk.ko \
          "$dest"/ak_dvfs.ko \
          "$dest"/ak_tsensor.ko \
          "$dest"/uinput.ko
    echo "pruned unused sensor/eth/host/misc kos under $dest" >&2
}

echo "fs image..." >&2
if [ "$CONFIG_CELESTIA_FASTSYS" = "y" ]; then
    if [ "$INSTALL_IPC_PACKED" = 0 ]; then
        cp "$IPC_MAIN_PATH" rootfs/usr/sbin/"$IPC_MAIN_NAME"
        chmod +x rootfs/usr/sbin/"$IPC_MAIN_NAME" 2>/dev/null || true
        # Drop the old ipc_home alias so the process name stays nova_main.
        rm -f rootfs/usr/sbin/ipc_home 2>/dev/null || true
    else
        rm -f rootfs/usr/sbin/"$IPC_MAIN_NAME" 2>/dev/null || true
        rm -f rootfs/usr/sbin/ipc_home 2>/dev/null || true
    fi
    stage_usr_kdeps rootfs/usr
    stage_usr_cxx_runtime rootfs/usr || exit 1
    prune_usr_modules_for_nova rootfs/usr
    # Settings→U 盘模式需要 MSC 栈；板子无 /lib/modules，必须进 usr/modules
    copy_usb_gadget_modules rootfs/usr/modules || \
        echo "warn: USB MSC modules incomplete — storage usb_msc will fail" >&2
    chmod_usr_scripts rootfs/usr
    strip_usr_tree rootfs/usr
    ensure_flash_osd_assets rootfs/usr
    if [ -d "$INSTALL_STAGE_DIR" ] && [ -f "$INSTALL_EXCLUDE_FILE" ]; then
        echo "build usr.sqsh4 with exclude file: $INSTALL_EXCLUDE_FILE" >&2
        ./mksquashfs rootfs/usr usr.sqsh4 -noappend -comp xz -ef "$INSTALL_EXCLUDE_FILE"
    else
        ./mksquashfs rootfs/usr usr.sqsh4 -noappend -comp xz
    fi
elif [ "$CONFIG_SYS_BOOT_MODE" = "FAST" ]; then
    mkdir -p tmpfs_usr
    cp -af rootfs/usr/* tmpfs_usr
    rm -rf tmpfs_usr/modules/*.ko
    rm -rf tmpfs_usr/bin/*_sample
    rm -rf tmpfs_usr/lib/*.so
    rm -rf tmpfs_usr/sbin/*.sh
    rm -rf tmpfs_usr/sbin/yolov5n_v1_640
    rm -rf tmpfs_usr/sbin/test_random_mobilenetsoftmaxcrydet_opt
    rm -rf tmpfs_usr/sbin/upperbody640_opt

    cp scripts/others/main.sh tmpfs_usr/sbin/
    cp rootfs/usr/sbin/service.sh tmpfs_usr/sbin/

    cp rootfs/usr/modules/ak_mci.ko tmpfs_usr/modules/
    cp rootfs/lib/modules/5.10.111/kernel/drivers/mmc/core/* tmpfs_usr/modules/
    cp rootfs/lib/modules/5.10.111/kernel/fs/exfat/* tmpfs_usr/modules/
    cp rootfs/usr/modules/ak_rtc.ko tmpfs_usr/modules/
    cp rootfs/usr/modules/ak_efuse.ko tmpfs_usr/modules/
    cp rootfs/usr/modules/ak_eth.ko tmpfs_usr/modules/

    copy_usb_gadget_modules tmpfs_usr/modules

    strip_usr_tree tmpfs_usr
    ensure_flash_osd_assets tmpfs_usr
    if [ -d "$INSTALL_STAGE_DIR" ] && [ -f "$INSTALL_EXCLUDE_FILE" ]; then
        echo "build usr.sqsh4 with exclude file: $INSTALL_EXCLUDE_FILE" >&2
        ./mksquashfs tmpfs_usr usr.sqsh4 -noappend -comp xz -ef "$INSTALL_EXCLUDE_FILE"
    else
        ./mksquashfs tmpfs_usr usr.sqsh4 -noappend -comp xz
    fi
    rm -rf tmpfs_usr
else
    # NORMAL boot: previously only platform ko in usr/modules; add USB MSC/UVC gadget stack
    copy_usb_gadget_modules rootfs/usr/modules

    strip_usr_tree rootfs/usr
    ensure_flash_osd_assets rootfs/usr
    if [ -d "$INSTALL_STAGE_DIR" ] && [ -f "$INSTALL_EXCLUDE_FILE" ]; then
        echo "build usr.sqsh4 with exclude file: $INSTALL_EXCLUDE_FILE" >&2
        ./mksquashfs rootfs/usr usr.sqsh4 -noappend -comp xz -ef "$INSTALL_EXCLUDE_FILE"
    else
        ./mksquashfs rootfs/usr usr.sqsh4 -noappend -comp xz
    fi
fi

rm -rf tmpfs
