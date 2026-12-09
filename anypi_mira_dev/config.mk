# SPDX-License-Identifier: Apache-2.0
## anypi_mira_dev - EVB_CBD_AK3918AV130 / headless aos ipcamera (see docs/design/mira/anypi_mira.md)
## SoC: Sky39AV130 + V1.03 (V1.01 overlay kept; switch CONFIG_SOC_SDK_VERSION to roll back).
## Root must sync PDK system/Sky39AV130/$(CONFIG_SOC_SDK_VERSION)/.
CONFIG_SOC_PLATFORM = Sky39AV130
CONFIG_SOC_SDK_VERSION = V1.03
CONFIG_OS_NAME = aos
CONFIG_CHIP_SERIES = AK3918AV130
CONFIG_BOARD = EVB_CBD_AK3918AV130

############################################################
## Sky39AV130 V1.03 knobs (new in vendor config.mk; V1.01 ignores them).
## Board overlay replaces the vendor config.mk wholesale, so these are
## injected into the staged SDK config.mk by build_soc_system.sh.
## XIP/XIP_KERNEL: XIP memory compression (coexists with fast-launch).
## DDR_16M/DDR_32M: DDR capacity variant (mutually exclusive, NOR only;
##   needs the matching _16m/_32m dtb + env). Default n = 64M baseline.
## CPU_CODE_MODE: arm/thumb ISA set selection (dep_lib/lib_isa/driver_isa).
############################################################
CONFIG_XIP = n
CONFIG_XIP_KERNEL = n
CONFIG_DDR_16M = n
CONFIG_DDR_32M = n
CONFIG_CPU_CODE_MODE = arm

############################################################
## BLE (docs/architecture/ble_unified_nimble_bluez.md)
## aos ipcamera: no BLE product path.
############################################################
CONFIG_BLE_STACK = none
CONFIG_BLE_TRANSPORT = none

