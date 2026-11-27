#!/bin/sh
# Nova: always start board app chain. Use /bin/sh — jffs2 often lacks +x.
if [ -f /data/app_01_start.sh ]; then
	echo "/data/app_01_start.sh"
	exec /bin/sh /data/app_01_start.sh
elif [ -f /etc/config/app_01_start.sh ]; then
	echo "/etc/config/app_01_start.sh"
	exec /bin/sh /etc/config/app_01_start.sh
elif [ -f /etc/config/app.sh ]; then
	echo "/etc/config/app.sh"
	exec /bin/sh /etc/config/app.sh
fi
echo "[service.sh] ERROR: no app start script"
exit 1
