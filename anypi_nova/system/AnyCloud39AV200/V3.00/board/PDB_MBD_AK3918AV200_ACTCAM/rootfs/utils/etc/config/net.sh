#!/bin/sh
# ACTCAM has no Ethernet PHY; WiFi is brought up by wifi_driver.sh / app path.
# Keep this as a no-op so SDK hooks that source net.sh do not insmod ak_eth.ko.
echo "net.sh: skip ak_eth (ACTCAM WiFi-only)"
uptime
