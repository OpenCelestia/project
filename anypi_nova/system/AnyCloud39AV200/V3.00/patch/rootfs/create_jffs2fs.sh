#!/bin/sh
# Ensure boot scripts are executable before packing CONFIG (jffs2).
find rootfs/etc/config -type f \( -name '*.sh' -o -name 'app*' \) -exec chmod +x {} + 2>/dev/null || true
chmod +x rootfs/etc/config/app.sh rootfs/etc/config/app_01_start.sh rootfs/etc/config/app_02_load.sh 2>/dev/null || true

./mkfs.jffs2 -d rootfs/etc/config -s 256 -e 4096 -m none -o usr.jffs2
#./mkfs.jffs2 -d rootfs/tmp/data -s 256 -e 4096 -m none -o data.jffs2
