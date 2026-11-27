# ak_sc7u22: SC7U22 六轴 IMU 驱动（SC7U22 寄存器分支，字符设备 /dev/sc7i22）。
# 依赖 vendor 预编译 ak_i2c.ko 的 ak_i2c_nopoll_read 等导出符号，符号表在
# ak_i2c/Module.symvers，由 build_soc_system.sh 经 KBUILD_EXTRA_SYMBOLS 传入
# （内核未开 CONFIG_MODVERSIONS，仅链接期解析，无 CRC 校验）。
# 由 project/anypi_nova/build_soc_system.sh 以外部模块方式编译；单独编译示例：
#   make -C <kernel-src> O=<kernel-out> ARCH=riscv \
#        CROSS_COMPILE=riscv64-anyka-linux-musl- \
#        KBUILD_EXTRA_SYMBOLS=$(pwd)/ak_i2c/Module.symvers M=$(pwd) modules
obj-m := ak_sc7u22.o
ak_sc7u22-objs := sc7i22.o ak_sc7i22_umap.o
# -DSC7U22 选择 SC7U22 芯片寄存器分支（源码同时兼容 SC7I22，板上芯片是 SC7U22）
ccflags-y += -DSC7U22 -DCONFIG_LITTLE_ENDIAN -O1 -Wframe-larger-than=20480
