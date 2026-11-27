#!/bin/sh
# V3.00 romfs: fb.ko lives in /usr/modules (no full /lib/modules tree).

install()
{
	insmod /usr/modules/fb.ko 2>/dev/null \
		|| insmod /lib/modules/5.10.111/kernel/drivers/video/fbdev/core/fb.ko
	insmod /usr/modules/ak_lcd.ko
}

uninstall()
{
	rmmod ak_lcd 2>/dev/null || rmmod /usr/modules/ak_lcd.ko 2>/dev/null || true
	rmmod fb 2>/dev/null || true
}

usage()
{
	echo "usage :"
	echo "    ./lcd.sh <install/uninstall>"
	echo "    default : install"
}

if test $# -gt 1 ; then
	usage
elif test $# -eq 0 ; then
	install
elif test $# -eq 1 ; then
	if test $1 = "install" ; then
		install
	elif test $1 = "uninstall" ; then
		uninstall
	else
		usage
	fi
fi
