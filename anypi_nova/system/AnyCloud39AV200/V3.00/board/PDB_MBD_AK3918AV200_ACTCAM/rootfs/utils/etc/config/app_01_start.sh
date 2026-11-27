#!/bin/sh
# Core runtime on /usr; SD install holds other apps + model.
export TSLIB_CONFFILE=/etc/config/ts.rgb.conf
export TSLIB_CALIBFILE=/etc/config/ts_calibrate.rgb.conf
export TSLIB_PLUGINDIR=/usr/lib/ts
# GT911 由内建 goodix 驱动接管（中断式）；节点号会漂移，仅兜底 event0
[ -n "$TSLIB_TSDEVICE" ] || export TSLIB_TSDEVICE=/dev/input/event0
export TSLIB_CONSOLEDEVICE=none
# POSIX: CST-8 = China Standard Time (UTC+8). Used by log_info / OSD / UI localtime.
export TZ="${TZ:-CST-8}"

# OSD font / tips: real files on flash at /usr/gui/font/ak_font_16.bin and /usr/tips.

export LD_LIBRARY_PATH=/usr/lib:/lib:/mnt/install/apps/volc_engine/lib:/mnt/install/lib:/mnt/install:$LD_LIBRARY_PATH
export PATH=/usr/sbin:/usr/bin:/sbin:/bin:/mnt/install:$PATH

# 调试通道：尽早启动 telnetd（root 空密码，仅开发调试用，量产固件需移除）
pidof telnetd >/dev/null 2>&1 || telnetd

# V3.00 romfs 无完整 /lib/modules 树；依赖 ko 统一放 /usr/modules
insmod /usr/modules/firmware_class.ko path=/mnt/install/model/ 2>/dev/null \
	|| insmod /lib/modules/5.10.111/kernel/drivers/base/firmware_loader/firmware_class.ko path=/mnt/install/model/ 2>/dev/null \
	|| true

insmod /usr/modules/mmc_core.ko 2>/dev/null || modprobe mmc_core 2>/dev/null || true
insmod /usr/modules/mmc_block.ko 2>/dev/null || modprobe mmc_block 2>/dev/null || true
# FAT on SD needs NLS codepage (otherwise: codepage cp437 not found)
insmod /usr/modules/nls_cp437.ko 2>/dev/null || true
insmod /usr/modules/nls_iso8859-1.ko 2>/dev/null || true
if ! lsmod | grep -q ak_mci; then
	insmod /usr/modules/ak_mci.ko
fi

# squashfs 上脚本常无 +x，一律用 /bin/sh
if [ -f /usr/sbin/wifi_driver.sh ]; then
	/bin/sh /usr/sbin/wifi_driver.sh sta &
else
	/bin/sh /usr/sbin/tf_card.sh 2>/dev/null || true
fi

/bin/sh /usr/sbin/lcd.sh

echo 3 > /sys/class/gpio/export
echo out > /sys/class/gpio/gpio3/direction
echo 1 > /sys/class/gpio/gpio3/value

# IPU before camera: VI testpattern DMA was carving the same ION range the
# LVGL canvas later maps into (paddr overlap → WaitForDone forever, UI dead).
insmod /usr/modules/ak_ipu.ko

/bin/sh /usr/sbin/ov8856.sh
insmod /usr/modules/ak_venc_adapter.ko
insmod /usr/modules/ak_venc_bridge.ko
# 触摸为内核内建 goodix 驱动（中断式），无需 insmod
# SC7U22 IMU on GPIO bit-bang i2c (touch owns hardware i2c-2); background, not boot-critical
/bin/sh /usr/sbin/imu_driver.sh &
insmod /usr/modules/ak_pcm.ko
insmod /usr/modules/ak_npu.ko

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

uptime
echo "finish to init"
# ---- GT911 唤醒 + 触摸节点解析（NOR 自足版，空 SD NAND 板也能正常触摸）----
# GT911 上电因 INT 高复位进入睡眠态：配置区可读（probe 日志正常）但永不扫描、
# 永不发中断，必须在桌面启动前用 INT(GPIO10) 高脉冲 200ms 唤醒。2026-09-14 教训：
# 该逻辑原本只存在于 SD 卡 touch_daemon_start.sh（由人工 wrapper 调用），整片
# 烧录/空 SD 板上链路即断、触摸全死——故 NOR 内的 app_01_start.sh 必须自带。
# 详见 docs/guide/gt911-touch-migration.md §10。
G911_GPIO=10
[ -e /sys/class/gpio/gpio$G911_GPIO ] || echo $G911_GPIO > /sys/class/gpio/export 2>/dev/null
echo out > /sys/class/gpio/gpio$G911_GPIO/direction 2>/dev/null
echo 1 > /sys/class/gpio/gpio$G911_GPIO/value 2>/dev/null
usleep 200000 2>/dev/null || sleep 0.2
echo in > /sys/class/gpio/gpio$G911_GPIO/direction 2>/dev/null
usleep 300000 2>/dev/null || sleep 0.3
echo $G911_GPIO > /sys/class/gpio/unexport 2>/dev/null
# 等内核 goodix 驱动注册 input 设备，动态解析节点（节点号会漂移，勿写死）
n=0
while ! grep -q "Goodix Capacitive TouchScreen" /proc/bus/input/devices 2>/dev/null && [ $n -lt 50 ]; do
    usleep 100000 2>/dev/null || sleep 1
    n=$((n+1))
done
node=$(awk '/Goodix Capacitive TouchScreen/{f=1;next} f && /Handlers/{match($0,/event[0-9]+/); print substr($0,RSTART,RLENGTH); exit}' /proc/bus/input/devices 2>/dev/null)
if [ -n "$node" ]; then
    export TSLIB_TSDEVICE="/dev/input/$node"
else
    export TSLIB_TSDEVICE=/dev/input/event0
fi
# 触摸运行环境（clk 半频哨兵 / GT911 唤醒 / 节点导出自检）在板级脚本里，
# 不再反向依赖 /mnt/install/apps/emu 下的文件 —— emu 换包/卸载不影响开机触摸。
if [ -f /etc/config/touch_env.sh ]; then
    . /etc/config/touch_env.sh
fi
exec /bin/sh /usr/sbin/start_ipc_main.sh
