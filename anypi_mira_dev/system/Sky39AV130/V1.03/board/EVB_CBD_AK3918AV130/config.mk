# Sky39AV130 V1.03 board overlay. Replaces the extracted SDK config.mk.
# Wi-Fi module: SDK driver libdrv_wifi_atbm6012bx.a
# Aligned with vendor V1.03 config.mk defaults (2026-12 boot-debug):
# OS=aos, DEBUG=y, FAST_LAUNCH=y, KERNEL_POST_LOAD=y, XIP/DDR_16M/32M=n,
# CPU_CODE_MODE=arm, REENT_SMALL=y, ROMFS_COMPRESS=n, USE_LZ4=n.
CONFIG_OS_NAME=aos
CONFIG_DEBUG_OPTION=y
CONFIG_FAST_LAUNCH=y
CONFIG_KERNEL_POST_LOAD=y
CONFIG_SECURE_BOOT=n
# Mira deviation from vendor default (n): uncompressed root.romfs is 3.50MB and
# overflows the 3.35MB ROOTFS partition; compression is V1.01-proven sizing.
CONFIG_ROMFS_COMPRESS=y
CONFIG_USE_LZ4=y
CONFIG_USE_LZMA=n
# Mira deviation from vendor default (empty): the vendor uspace packing is
# skipped (MIRA_SKIP_SDK_USPACE_LIBS); USER_ELF keeps the rootfs naming wired.
CONFIG_USER_ELF=user.strip.elf

CONFIG_CHIP_SERIES=AK3918AV130
CONFIG_WIFI_TYPE=atbm6012bx
CONFIG_CIS_TYPE=sc1346
CONFIG_DRIVER_FILE=anyka_ak3918av130_driver_all_defconfig
CONFIG_KERNEL_FILE=anyka_ak3918av130_defconfig
CONFIG_FLASH_TYPE=NOR
# U-Boot DEVICE_TREE only: must exist under os/uboot/arch/arm/dts/ (not os/dtc).
# Kernel DTB flashed at boot: burntool uses EVB_CBDM_AK3918AV130N_V1.0.0.dtb from image/.
# Hardware stays on the V1.01-proven board config (atbm6012bx / sc1346), so the
# uboot dts keeps the V1.01 suffix-less variant (still shipped in V1.03 uboot).
CONFIG_DTB_NAME=EVB_CBD_AK3918AV130_V1.0.0

# Vendor default (reent-small toolchain declaration + build consistency check).
CONFIG_REENT_SMALL=y
export CONFIG_REENT_SMALL

# V1.03 ships dep_lib / lib_isa / driver_isa as arm/thumb sets; auto_build.sh
# flattens them by CONFIG_CPU_CODE_MODE (build_soc_system.sh mirrors this).
# Vendor default is thumb; mirror the vendor config.mk default (arm) here so
# the mira Makefile picks the same ISA set.
CONFIG_CPU_CODE_MODE=arm

CONFIG_TOOLCHAIN_PATH=/opt/arm-aos-eabi-reentsmall
CONFIG_KERNEL_DIR=`pwd`//os/kernel
CONFIG_UBOOT_DIR=`pwd`//os/uboot
CONFIG_TOP_DIR=`pwd`/
CONFIG_KERNEL_INC=`pwd`//platform/include/alios
CONFIG_IMAGE_OUTPUT_DIR=`pwd`//image
