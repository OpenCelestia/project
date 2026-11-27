#!/bin/sh
# Nova: replace SDK quickstart_ipc placeholder. service.sh -> this file.
echo "Run /etc/config/app.sh -> app_01_start.sh"
if [ -f /etc/config/app_01_start.sh ]; then
	exec /bin/sh /etc/config/app_01_start.sh
fi
echo "[app.sh] ERROR: /etc/config/app_01_start.sh missing"
exit 1
