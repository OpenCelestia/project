# ak_gpio_i2c: GPIO 位拆 I2C 适配器（Nova: SDA=IO18 SCL=IO17），给 SC7U22 IMU 用。
# i2c-algo-bit.c 为内核 5.10.111 上游原样副本（drivers/i2c/algos/i2c-algo-bit.c）：
# 本内核 drivers/i2c/algos/Kconfig 的 "visible if !I2C_HELPER_AUTO" 使该菜单在
# CONFIG_I2C_HELPER_AUTO=y 时不可见，defconfig 无法直接开 CONFIG_I2C_ALGOBIT，
# 故随本目录一起编为外部模块。ak_gpio_i2c 对 i2c_bit_add_bus 的依赖在本次
# M= 编译内部解析（同一 modpost），无需 KBUILD_EXTRA_SYMBOLS。
# 由 project/anypi_nova/build_soc_system.sh 编译；单独编译示例：
#   make -C <kernel-src> O=<kernel-out> ARCH=riscv \
#        CROSS_COMPILE=riscv64-anyka-linux-musl- M=$(pwd) modules
obj-m := ak_gpio_i2c.o i2c-algo-bit.o
