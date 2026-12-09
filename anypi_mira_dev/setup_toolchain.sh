#!/bin/bash
# Aos arm-none-eabi toolchain for anypi_mira_dev only (not sourced from scripts/build.sh).
# Toolchain follows the SDK version in project config.mk (CONFIG_SOC_SDK_VERSION):
#   V1.01: arm-alios-eabi-2022-10-18.tar.gz      (prefer /opt/arm-alios-eabi)
#   V1.03: arm-aos-eabi-reentsmall.tar.bz2       (prefer /opt/arm-aos-eabi-reentsmall)
# Otherwise extract the SDK tarball under out/<project dir>/toolchain/<name>.

# Resolve SDK version: env (build.sh exports it) or project config.mk.
_mira_this_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
_mira_sdk_ver=${CONFIG_SOC_SDK_VERSION:-$(sed -n 's/^CONFIG_SOC_SDK_VERSION *= *//p' "$_mira_this_dir/config.mk" | head -1)}
_mira_sdk_ver=${_mira_sdk_ver:-V1.03}

case "$_mira_sdk_ver" in
    V1.01)
        _mira_default_toolchain=/opt/arm-alios-eabi
        _mira_toolchain_tgz_rel=system/Sky39AV130/V1.01/tools/toolchain/arm-alios-eabi-2022-10-18.tar.gz
        _mira_toolchain_tflags=z
        _mira_toolchain_cache=arm-alios-eabi
        ;;
    *)
        _mira_default_toolchain=/opt/arm-aos-eabi-reentsmall
        _mira_toolchain_tgz_rel=system/Sky39AV130/$_mira_sdk_ver/tools/toolchain/arm-aos-eabi-reentsmall.tar.bz2
        _mira_toolchain_tflags=j
        _mira_toolchain_cache=arm-aos-eabi-reentsmall
        ;;
esac

mira_setup_toolchain()
{
    local repo_root=$1
    # out/ subdir follows the project directory name (rename-safe).
    local self_dir; self_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
    local product_name; product_name=$(basename "$self_dir")
    local prefer=${CONFIG_TOOLCHAIN_PATH:-$_mira_default_toolchain}

    if test -x "$prefer/bin/arm-none-eabi-gcc" ; then
        MIRA_TOOLCHAIN_ROOT="$prefer"
    else
        local cache="$repo_root/out/$product_name/toolchain/$_mira_toolchain_cache"
        local tgz="$repo_root/$_mira_toolchain_tgz_rel"
        if test ! -x "$cache/bin/arm-none-eabi-gcc" ; then
            if test ! -f "$tgz" ; then
                echo "ERROR: Aos toolchain missing ($_mira_sdk_ver)."
                echo "  Install SDK tarball to $_mira_default_toolchain, or keep"
                echo "  $_mira_toolchain_tgz_rel in the repo for auto-extract to:"
                echo "  $cache"
                return 1
            fi
            echo "Extracting Aos toolchain ($_mira_sdk_ver) to $cache ($product_name local cache)..."
            mkdir -p "$cache"
            tar -x${_mira_toolchain_tflags}f "$tgz" -C "$cache" --strip-components=1
        fi
        MIRA_TOOLCHAIN_ROOT="$cache"
    fi

    export MIRA_TOOLCHAIN_ROOT
    export PATH="$MIRA_TOOLCHAIN_ROOT/bin:$PATH"
    export ANYKA_TOOLCHAIN_PATH="$MIRA_TOOLCHAIN_ROOT"
    export CONFIG_TOOLCHAIN_PATH="$MIRA_TOOLCHAIN_ROOT"
}
