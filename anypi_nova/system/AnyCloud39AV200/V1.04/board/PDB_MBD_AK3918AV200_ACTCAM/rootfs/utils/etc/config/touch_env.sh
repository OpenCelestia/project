#!/bin/sh
# 触摸运行环境（板级）：由 /etc/config/app_01_start.sh 以 ". source" 方式调用，
# 必须在同一个 shell 里 source —— 本脚本 export 的 TSLIB_TSDEVICE 供桌面 HAL 使用。
#
# 从 emu 应用包里的 pad/touch_daemon_start.sh 迁出（2026-11-18）：
# 桌面启动不应反向依赖 /mnt/install/apps/emu 下的文件，emu 卸载/换包不应影响开机触摸。
# 内容与原脚本逐段一致（日志防洪、CPU 半频哨兵、GT911 唤醒、节点解析），
# 唯一删除的是 uinput 的 insmod —— 它已归 /usr/modules，由 emu 进出时
# pad/pad_modules.sh 负责 ensure/release。

# 日志防洪：/tmp 是 tmpfs（约 48MB），ipc_main.log 异常刷屏会吃光内存盘并拖垮整机；
# 每次桌面启动超过 2MB 就截断。
[ -f /tmp/ipc_main.log ] && [ "$(wc -c < /tmp/ipc_main.log)" -gt 2000000 ] && : > /tmp/ipc_main.log

# CPU 时钟哨兵：冷启动（断电重上电）后偶发落在半频档，GBA 满载卡顿、掉速
# （实测 9.4ms/帧 -> 19.6ms/帧），一次热重启可恢复全频。基准超阈值且本次上电
# 尚未重启过 -> 自动热重启；重启后仍慢则降级启动，不做重启循环。
# 快态基线约 760ms / 20k 次（2026-09-13 板上实测），阈值 1.1s 约 1.45x。
MARK=/etc/config/.clk_slow
e0=$(cut -d' ' -f1 /proc/uptime)
i=0
while [ $i -lt 20000 ]; do i=$((i+1)); done
e1=$(cut -d' ' -f1 /proc/uptime)
us=$(awk -v a="$e0" -v b="$e1" 'BEGIN{printf "%d", (b-a)*1000000}')
echo "[touch] clk bench: ${us}us" >> /tmp/clk_bench.log
if [ "$us" -gt 1100000 ]; then
    if [ ! -f "$MARK" ]; then
        touch "$MARK"
        sync
        echo "[touch] slow clock (${us}us) -> warm reboot to restore"
        # reboot -f：立即重启，不给 init 收尾窗口。裸 reboot 是异步的 —— 脚本会继续
        # 拉起桌面/驱动栈，init 几秒后才处理重启请求，关机序列会切进 ATBM6162 的
        # SDIO 探测（固件阶段要数秒），厂商驱动的错误清理路径
        # atbm_sdio_xmit_deinit 解引用 NULL，直接在 softirq 里 panic
        # （11-09 板上 .133 冷启动复现，二次启动自愈）。-f 跳过 umount/SIGTERM；
        # 标记文件已 sync，jffs2 日志能安全吸收。sleep 作为 -f 未生效时的兜底。
        reboot -f
        sleep 5
    fi
    echo "[touch] WARN: slow clock persists after reboot (${us}us)"
else
    rm -f "$MARK"
fi

# GT911 唤醒：旧 rootfs 的 ts_gt9xx insmod 会把 IC 置睡（睡眠态配置区全 0、
# 不扫描、无中断）。用 INT（GPIO10）拉高 200ms + 0.3s 恢复脉冲唤醒；内核
# goodix 驱动没有占这个脚，走 sysfs 安全。
G911_GPIO=${G911_WAKE_GPIO:-10}
if [ ! -e /sys/class/gpio/gpio$G911_GPIO ]; then
    echo $G911_GPIO > /sys/class/gpio/export 2>/dev/null
fi
echo out > /sys/class/gpio/gpio$G911_GPIO/direction 2>/dev/null
echo 1 > /sys/class/gpio/gpio$G911_GPIO/value 2>/dev/null
usleep 200000 2>/dev/null || sleep 0.2
echo in > /sys/class/gpio/gpio$G911_GPIO/direction 2>/dev/null
usleep 300000 2>/dev/null || sleep 0.3

# 等内核 goodix 驱动的设备节点（i2c2 由 ak_i2c.ko 注册后驱动才探测，通常已就绪）。
# 桌面 HAL 的 hw_touch_open 会 access(TSLIB_TSDEVICE)，文件不存在就直接放弃 ——
# 必须等节点出现再放 ipc_main 往下走。
n=0
while ! grep -q "Goodix Capacitive TouchScreen" /proc/bus/input/devices 2>/dev/null && [ $n -lt 50 ]; do
    usleep 100000 2>/dev/null || sleep 1
    n=$((n+1))
done
if grep -q "Goodix Capacitive TouchScreen" /proc/bus/input/devices 2>/dev/null; then
    # 节点号会漂移（手柄 uinput 可能占 0），按名字动态解析，不写死
    node=$(awk '/Goodix Capacitive TouchScreen/{f=1;next} f && /Handlers/{match($0,/event[0-9]+/); print substr($0,RSTART,RLENGTH); exit}' /proc/bus/input/devices)
    if [ -n "$node" ]; then
        export TSLIB_TSDEVICE="/dev/input/$node"
        echo "[touch] goodix node: $node"
    fi
fi
[ -n "$TSLIB_TSDEVICE" ] || echo "[touch] WARN: goodix node not found, HAL fallback: name scan / event0"