CONFIG_BOARD_SUPPORT_DMIC = n
CONFIG_BOARD_SUPPORT_LCD = n
CONFIG_CELESTIA_FASTSYS = n
CONFIG_APP_MAIN_ENTRY = y
CONFIG_APP_WEARABLE_DEVICE = n
CONFIG_APP_MAIN_TARGET = mira_main
CONFIG_APP_MAIN_DYNAMIC_CORE_SO = n
CONFIG_APP_CLOUD_TUYA = n
CONFIG_APP_CLOUD_VOLC = n
CONFIG_FW_RUNTIME_OTA_CLOUD_LINK = n
CONFIG_APP_RTSP = y
CONFIG_APP_NEBULA = y
CONFIG_APP_UVC = n
CONFIG_APP_WEATHER = n
# studio: PC sync tool daemon (TCP 7777); aos static image, file/reboot
# channels only (no fb/evdev/shell on mira) — see services/studio/src/studio.c
CONFIG_APP_STUDIO = y
CONFIG_APP_PACKAGES_TABLET = n
CONFIG_APP_PACKAGES_WEARABLE = n
CONFIG_APP_PACKAGES_IPCAMERA = y
CONFIG_APP_IPCAMERA_MIKE_CAM = n
CONFIG_APP_USB_MSC_SUPPORT = n
CONFIG_FW_SYSTEM = y
CONFIG_FW_RUNTIME_BOOTSTRAP = y
# Dev EVB: serial console ON so massboot/serial debugging works on-board.
CONFIG_FW_RUNTIME_CONSOLE = y
CONFIG_FW_RUNTIME_WATCHDOG = n
CONFIG_FW_RUNTIME_POWER_BUTTON = n
CONFIG_FW_MULTIMEDIA = y
CONFIG_FW_MULTIMEDIA_PLAY = n
CONFIG_FW_MULTIMEDIA_RECORD = y
CONFIG_FW_MULTIMEDIA_MEDIA_PLAYER = n
CONFIG_FW_MULTIMEDIA_STREAM_PLAYER = n
CONFIG_FW_MULTIMEDIA_BROADCAST = y
CONFIG_FW_MULTIMEDIA_CAMERA = y
CONFIG_FW_MULTIMEDIA_MEDIA_RECORDER = y
CONFIG_FW_MULTIMEDIA_STREAM_RECORDER = y
CONFIG_FW_MULTIMEDIA_FORMAT_MP4 = y
CONFIG_FW_AI = n
CONFIG_FW_DRIVER = y
CONFIG_FW_DEVICE_BACKLIGHT = n
CONFIG_FW_DEVICE_PTZ = y
CONFIG_FW_DEVICE_IPCAMERA_NIGHTVISION = y
CONFIG_FW_DEVICE_LED = y
CONFIG_FW_DEVICE_POWER = n
CONFIG_FW_NETWORK = y
CONFIG_FW_NETWORK_WIFI = y
# Wired ethernet disabled by request 2026-12-02: board unstable with eth0 in
# the boot path; WiFi (uwlan/akdemo) is the sole network path. Re-enable by
# setting both keys back to y (requires CONFIG_HW_ETHERNET=y too).
CONFIG_FW_NETWORK_ETHERNET = n
CONFIG_FW_NETWORK_RTSP_SERVER = y
CONFIG_FW_NETWORK_CELLULAR = n
CONFIG_FW_NOTIFICATION = y
CONFIG_FW_NOTIFICATION_INPUT = n
CONFIG_FW_NOTIFICATION_ALARM = n
CONFIG_FW_STORAGE = y
CONFIG_FW_STORAGE_FLASH_UTILS = y
CONFIG_FW_STORAGE_TFCARD_UTILS = y
CONFIG_FW_GUI_GRAPHICS = n
CONFIG_FW_GUI_LVGL = n
CONFIG_FW_GUI_AWTK = n
CONFIG_FW_TESTS = n
CONFIG_HW_SOC_PLATFORM = y
CONFIG_HW_AUDIO = y
CONFIG_HW_CAMERA = y
CONFIG_HW_DISPLAY = n
CONFIG_HW_GPU = n
CONFIG_HW_OSD = n
CONFIG_HW_VISION_ISP = y
CONFIG_HW_VISION_MOTION_DETECT = y
CONFIG_HW_WIFI = y
# Wired ethernet disabled by request 2026-12-02 (see CONFIG_FW_NETWORK_ETHERNET).
CONFIG_HW_ETHERNET = n
CONFIG_HW_INPUT_KEYBOARD = n
CONFIG_HW_INPUT_TOUCH = n
CONFIG_HW_DRIVER_GPIO = y
CONFIG_HW_DRIVER_ADC = y
CONFIG_HW_DRIVER_PWM = y
CONFIG_HW_DRIVER_MOTOR = y
CONFIG_HW_DRIVER_LED = y
CONFIG_HW_DRIVER_IR = y
CONFIG_HW_DRIVER_WDT = y
CONFIG_HW_DRIVER_EFUSE = y
CONFIG_HW_DRIVER_BLKDEV = y
CONFIG_HW_DRIVER_MMC = y
CONFIG_HW_TEST = n
CONFIG_THIRD_PARTY_TARGET_ARCH = arm
CONFIG_THIRD_PARTY_AWTK = n
CONFIG_THIRD_PARTY_LVGL = n
CONFIG_THIRD_PARTY_JPEG = n
CONFIG_THIRD_PARTY_JPEGDEC = n
CONFIG_THIRD_PARTY_LIBPNG = n
CONFIG_THIRD_PARTY_FREETYPE = n
CONFIG_THIRD_PARTY_TSLIB = n
CONFIG_THIRD_PARTY_JERRYSCRIPT = n
CONFIG_THIRD_PARTY_ICONV = n
CONFIG_THIRD_PARTY_ZLIB = n
CONFIG_THIRD_PARTY_FFMPEG = n
CONFIG_THIRD_PARTY_CURL = n
CONFIG_THIRD_PARTY_CURL_USE_MBEDTLS = n
CONFIG_THIRD_PARTY_WSS = n
CONFIG_THIRD_PARTY_ZXING = y
CONFIG_THIRD_PARTY_MBEDTLS = y
CONFIG_THIRD_PARTY_MBEDTLS_VERSION = 2.28.10
CONFIG_THIRD_PARTY_MBEDTLS_SHARED = n
CONFIG_THIRD_PARTY_OPENSSL = n
CONFIG_THIRD_PARTY_CJSON = y
CONFIG_THIRD_PARTY_CJSON_VERSION = 1.7.15
CONFIG_THIRD_PARTY_INIPARSER = y
CONFIG_THIRD_PARTY_INIPARSER_VERSION = 1.0.0
ifeq ($(CONFIG_OS_NAME),aos)
# Static user image: app_main objects only; ipc_cam and the rest archive to .a.
CONFIG_APP_MAIN_OBJECTS_ONLY = y
BUILD_SHARED = n
# compat must be the first -I so <unistd.h> / <pthread.h> / <sys/ioctl.h> hit the
# Sky39AV130 POSIX additions (platform/include/alios/compat) before the SDK
# external headers and the toolchain libc. Version comes from CONFIG_SOC_SDK_VERSION.
CORE_COMPAT_INC := $(abspath $(dir $(PROJECT_CONFIG_FILE))system/Sky39AV130/$(CONFIG_SOC_SDK_VERSION)/platform/include/alios/compat)
CFLAGS := -I$(CORE_COMPAT_INC) $(filter-out -I$(CORE_COMPAT_INC),$(CFLAGS))
CFLAGS += -DKERNEL_AOS
# USB WiFi enumerate settle, consumed only by hardware/network/wifi uwlan HAL.
CFLAGS += -DCONFIG_HW_WIFI_ENUM_DELAY_MS=1200
# ak_vpss_struct.h / ak_common_audio.h select AV130 layouts from this macro.
CFLAGS += -D__CHIP_AK3918AV130_SERIES
CFLAGS += -I$(abspath $(dir $(PROJECT_CONFIG_FILE))../../system/Sky39AV130/$(CONFIG_SOC_SDK_VERSION)/platform/include)
CFLAGS += -I$(abspath $(dir $(PROJECT_CONFIG_FILE))../../system/Sky39AV130/$(CONFIG_SOC_SDK_VERSION)/platform/include/alios/internal)
LDFLAGS += -L$(ARM_LIBC_PATH) -L$(ARM_LIBGCC_PATH)
LDFLAGS += -nostdlib -nostartfiles -static
LDFLAGS += -mcpu=arm926ej-s -mfloat-abi=soft -mlong-calls
LDFLAGS += -Wl,--gc-sections
LDFLAGS += -Wl,--unresolved-symbols=ignore-all
LDFLAGS += -Wl,-e,main
# app_main: arm-none-eabi has no -rdynamic; use uClibc-style link group (see application/app_main/Makefile).
override APP_MAIN_IS_ARM_UCLIBC := 1
override APP_MAIN_UCLIBC_LD_PRE = -Wl,-Map,$(BUILD_DIR)/$(TARGET).map -Wl,--gc-sections -Wl,--as-needed
override APP_MAIN_UCLIBC_LD_POST = -lstdc++ $(APP_MAIN_GCC_LIB_FILE)
endif
