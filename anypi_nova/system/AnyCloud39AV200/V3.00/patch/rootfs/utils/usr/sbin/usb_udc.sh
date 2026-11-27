#!/bin/sh
# USB gadget mass-storage (export SD to PC). Mutually exclusive with local /mnt mount.
# Pair with mount_install.sh:
#   usb_udc.sh uninstall  ->  mount_install.sh mount
#   mount_install.sh umount  ->  usb_udc.sh install
#
# Behaviour = V1.04 (proven stable for a long time):
#   uninstall: clear LUN -> rmmod g_mass_storage stack -> PC loses the disk
#   install:   load modules + bind mmc block
#
# V3 difference vs V1.04 is only HOW modules are loaded (no /lib/modules tree):
# always insmod from /usr/modules. Uninstall semantics match V1.04.

SD_MOUNT=/mnt
INSTALL_MOUNT=/mnt/install
MODDIR=/usr/modules

log()
{
	echo "[usb_udc] $*"
}

is_mounted()
{
	mount | grep -q " on $1 "
}

is_sd_mounted_local()
{
	is_mounted "$SD_MOUNT" || is_mounted "$INSTALL_MOUNT"
}

mod_loaded()
{
	lsmod 2>/dev/null | awk -v n="$1" '$1 == n { found=1 } END { exit found ? 0 : 1 }'
}

insmod_usr()
{
	local ko=$1
	local name=$2
	if mod_loaded "$name"; then
		return 0
	fi
	if [ ! -f "$MODDIR/$ko" ]; then
		log "ERROR: missing $MODDIR/$ko"
		return 1
	fi
	if ! insmod "$MODDIR/$ko"; then
		log "ERROR: insmod $ko failed"
		return 1
	fi
	return 0
}

pick_sd_block()
{
	if [ -e /dev/mmcblk1p1 ]; then
		echo /dev/mmcblk1p1
	elif [ -e /dev/mmcblk1 ]; then
		echo /dev/mmcblk1
	elif [ -e /dev/mmcblk0p1 ]; then
		echo /dev/mmcblk0p1
	elif [ -e /dev/mmcblk0 ]; then
		echo /dev/mmcblk0
	else
		echo ""
	fi
}

install()
{
	dev=""

	if is_sd_mounted_local; then
		log "ERROR: $SD_MOUNT or $INSTALL_MOUNT is mounted"
		log "       umount SD first: . /usr/sbin/mount_install.sh umount_usb"
		return 1
	fi

	if mod_loaded g_mass_storage; then
		log "g_mass_storage already loaded"
		return 0
	fi

	dev=`pick_sd_block`
	if [ -z "$dev" ]; then
		log "ERROR: no mmc block device for USB MSC"
		return 1
	fi

	# Same dependency order as V1.04 modprobe chain; V3 must insmod from /usr/modules.
	# configfs is pulled by modprobe on V1.04; on V3 load it explicitly if present.
	insmod_usr usb-common.ko usb_common || return 1
	insmod_usr udc-core.ko udc_core || return 1
	insmod_usr ak_udc.ko ak_udc || return 1
	insmod_usr configfs.ko configfs || true
	insmod_usr libcomposite.ko libcomposite || return 1
	insmod_usr usb_f_mass_storage.ko usb_f_mass_storage || return 1


	if ! insmod "$MODDIR/g_mass_storage.ko" file="$dev" stall=0 removable=1; then
		log "ERROR: g_mass_storage load failed"
		uninstall
		return 1
	fi

	if ! mod_loaded g_mass_storage; then
		log "ERROR: g_mass_storage load failed"
		return 1
	fi

	log "USB mass-storage installed (fw=usb_udc_v104style)"
	return 0
}

# V1.04 uninstall: soft-release LUN, then rmmod the MSC stack so the PC disk
# disappears and mmcblk can be remounted locally.
uninstall()
{
	if ! mod_loaded g_mass_storage; then
		return 0
	fi

	log "uninstall begin (fw=usb_udc_v104style)"

	# Soft-release lun file before rmmod — host still mounting the volume
	# makes modprobe -r / rmmod hang the whole SoC (same note as V1.04).
	if [ -e /sys/module/g_mass_storage/parameters/file ]; then
		echo "" > /sys/module/g_mass_storage/parameters/file 2>/dev/null || true
		sleep 1
	fi

	if mod_loaded g_mass_storage; then
		rmmod g_mass_storage 2>/dev/null || modprobe -r g_mass_storage 2>/dev/null || true
	fi
	if mod_loaded usb_f_mass_storage; then
		rmmod usb_f_mass_storage 2>/dev/null || modprobe -r usb_f_mass_storage 2>/dev/null || true
	fi
	if mod_loaded libcomposite; then
		rmmod libcomposite 2>/dev/null || modprobe -r libcomposite 2>/dev/null || true
	fi

	# Only rmmod UDC after gadget functions are gone; otherwise can hard-lock.
	if ! mod_loaded g_mass_storage && ! mod_loaded usb_f_mass_storage; then
		if mod_loaded ak_udc; then
			rmmod ak_udc 2>/dev/null || true
		fi
		rmmod udc_core 2>/dev/null || modprobe -r udc-core 2>/dev/null || true
		rmmod usb_common 2>/dev/null || modprobe -r usb-common 2>/dev/null || true
	fi

	if mod_loaded g_mass_storage; then
		log "WARN: g_mass_storage still loaded (eject USB on PC and retry)"
		return 1
	fi

	# mmcblk1 may not be openable immediately after gadget teardown.
	sleep 1

	log "USB mass-storage uninstalled (fw=usb_udc_v104style)"
	return 0
}

usage()
{
	echo "Usage: $0 <install|uninstall>"
	echo "       install    Export SD via USB (requires /mnt umounted)"
	echo "       uninstall  Stop USB MSC (required before mount_install.sh mount)"
	echo "       default: install"
}

main()
{
	MODE=$1
	if [ -z "$MODE" ]; then
		MODE=install
	fi

	case "$MODE" in
	install)
		install
		;;
	uninstall|release)
		uninstall
		;;
	*)
		usage
		return 1
		;;
	esac
}

main "$@"
