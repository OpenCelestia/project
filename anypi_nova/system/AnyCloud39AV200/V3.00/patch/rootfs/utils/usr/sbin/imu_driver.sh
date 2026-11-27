#!/bin/sh
# SC7U22 IMU bring-up: GPIO bit-bang I2C (SDA=IO18 SCL=IO17).
# Hardware I2C2 pads belong to GT911 touch (IO53/54) — the IMU must NOT be
# instantiated on i2c-2. The bit-bang adapter is found by its name
# "ak-gpio-i2c" (bus number is dynamic). Idempotent: safe to re-run.

insmod_if_absent()
{
	ko="$1"
	shift
	if [ ! -f "$ko" ]; then
		echo "imu: missing $ko" >&2
		return 1
	fi
	base=`basename "$ko" .ko`
	if lsmod | grep -q "^${base} "; then
		return 0
	fi
	if ! insmod "$ko" "$@"; then
		echo "imu: insmod failed: $ko $*" >&2
		return 1
	fi
	return 0
}

install()
{
	# load order matters: algo-bit -> gpio adapter -> IMU driver
	insmod_if_absent /usr/modules/i2c-algo-bit.ko || return 1
	insmod_if_absent /usr/modules/ak_gpio_i2c.ko sda_pin=18 scl_pin=17 || return 1
	insmod_if_absent /usr/modules/ak_sc7u22.ko || return 1

	# find the bit-bang adapter by name (bus number is dynamic)
	bus=`grep -l '^ak-gpio-i2c$' /sys/bus/i2c/devices/i2c-*/name 2>/dev/null | head -n 1 | sed 's:.*/i2c-\([0-9]*\)/name:\1:'`
	if [ -z "$bus" ]; then
		echo "imu: ak-gpio-i2c adapter not found" >&2
		return 1
	fi
	# new_device instances are persistent; skip if the client already exists
	if [ ! -e "/sys/bus/i2c/devices/${bus}-0019" ]; then
		if ! echo sc7i22 0x19 > "/sys/bus/i2c/devices/i2c-${bus}/new_device"; then
			echo "imu: new_device failed on i2c-${bus}" >&2
			return 1
		fi
	fi
	return 0
}

if test $# -gt 1 ; then
	echo "usage: $0 [install]" >&2
elif test $# -eq 0 ; then
	install
elif test $1 = "install" ; then
	install
else
	echo "usage: $0 [install]" >&2
fi
