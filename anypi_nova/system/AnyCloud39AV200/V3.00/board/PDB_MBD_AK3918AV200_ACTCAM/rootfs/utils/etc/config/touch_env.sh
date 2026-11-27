#!/bin/sh
# 触摸运行环境（板级）：由 /etc/config/app_01_start.sh 以 ". source" 方式调用，
# 必须在同一个 shell 里 source —— 本脚本 export 的 TSLIB_TSDEVICE 供桌面 HAL 使用。
#
# 从 emu 应用包里的 pad/touch_daemon_start.sh 迁出（2026-11-18）：
# 桌面启动不应反向依赖 /mnt/install/apps/emu 下的文件，emu 卸载/换包不应影响开机触摸。

# 日志防洪：/tmp 是 tmpfs（约 48MB），ipc_main.log 异常刷屏会吃光内存盘并拖垮整机；
# 每次桌面启动超过 2MB 就截断。
[ -f /tmp/ipc_main.log ] && [ "$(wc -c < /tmp/ipc_main.log)" -gt 2000000 ] && : > /tmp/ipc_main.log

# CPU 时钟哨兵：默认关闭。旧 busy-loop 在本板上实测 ~7.3s，会把 nova_main
# 启动拖到 12s+。需要诊断时：TOUCH_CLK_BENCH=1；需要半频热重启：再加
# TOUCH_CLK_WARM_REBOOT=1。
MARK=/etc/config/.clk_slow
if [ "${TOUCH_CLK_BENCH:-0}" = "1" ]; then
	e0=$(cut -d' ' -f1 /proc/uptime)
	i=0
	while [ $i -lt 20000 ]; do i=$((i+1)); done
	e1=$(cut -d' ' -f1 /proc/uptime)
	us=$(awk -v a="$e0" -v b="$e1" 'BEGIN{printf "%d", (b-a)*1000000}')
	echo "[touch] clk bench: ${us}us" >> /tmp/clk_bench.log
	if [ "$us" -gt 1100000 ]; then
		if [ "${TOUCH_CLK_WARM_REBOOT:-0}" = "1" ] && [ ! -f "$MARK" ]; then
			touch "$MARK"
			sync
			echo "[touch] slow clock (${us}us) -> warm reboot to restore"
			reboot -f
			sleep 5
		fi
		echo "[touch] WARN: slow clock (${us}us), continue without reboot"
	else
		rm -f "$MARK"
	fi
fi

# GT911 唤醒：app_01_start.sh 若已做过一次，设 TOUCH_GT911_WOKEN=1 跳过，
# 避免重复 0.5s 脉冲把启动再拖慢一截。
G911_GPIO=${G911_WAKE_GPIO:-10}
if [ "${TOUCH_GT911_WOKEN:-0}" != "1" ]; then
	if [ ! -e /sys/class/gpio/gpio$G911_GPIO ]; then
		echo $G911_GPIO > /sys/class/gpio/export 2>/dev/null
	fi
	echo out > /sys/class/gpio/gpio$G911_GPIO/direction 2>/dev/null
	echo 1 > /sys/class/gpio/gpio$G911_GPIO/value 2>/dev/null
	usleep 200000 2>/dev/null || sleep 0.2
	echo in > /sys/class/gpio/gpio$G911_GPIO/direction 2>/dev/null
	usleep 300000 2>/dev/null || sleep 0.3
fi

# 等内核 goodix 驱动的设备节点（通常已就绪）。
# 桌面 HAL 的 hw_touch_open 会 access(TSLIB_TSDEVICE)，文件不存在就直接放弃。
n=0
while ! grep -q "Goodix Capacitive TouchScreen" /proc/bus/input/devices 2>/dev/null && [ $n -lt 50 ]; do
	usleep 100000 2>/dev/null || sleep 1
	n=$((n+1))
done
if grep -q "Goodix Capacitive TouchScreen" /proc/bus/input/devices 2>/dev/null; then
	node=$(awk '/Goodix Capacitive TouchScreen/{f=1;next} f && /Handlers/{match($0,/event[0-9]+/); print substr($0,RSTART,RLENGTH); exit}' /proc/bus/input/devices)
	if [ -n "$node" ]; then
		export TSLIB_TSDEVICE="/dev/input/$node"
		echo "[touch] goodix node: $node"
	fi
fi
[ -n "$TSLIB_TSDEVICE" ] || echo "[touch] WARN: goodix node not found, HAL fallback: name scan / event0"
