#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
pwd_dir=$(dirname $0)
SRC_DIR=$1
BUILD_SRC_DIR=$2
REL_SOC_PLATFORM_DIR=$3
REL_PROJECT_DIR=$4
CONFIG_BOARD=$5
CONFIG_PLATFORM_INSTALL=$6

copy_dir()
{
    src_dir=$1
    dest_dir=$2

    echo $src_dir copy to $dest_dir

    if test -d $src_dir ; then
        if test ! -d $dest_dir ; then
            mkdir -p $dest_dir
            cp -rf $src_dir/* $dest_dir
        fi
    fi
}


tar_gz_dir()
{
    src_file=$1
    dest_dir=$2

    echo $src_file tar to $dest_dir

    rel_tar_dir=$(tar -tf "$src_file" | head -n 1 | xargs)

    if test -f $src_file ; then
        if test ! -e $dest_dir/$rel_tar_dir ; then
            mkdir -p $dest_dir
            tar xvfz $src_file -C $dest_dir
        fi
    fi
}


##pre build
# 创建平台目录（如 out/build/system/AnyCloud39AV200/V1.04）。在 Windows 上可能同时出现 8.3 短名（如 APXK3R~Q），为同一目录的别名，可忽略。
if test ! -d $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR ; then
   mkdir -p $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR
fi



##
cd $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR


if [[ "$CONFIG_BOARD_SUPPORT_2LANCAM" = "y" ]]; then
    sed -i "1i insmod /usr/modules/sensor_gc5603.ko SENSOR_I2C_ADDR=0x31 addr0=0x31 addr1=0x10 MIPI_LANES_SWAP=0x435A1 MIPI_LANES=2" "$OUT_PRO_BOARD_DIR/rootfs/utils/etc/config/app_02_load.sh"
fi

cp -rf $SRC_DIR/$REL_PROJECT_DIR/$REL_SOC_PLATFORM_DIR/board/$CONFIG_BOARD/config.mk $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/
#souce config
source ./config.mk
echo "uboot dtb: $CONFIG_DTB_NAME"
if test -n "$CONFIG_KERN_DTB_NAME" ; then
	echo "kernel dtb (flash): $CONFIG_KERN_DTB_NAME"
fi

#decompress and copy file to build src dir
tar_gz_dir $SRC_DIR/$REL_SOC_PLATFORM_DIR/os/linux.tar.gz $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/os

tar_gz_dir $SRC_DIR/$REL_SOC_PLATFORM_DIR/os/uboot.tar.gz $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/os

#opensbi need config.mk
if test "$CONFIG_CHIP_SERIES" = "AK3918AV200" ; then
    tar_gz_dir $SRC_DIR/$REL_SOC_PLATFORM_DIR/os/opensbi.tar.gz $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/os
fi

# V3.00 快启(双系统)的 fastsys 源码包：SPL 强制按 mtdparts 名读 FASTSYS/ARGS/ISPCONF，
# 所以快启产品必须编出 fastsys_uImage。V1.04 没有这个包（fastsys 只是预编译二进制），
# tar_gz_dir 在源文件缺失时会跳过，对旧版本无损。
if test "$CONFIG_SYS_BOOT_MODE" = "FAST" ; then
    tar_gz_dir $SRC_DIR/$REL_SOC_PLATFORM_DIR/os/fastsys.tar.gz $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/os
fi

#copy source code to build src
copy_dir $SRC_DIR/$REL_SOC_PLATFORM_DIR/rootfs $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/rootfs
copy_dir $SRC_DIR/$REL_SOC_PLATFORM_DIR/scripts $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/scripts

copy_dir $SRC_DIR/$REL_SOC_PLATFORM_DIR/tools $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/tools

# V3.00 起 SDK 顶层多了 configs/（chips 无关的产品配置：image/partition/burntool/env/
# bdparam...），新的 scripts/*.sh（image_addr.sh、build_*）会从 $CONFIG_TOP_DIR/configs
# 读取，缺了它 build_kernel/build_opensbi 直接报 "load-entry-addr.conf 不存在"。
# V1.04 没有这个目录，copy_dir 会跳过，不影响旧版本。
copy_dir $SRC_DIR/$REL_SOC_PLATFORM_DIR/configs $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/configs

copy_dir $SRC_DIR/$REL_SOC_PLATFORM_DIR/os/driver $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/os/driver

# V3.00 起 SDK 把预编译驱动（driver/external，含 external/include 头文件与 wifi ko）
# 拆成按产品形态分发的 driver_*.tar.gz，由 auto_build.sh 按 BOOT_MODE 解包到 os/。
# 缺了这一步，platform/sample 找不到 os/driver/external/include/isp_quick_ioctl.h，
# rootfs 也拿不到 external/lib 的内核模块。V1.04 无这些包（driver/external 直接随
# SDK 分发），此处自动跳过，不影响旧版本。
driver_pkg=""
if test "$CONFIG_SYS_GLASS_MODE" = "y" && test -f "$SRC_DIR/$REL_SOC_PLATFORM_DIR/os/driver_ai_glass.tar.gz"; then
    driver_pkg="$SRC_DIR/$REL_SOC_PLATFORM_DIR/os/driver_ai_glass.tar.gz"
elif test "$CONFIG_SYS_BOOT_MODE" = "FAST" && test -f "$SRC_DIR/$REL_SOC_PLATFORM_DIR/os/driver_quickstart_ipc.tar.gz"; then
    driver_pkg="$SRC_DIR/$REL_SOC_PLATFORM_DIR/os/driver_quickstart_ipc.tar.gz"
elif test "$CONFIG_SYS_BOOT_MODE" = "NORMAL" && test -f "$SRC_DIR/$REL_SOC_PLATFORM_DIR/os/driver_ipc.tar.gz"; then
    driver_pkg="$SRC_DIR/$REL_SOC_PLATFORM_DIR/os/driver_ipc.tar.gz"
fi
if test -n "$driver_pkg"; then
    echo "unpack pre-built driver package: $(basename $driver_pkg)"
    rm -rf $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/os/driver/external
    tar -zxf $driver_pkg -C $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/os/
fi

cp -rf $SRC_DIR/$REL_SOC_PLATFORM_DIR/rules.mk $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR
mkdir -p $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/image
copy_dir $SRC_DIR/$REL_SOC_PLATFORM_DIR/platform $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/platform

#Board patch
cp -rf $SRC_DIR/$REL_PROJECT_DIR/$REL_SOC_PLATFORM_DIR/board/$CONFIG_BOARD/* $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/

if test -n "${CONFIG_KCONFIG:-}" && test "$CONFIG_KCONFIG" != "ak3918av200_fastsys_mini_defconfig"; then
    echo "cp kconfigs: " $CONFIG_KCONFIG
    cp $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/os/kernel/arch/riscv/configs/$CONFIG_KCONFIG    $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/os/kernel/arch/riscv/configs/ak3918av200_fastsys_mini_defconfig
fi

#chip patch
#$BUILD_SRC_DIR/$REL_PROJECT_DIR/$REL_SOC_PLATFORM_DIR/kernel_patch.sh $BUILD_SRC_DIR $REL_SOC_PLATFORM_DIR $REL_PROJECT_DIR $CONFIG_BOARD
cp -rf $SRC_DIR/$REL_PROJECT_DIR/$REL_SOC_PLATFORM_DIR/patch/* $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/


if test "$CONFIG_CELESTIA_FASTSYS" = "y"; then
cp -rf $SRC_DIR/$REL_PROJECT_DIR/$REL_SOC_PLATFORM_DIR/patch_fastsys/* $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/
fi

# Restore execute bits that may be lost by git core.autocrlf or Windows checkout.
chmod +x ./scripts/*.sh 2>/dev/null || true

# ---------------------------------------------------------------------------
# V3.00 快启（双系统）：一次性生成 nova 版分区表及其联动物
#   - bdparam.dtb        由 configs/bdparam/bdparam_fast.json 生成（ARGS 分区内容）
#   - env cfg/img        mtdparts 与各分区 *_offset/*_size
#   - DTS bootargs       mtdparts + root 索引（ROOTFS = 索引 9 -> /dev/mtdblock9）
#   - burntool txt       download_to_nand 烧录表
#   - u-boot defconfig   CONFIG_ENV_OFFSET/SIZE
# 必须放在 build_kernel/build_uboot 之前，否则 DTS 与 uboot env 偏移不会生效。
# V1.04 没有 configs/partition 与 gen_partition.sh，整段自动跳过，不影响旧版本构建。
# ---------------------------------------------------------------------------
if test "$CONFIG_SYS_BOOT_MODE" = "FAST" && \
   test -f configs/partition/parts_nova_fast.def && \
   test -f scripts/gen_partition.sh ; then
    echo "==== generate nova fast-boot partition table (V3.00) ===="
    # ARGS 分区内容：板参 dtb
    if test -x tools/jsontodtb/quickstart_param_tool_host && test -f configs/bdparam/bdparam_fast.json ; then
        ./tools/jsontodtb/quickstart_param_tool_host --todtb configs/bdparam/bdparam_fast.json image/bdparam_fast.dtb
        cp -f image/bdparam_fast.dtb image/bdparam.dtb
        echo "bdparam.dtb generated (ARGS partition)"
    else
        echo "WARN: bdparam host tool or json missing, ARGS partition left empty"
        dd if=/dev/zero bs=1024 count=8 2>/dev/null | tr '\000' '\377' > image/bdparam.dtb
    fi
    # env img 占位：gen_partition 会按 ENV 分区大小重新生成（板级 overlay 已提供则原样用）
    env_cfg=$(grep -E '^[[:space:]]*ENV_CFG[[:space:]]*=' configs/partition/parts_nova_fast.def | head -n1 | sed 's/.*=[[:space:]]*//')
    if test -n "$env_cfg" ; then
        env_img="configs/burntool/nova/$(basename "${env_cfg%.cfg}").img"
        mkdir -p configs/burntool/nova
        if test ! -f "$env_img" ; then
            dd if=/dev/zero bs=1024 count=4 2>/dev/null | tr '\000' '\377' > "$env_img"
        fi
    fi
    # env cfg 同步：offset/size/mtdparts 全部由 def 单点推导，避免 def 改了 env 还是旧值
    # （旧值与 def 不一致时，u-boot 会按错误偏移读 kernel/dtb，表现为开机挂死/复位）
    if test -n "$env_cfg" && test -f "configs/env/$env_cfg" ; then
        part_vars=$(awk '
            function hx(s,   i,n,c,v,r) {
                if (s !~ /^0[xX]/) return s+0;
                r=0; n=length(s);
                for (i=3;i<=n;i++) { c=tolower(substr(s,i,1)); v=index("0123456789abcdef",c)-1; r=r*16+v; }
                return r;
            }
            /^[[:space:]]*PART[[:space:]]/ {
                n=$2; s=$3; f=$4;
                if (n !~ /^#/) { names[++cnt]=n; sz[cnt]=s; files[cnt]=f; }
            }
            END {
                total=0; fixed=0;
                for (i=1;i<=cnt;i++) {
                    if (sz[i] != "-") { fixed += hx(sz[i]); }
                }
                cmds = "";
                off = 0;
                for (i=1;i<=cnt;i++) {
                    real = (sz[i]=="-") ? (FLASH-fixed) : hx(sz[i]);
                    printf("PART_OFF_%s=0x%x\n", names[i], off);
                    printf("PART_SZ_%s=0x%x\n", names[i], real);
                    if (names[i]=="ROOTFS") rootidx=i-1;
                    off += real;
                    # ENV/ENVBAK 必须保留在 mtdparts 里: mtdblock 索引按 mtdparts 顺序分配,
                    # 少两项会让 ROOTFS 变成 mtdblock7, 与 root=/dev/mtdblock9 不符。
                    part = sprintf("%dK@0x%x(%s)", real/1024, off-real, names[i]);
                    cmds = (cmds=="") ? part : cmds "," part;
                }
                printf("PART_MTDPARTS=\047mtdparts=spi0.0:%s\047\n", cmds);
                printf("PART_ROOTIDX=%d\n", rootidx);
            }' FLASH=$(( $(grep -E '^[[:space:]]*FLASH_SIZE' configs/partition/parts_nova_fast.def | sed 's/.*=[[:space:]]*//' | head -n1) )) \
              configs/partition/parts_nova_fast.def)
        if test -n "$part_vars" ; then
            eval "$part_vars"
            f="configs/env/$env_cfg"
            sed -i "s|^ kernel_offset .*| kernel_offset ${PART_OFF_KERNEL}|; \
                    s|^ kernel_size .*| kernel_size ${PART_SZ_KERNEL}|; \
                    s|^ dtb_offset .*| dtb_offset ${PART_OFF_DTB}|; \
                    s|^ dtb_size .*| dtb_size ${PART_SZ_DTB}|; \
                    s|^ fastsys_offset .*| fastsys_offset ${PART_OFF_FASTSYS}|; \
                    s|^ fastsys_size .*| fastsys_size ${PART_SZ_FASTSYS}|; \
                    s|^ args_offset .*| args_offset ${PART_OFF_ARGS}|; \
                    s|^ args_size .*| args_size ${PART_SZ_ARGS}|; \
                    s|^ mtdparts .*| mtdparts ${PART_MTDPARTS}|; \
                    s|root=/dev/mtdblock[0-9]*|root=/dev/mtdblock${PART_ROOTIDX}|g" "$f"
            echo "env cfg synced from parts def: kernel@${PART_OFF_KERNEL}/${PART_SZ_KERNEL} dtb@${PART_OFF_DTB} root=mtdblock${PART_ROOTIDX}"
        fi
    fi
    # env cfg 同步完成后才生成分区联动物（env img 由 cfg 经 fw_setenv 重建，顺序不能反）
    bash scripts/gen_partition.sh configs/partition/parts_nova_fast.def
    if test $? -ne 0 ; then
        echo "partition table generation failed!"
        exit 1
    fi
    # 烧录表 Upgrade 标志：每行 "file, NAME, off, size, flag" 的第 5 字段
    # 1=勾选 0=不勾；SDK 样板/gen_partition 输出全是 0，工具打开后所有分区都不勾，
    # 一不留神就漏烧分区（或只烧了部分）。nova 整包交付统一置 1。
    nova_txt=configs/burntool/nova/config_av200_256MB_nova_fast_sqsh4.txt
    if test -f "$nova_txt" ; then
        python3 - "$nova_txt" <<'PYEOF'
import sys
p = sys.argv[1]
txt = open(p, 'rb').read().decode('utf-16')
out = []
for ln in txt.split('\n'):
    ln = ln.rstrip('\r')
    if ln.startswith('download_to_nand') and ',' in ln:
        head, flag = ln.rsplit(',', 1)
        if flag.strip() in ('0', '1'):
            ln = head + ', 1'
    out.append(ln)
open(p, 'wb').write('\n'.join(out).encode('utf-16'))
PYEOF
        echo "burn txt upgrade flag -> 1 ($nova_txt)"
    fi
    # 内核 romfs 支持：对齐 SDK V3.00 quickstart（ROMFS on MTD + lz4 decompress）。
    # 缺 LZ4_DECOMPRESS 会在链 vmlinux 时报 undefined reference to LZ4_decompress_safe。
    KDEF=os/kernel/arch/riscv/configs/ak3918av200_fastsys_mini_defconfig
    if test -f "$KDEF" ; then
        sed -i 's|# CONFIG_ROMFS_FS is not set|CONFIG_ROMFS_FS=y|' "$KDEF"
        sed -i 's|# CONFIG_CRYPTO_LZ4 is not set|CONFIG_CRYPTO_LZ4=y|' "$KDEF"
        grep -q '^CONFIG_ROMFS_BACKED_BY_MTD=y' "$KDEF" || \
            printf '\n# CONFIG_ROMFS_BACKED_BY_BLOCK is not set\nCONFIG_ROMFS_BACKED_BY_MTD=y\n# CONFIG_ROMFS_BACKED_BY_BOTH is not set\nCONFIG_ROMFS_ON_MTD=y\n' >> "$KDEF"
        grep -q '^CONFIG_ROMFS_COMPRESS=y' "$KDEF" || echo 'CONFIG_ROMFS_COMPRESS=y' >> "$KDEF"
        grep -q '^CONFIG_LZ4_COMPRESS=y' "$KDEF" || echo 'CONFIG_LZ4_COMPRESS=y' >> "$KDEF"
        grep -q '^CONFIG_LZ4_DECOMPRESS=y' "$KDEF" || echo 'CONFIG_LZ4_DECOMPRESS=y' >> "$KDEF"
        echo "kernel defconfig: ROMFS_FS=$(grep -c '^CONFIG_ROMFS_FS=y' "$KDEF") ROMFS_COMPRESS=$(grep -c '^CONFIG_ROMFS_COMPRESS=y' "$KDEF") LZ4_DECOMPRESS=$(grep -c '^CONFIG_LZ4_DECOMPRESS=y' "$KDEF")"
    fi
    # DTS 的 root 索引与分区表对齐（ROOTFS 排第 10，索引 9）
    for d in os/kernel/arch/riscv/boot/dts/anyka/EVB_CBDM_KM02X_ACTION_FASTSYS_V1.0.0.dts \
             os/kernel/arch/riscv/boot/dts/anyka/EVB_CBDM_KM02X_ACTION_FASTSYS_romfs_V1.0.0.dts ; do
        test -f "$d" && sed -i -e 's|root=/dev/mtdblock[0-9]*|root=/dev/mtdblock9|' \
                             -e 's|rootfstype=squashfs|rootfstype=romfs|' \
                             -e 's|rootfstype=jffs2|rootfstype=romfs|' "$d"
    done
fi

#copy the platform to install after patch
mkdir -p $SOC_PLATFORM_INSTALL_DIR
cp -rf  $BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/platform/* $SOC_PLATFORM_INSTALL_DIR

#build kernel
./scripts/build_kernel.sh all

if test $? -ne 0 ; then
	echo "Kernel build failed!"
    exit 1
fi

# external kernel modules: IMU GPIO bit-bang I2C stack (source in project repo,
# built in the build tree so build.sh -c cleans artifacts together with out/)
if test "$CONFIG_IMU_TYPE" != "NO_IMU" ; then
    KMOD_DIR=$BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/os/kernel_modules
    KTOP_DIR=$BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/os/kernel
    # Kernel O= path differs by SDK:
    #   V1.04 build_kernel.sh → os/kbd
    #   V3.00 build_kernel.sh → build/kbd
    # Pick the tree that actually has auto.conf so switching SDK_VERSION cannot
    # break the other (hardcoding build/kbd broke V1.04 IMU module builds).
    KOUT_DIR=""
    for _kout in \
        "$BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/os/kbd" \
        "$BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/build/kbd"
    do
        if test -f "$_kout/include/config/auto.conf" ; then
            KOUT_DIR=$_kout
            break
        fi
    done
    if test -z "$KOUT_DIR" ; then
        echo "IMU modules: no kernel O= dir with auto.conf (tried os/kbd and build/kbd)"
        exit 1
    fi
    echo "IMU modules: using kernel O=$KOUT_DIR"
    DRV_EXT_DIR=$BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/os/driver/external
    mkdir -p $KMOD_DIR
    cp -rf $SRC_DIR/$REL_PROJECT_DIR/kernel_modules/* $KMOD_DIR/
    make -C $KTOP_DIR O=$KOUT_DIR ARCH=riscv CROSS_COMPILE=$CONFIG_CROSS_COMPILE M=$KMOD_DIR/i2c_gpio_ak modules
    if test $? -ne 0 ; then
        echo "ak_gpio_i2c module build failed!"
        exit 1
    fi
    make -C $KTOP_DIR O=$KOUT_DIR ARCH=riscv CROSS_COMPILE=$CONFIG_CROSS_COMPILE KBUILD_EXTRA_SYMBOLS=$KMOD_DIR/ak_sc7i22/ak_i2c/Module.symvers M=$KMOD_DIR/ak_sc7i22 modules
    if test $? -ne 0 ; then
        echo "ak_sc7u22 module build failed!"
        exit 1
    fi
    cp -f $KMOD_DIR/i2c_gpio_ak/ak_gpio_i2c.ko $KMOD_DIR/i2c_gpio_ak/i2c-algo-bit.ko $KMOD_DIR/ak_sc7i22/ak_sc7u22.ko $DRV_EXT_DIR/fast/
    cp -f $KMOD_DIR/i2c_gpio_ak/ak_gpio_i2c.ko $KMOD_DIR/i2c_gpio_ak/i2c-algo-bit.ko $KMOD_DIR/ak_sc7i22/ak_sc7u22.ko $DRV_EXT_DIR/normal/
fi

#build uboot
if test "$CONFIG_FLASH_TYPE" = "NOR"; then
    ./scripts/build_uboot.sh normal
elif test "$CONFIG_FLASH_TYPE" = "NAND";then
    if test $CONFIG_CHIP_SERIES = AK3918AV200; then
        ./scripts/build_uboot.sh normal
    else
        ./scripts/build_uboot.sh spl
    fi
elif test "$CONFIG_FLASH_TYPE" = "MMC"; then
    if test $CONFIG_CHIP_SERIES = AK3918AV200; then
        ./scripts/build_uboot.sh normal
    fi
fi

# 检查是否存在编译错误
if test $? -ne 0 ; then
	echo "Uboot build failed!"
    exit 1
fi

#build opensbi
if test "$CONFIG_CHIP_SERIES" = "AK3918AV200" ; then
    ./scripts/build_opensbi.sh all
    if test $? -ne 0 ; then
        echo "opensbi build failed!"
        exit 1
    fi
fi


./scripts/build_samples.sh all


if test $? -ne 0 ; then
	echo "sample build failed!"
    exit 1
fi

# V3.00 快启(双系统): 编 fastsys_uImage（SPL 启动第一段应用，内含 FASTSYS 头表里的
# 加载地址、ARGS/FSTSYS 参数和 ISPCONF 内存布局）。V1.04 无 fastsys 源码目录，跳过。
if test "$CONFIG_SYS_BOOT_MODE" = "FAST" && test -d "$BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR/os/fastsys" ; then
    ./scripts/build_fastsys.sh all
    if test $? -ne 0 ; then
        echo "fastsys build failed!"
        exit 1
    fi
fi



