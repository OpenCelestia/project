#!/bin/sh
# Fastsys Home-first boot (V3.00):
#   lcd + backlight + ak_ipu → exec nova_main immediately.
#   SD / GT911 / camera / WiFi / pcm / npu run in background (reparented after exec).
#
# Critical path only needs /dev/fb0 + IPU. Apps/model on SD are not required for Home.

export TSLIB_CONFFILE=/etc/config/ts.rgb.conf
export TSLIB_CALIBFILE=/etc/config/ts_calibrate.rgb.conf
export TSLIB_PLUGINDIR=/usr/lib/ts
# Default; bg GT911 may refine node — HAL also scans Goodix by name.
[ -n "$TSLIB_TSDEVICE" ] || export TSLIB_TSDEVICE=/dev/input/event0
export TSLIB_CONSOLEDEVICE=none
export TZ="${TZ:-CST-8}"

export LD_LIBRARY_PATH=/usr/lib:/lib:/mnt/install/apps/volc_engine/lib:/mnt/install/lib:/mnt/install:$LD_LIBRARY_PATH
export PATH=/usr/sbin:/usr/bin:/sbin:/bin:/mnt/install:$PATH

# ---- Critical path: display + IPU, then nova_main ----
pidof telnetd >/dev/null 2>&1 || telnetd

# Vendor tslib conf forces a busy-poll path; remove so HAL uses raw evdev.
rm -f /etc/config/ts.rgb.conf

/bin/sh /usr/sbin/lcd.sh

echo 3 > /sys/class/gpio/export 2>/dev/null
echo out > /sys/class/gpio/gpio3/direction 2>/dev/null
echo 1 > /sys/class/gpio/gpio3/value 2>/dev/null

insmod /usr/modules/ak_ipu.ko

# Do not block start_ipc_main on SD — mount runs in background below.
export START_IPC_SKIP_MOUNT=1

# ---- Everything else in background (continues after exec) ----
(
	# MMC + SD local mount (overlapped with nova_main ld.so / Home)
	insmod /usr/modules/firmware_class.ko path=/mnt/install/model/ 2>/dev/null \
		|| insmod /lib/modules/5.10.111/kernel/drivers/base/firmware_loader/firmware_class.ko path=/mnt/install/model/ 2>/dev/null \
		|| true
	insmod /usr/modules/mmc_core.ko 2>/dev/null || modprobe mmc_core 2>/dev/null || true
	insmod /usr/modules/mmc_block.ko 2>/dev/null || modprobe mmc_block 2>/dev/null || true
	insmod /usr/modules/nls_cp437.ko 2>/dev/null || true
	insmod /usr/modules/nls_iso8859-1.ko 2>/dev/null || true
	if ! lsmod | grep -q ak_mci; then
		insmod /usr/modules/ak_mci.ko
	fi

	if [ -f /usr/sbin/storage_mode_switch.sh ]; then
		/bin/sh /usr/sbin/storage_mode_switch.sh boot
	elif [ -f /usr/sbin/usb_udc.sh ]; then
		/bin/sh /usr/sbin/usb_udc.sh uninstall
		if [ -f /usr/sbin/mount_install.sh ]; then
			. /usr/sbin/mount_install.sh mount
		fi
	fi

	if [ -d /sys/module/firmware_class/parameters/path ]; then
		echo -n "/mnt/install/model/" > /sys/module/firmware_class/parameters/path
	fi

	# GT911 wake (hardware); nova_main already running with event0 fallback.
	G911_GPIO=10
	[ -e /sys/class/gpio/gpio$G911_GPIO ] || echo $G911_GPIO > /sys/class/gpio/export 2>/dev/null
	echo out > /sys/class/gpio/gpio$G911_GPIO/direction 2>/dev/null
	echo 1 > /sys/class/gpio/gpio$G911_GPIO/value 2>/dev/null
	usleep 200000 2>/dev/null || sleep 0.2
	echo in > /sys/class/gpio/gpio$G911_GPIO/direction 2>/dev/null
	usleep 300000 2>/dev/null || sleep 0.3
	echo $G911_GPIO > /sys/class/gpio/unexport 2>/dev/null
	export TOUCH_GT911_WOKEN=1
	if [ -f /etc/config/touch_env.sh ]; then
		. /etc/config/touch_env.sh
	fi

	/bin/sh /usr/sbin/imu_driver.sh 2>/dev/null || true

	# After Home first frame: camera → WiFi → pcm/npu
	i=0
	while [ "$i" -lt 30 ]; do
		if [ -f /tmp/ipc_gui_ready ]; then
			break
		fi
		sleep 1
		i=$((i + 1))
	done
	sleep 1
	/bin/sh /usr/sbin/ov8856.sh
	insmod /usr/modules/ak_venc_adapter.ko 2>/dev/null
	insmod /usr/modules/ak_venc_bridge.ko 2>/dev/null
	i=0
	while [ "$i" -lt 50 ]; do
		if [ -e /dev/vicap-0-0-0 ]; then
			usleep 500000 2>/dev/null || sleep 0.5
			touch /tmp/camera_ready 2>/dev/null || true
			break
		fi
		usleep 100000 2>/dev/null || sleep 0.1
		i=$((i + 1))
	done
	if [ ! -e /dev/vicap-0-0-0 ]; then
		echo "camera: WARN /dev/vicap-0-0-0 missing after ov8856.sh" >&2
		lsmod | grep -E 'ak_vi|ov8856|vicap|fp5510|ak_isp|ak_pp' >&2 || true
	fi
	if [ -x /usr/sbin/wifi_driver.sh ]; then
		/bin/sh /usr/sbin/wifi_driver.sh sta
	else
		/bin/sh /usr/sbin/tf_card.sh
	fi
	insmod /usr/modules/ak_pcm.ko
	insmod /usr/modules/ak_npu.ko
) &

uptime
exec /bin/sh /usr/sbin/start_ipc_main.sh
