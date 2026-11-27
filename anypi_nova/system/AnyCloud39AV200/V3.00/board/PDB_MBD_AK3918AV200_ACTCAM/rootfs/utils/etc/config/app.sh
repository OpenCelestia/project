#!/bin/sh
# V3.00 SDK 默认 app.sh 只是占位 echo；Nova 在此切入板级启动链。
# 由 /usr/sbin/service.sh -> /etc/config/app.sh 调用（CONFIG=jffs2，可写）。
echo "Run /etc/config/app.sh -> app_01_start.sh"
# jffs2 打包常丢 +x；用 sh 执行，不依赖可执行位
if [ -f /etc/config/app_01_start.sh ]; then
	exec /bin/sh /etc/config/app_01_start.sh
fi
echo "[app.sh] ERROR: /etc/config/app_01_start.sh missing"
exit 1
