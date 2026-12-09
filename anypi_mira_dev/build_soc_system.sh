#!/bin/bash
# Sky39AV130 BSP staging + build (aligned with SDK auto_build.sh).
# Vendor tree under system/Sky39AV130 is read-only; board/rules live in project/anypi_mira_dev.
set -e

_MIRA_SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=setup_toolchain.sh
. "$_MIRA_SCRIPT_DIR/setup_toolchain.sh"

SRC_DIR=$1
BUILD_SRC_DIR=$2
REL_SOC_PLATFORM_DIR=$3
REL_PROJECT_DIR=$4
CONFIG_BOARD=$5
SOC_PLATFORM_INSTALL_DIR=$6

DRIVER_INSTALL_DIR=./os/driver

copy_dir()
{
    src_dir=$1
    dest_dir=$2
    if test ! -d "$src_dir" ; then
        return 0
    fi
    mkdir -p "$dest_dir"
    cp -rf "$src_dir"/* "$dest_dir"
}

mira_restore_kernel_host_tools()
{
    local os_dir=$1
    local tgz=$2
    local kroot="$os_dir/kernel"
    mkdir -p "$os_dir"
    tar xzf "$tgz" -C "$os_dir" \
        kernel/build/cmd/linux64/dash \
        kernel/build/simplebuild/make.py \
        kernel/build/simplebuild/make.pyc 2>/dev/null || \
    tar xzf "$tgz" -C "$os_dir" \
        kernel/build/cmd/linux64/dash \
        kernel/build/simplebuild/make.py
    chmod +x "$kroot/build/cmd/linux64/dash" 2>/dev/null || true
}

mira_ensure_kernel_tree()
{
    local os_dir=$1
    local tgz=$2
    local kroot="$os_dir/kernel"
    if test -x "$kroot/build/cmd/linux64/dash" \
        && test -f "$kroot/build/simplebuild/make.py" ; then
        chmod +x "$kroot/build/cmd/linux64/dash" 2>/dev/null || true
        mira_patch_kernel_host_python "$kroot"
        mira_patch_kernel_build_scripts "$kroot"
        mira_patch_kernel_uspace "$kroot"
        mira_maybe_patch_memmaps "$kroot"
        return 0
    fi
    if test -d "$kroot" && test -f "$kroot/Makefile" ; then
        echo "Restoring kernel host build tools (dash/make.py) from $tgz"
        mira_restore_kernel_host_tools "$os_dir" "$tgz"
        mira_patch_kernel_host_python "$kroot"
        mira_patch_kernel_build_scripts "$kroot"
        mira_patch_kernel_uspace "$kroot"
        mira_maybe_patch_memmaps "$kroot"
        if test -x "$kroot/build/cmd/linux64/dash" ; then
            return 0
        fi
    fi
    echo "Ensuring full kernel tree from $tgz"
    rm -rf "$kroot"
    mkdir -p "$os_dir"
    tar xzf "$tgz" -C "$os_dir"
    if test ! -x "$kroot/build/cmd/linux64/dash" ; then
        echo "ERROR: kernel tree still incomplete after extract (missing dash)"
        exit 1
    fi
    chmod +x "$kroot/build/cmd/linux64/dash"
    mira_patch_kernel_host_python "$kroot"
    mira_patch_kernel_build_scripts "$kroot"
    mira_patch_kernel_uspace "$kroot"
    mira_maybe_patch_memmaps "$kroot"
}

mira_patch_kernel_out_bin_check()
{
    local kbs=$1
    test -f "$kbs" || return 0
    # SDK >= V1.02 renames alios_kernel@ -> aos_kernel@; detect the prefix
    # this build_kernel.sh actually uses and patch against it.
    local _kprefix=alios_kernel@
    grep -q 'aos_kernel@' "$kbs" && ! grep -q 'alios_kernel@' "$kbs" && _kprefix=aos_kernel@
    if grep -q 'MIRA_KERNEL_OUT_BIN' "$kbs" ; then
        sed -i -e "s|\${root_dir}/\.\./\.\./\.\./${_kprefix}|\${root_dir}/../../${_kprefix}|g" \
               -e "s|\${root_dir}/\.\./\.\./\.\./\.\./\.\./${_kprefix}|\${root_dir}/../../${_kprefix}|g" "$kbs"
        return 0
    fi
    if ! command -v python3 >/dev/null 2>&1 ; then
        echo "ERROR: python3 not found (required for mira_patch_kernel_out_bin_check)"
        return 1
    fi
    if ! python3 - "$kbs" "$_kprefix" <<'PY'
import sys

path, kprefix = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8", errors="replace") as f:
    text = f.read().replace("\r\n", "\n").replace("\r", "\n")

text = text.replace(
    "${root_dir}/../../../" + kprefix,
    "${root_dir}/../../" + kprefix,
)

new_block = """# MIRA_KERNEL_OUT_BIN: kernel.bin is built into $SDK_BUILD (root_dir/../..), not kernel/out
_kbin="${root_dir}/out/BDPRE-mkkernel/binary/BDPRE-mk.kernel.bin"
_mira_alt="${root_dir}/../../BDPRE-mkkernel/binary/BDPRE-mk.kernel.bin"
if [ ! -f "$_kbin" ] && [ -f "$_mira_alt" ]; then
    mkdir -p "$(dirname "$_kbin")"
    cp -f "$_mira_alt" "$_kbin"
    cp -f "${_mira_alt%.bin}.elf" "${_kbin%.bin}.elf" 2>/dev/null || true
    cp -f "${_mira_alt%.bin}.map" "${_kbin%.bin}.map" 2>/dev/null || true
fi
if [ ! -f "$_kbin" ]; then
    echo -e "\\033[41;33mkernel build failed\\033[0m"
    exit 1
fi""".replace("KBPRE", kprefix).replace("BDPRE", kprefix + "$board_name")

needle = kprefix + "$board_name-mkkernel/binary/" + kprefix + "$board_name-mk.kernel.bin"
lines = text.split("\n")
out = []
i = 0
replaced = False
while i < len(lines):
    line = lines[i]
    if (
        not replaced
        and needle in line
        and "if " in line
        and "! -f" in line
        and "${root_dir}/out/" in line
    ):
        j = i + 1
        while j < len(lines) and lines[j].strip() != "fi":
            j += 1
        if j < len(lines) and any("kernel build failed" in lines[k] for k in range(i + 1, j)):
            out.append(new_block.rstrip("\n"))
            i = j + 1
            replaced = True
            continue
    out.append(line)
    i += 1

if not replaced:
    print(
        "mira_patch_kernel_out_bin_check: kernel.bin check block not found in",
        path,
        file=sys.stderr,
    )
    sys.exit(1)

with open(path, "w", encoding="utf-8", newline="\n") as f:
    f.write("\n".join(out))
    if text.endswith("\n"):
        f.write("\n")
PY
    then
        echo "ERROR: failed to patch kernel build_kernel.sh (kernel.bin path check)"
        return 1
    fi
}

mira_patch_kernel_uspace()
{
    local kroot=$1
    local udc="$kroot/kernel/core/mk/uspace/include/u_default_config.h"
    local umd="$kroot/kernel/core/mk/uspace/src/umm/u_mm_debug.c"
    if test -f "$udc" && ! grep -q 'RHINO_CONFIG_APP_ENTRY_TASK_NAME' "$udc" ; then
        echo "Mira: patch kernel u_default_config.h (RHINO_CONFIG_APP_ENTRY_TASK_NAME)"
        if ! command -v python3 >/dev/null 2>&1 ; then
            echo "ERROR: python3 required for mira_patch_kernel_uspace"
            return 1
        fi
        python3 - "$udc" <<'PY'
import sys

path = sys.argv[1]
with open(path, encoding="utf-8", errors="replace") as f:
    text = f.read().replace("\r\n", "\n").replace("\r", "\n")

block = (
    "#ifndef RHINO_CONFIG_APP_ENTRY_TASK_NAME\n"
    "#define RHINO_CONFIG_APP_ENTRY_TASK_NAME RHINO_CONFIG_APP_NAME\n"
    "#endif\n"
)
if "RHINO_CONFIG_APP_ENTRY_TASK_NAME" in text:
    sys.exit(0)
anchor = "#ifndef RHINO_CONFIG_APP_NAME\n#define RHINO_CONFIG_APP_NAME \"aos_app\"\n#endif"
if anchor in text:
    text = text.replace(anchor, anchor + "\n\n" + block, 1)
else:
    print("mira_patch_kernel_uspace: RHINO_CONFIG_APP_NAME anchor not found", file=sys.stderr)
    sys.exit(1)
with open(path, "w", encoding="utf-8", newline="\n") as f:
    f.write(text)
PY
    fi
    if test -f "$umd" && ! grep -q 'u_default_config.h' "$umd" ; then
        echo "Mira: patch kernel u_mm_debug.c (include u_default_config.h)"
        sed -i '/#include "k_api.h"/a #include "u_default_config.h"' "$umd"
    fi
    if test -f "$udc" && ! grep -q 'MIRA: aos_app ustack 64KB' "$udc" ; then
        echo "Mira: patch kernel u_default_config.h (aos_app ustack 64KB)"
        if ! command -v python3 >/dev/null 2>&1 ; then
            echo "ERROR: python3 required for mira_patch_kernel_uspace (ustack)"
            return 1
        fi
        python3 - "$udc" <<'PY'
import re
import sys

path = sys.argv[1]
marker = "MIRA: aos_app ustack 64KB"
with open(path, encoding="utf-8", errors="replace") as f:
    text = f.read().replace("\r\n", "\n").replace("\r", "\n")

if marker in text:
    sys.exit(0)

old = "#define RHINO_CONFIG_APP_ENTRY_TASK_USTACK_SIZE 1024"
new = "#define RHINO_CONFIG_APP_ENTRY_TASK_USTACK_SIZE 8192  /* MIRA: aos_app ustack 64KB (8192*8) */"
if old in text:
    text = text.replace(old, new, 1)
else:
    text, n = re.subn(
        r"(#define\s+RHINO_CONFIG_APP_ENTRY_TASK_USTACK_SIZE\s+)\d+",
        r"\g<1>8192  /* MIRA: aos_app ustack 64KB (8192*8) */",
        text,
        count=1,
    )
    if n == 0:
        print("mira_patch_kernel_uspace: USTACK_SIZE anchor not found", file=sys.stderr)
        sys.exit(1)
with open(path, "w", encoding="utf-8", newline="\n") as f:
    f.write(text)
PY
    fi
}

# Map the lazy post-load region statically at boot.
#
# g_memmaps only maps text/data/bss. The post-load region (lwip, usb, net, ...)
# is otherwise mapped dynamically by post_load_kernel() via k_mmap(), which uses
# the CURRENT asid (aos_pftask). Tasks running on any other page table (e.g. the
# process loader) then take a section translation fault when they touch a symbol
# that lives in the post region (e.g. the lwip "tcp/ip" task name). Adding the
# post region to g_memmaps maps it into the kernel table before any process page
# table is created, so every k_pgt_init() inherits it.
# Serialize ALL console TX paths onto one nest-aware UART lock.
#
# Shredding is not WiFi-lib specific: [A/AOS]/[A/BEN] (ulog→cli_console→
# hal_uart_send), printk (aos_debug_print), atbm printf, and userspace
# /dev/console writes all hit the same UART via different entry points with
# no shared lock. newlib unbuffered printf also emits one _write per char.
#
# Fix: nest-aware mira_uart_tx_{lock,unlock} in uart.c around whole-buffer
# sends; print_driver / printf / puts use the same lock (nesting avoids
# deadlock when print_driver → aos_debug_print).
mira_patch_kernel_uart_tx_lock()
{
    local kroot=$1
    local uart="$kroot/vendor/anyka/soc/hal/uart.c"
    test -f "$uart" || { echo "Mira: uart.c not found, skip uart tx lock"; return 0; }
    grep -q 'MIRA: uart tx lock' "$uart" && return 0
    if ! command -v python3 >/dev/null 2>&1 ; then
        echo "ERROR: python3 required for mira_patch_kernel_uart_tx_lock"
        return 1
    fi
    echo "Mira: patch kernel uart.c (shared nest-aware UART TX lock)"
    python3 - "$uart" <<'PY'
import sys

path = sys.argv[1]
with open(path, encoding="utf-8", errors="replace") as f:
    text = f.read().replace("\r\n", "\n").replace("\r", "\n")

helpers = r'''
/* === MIRA: uart tx lock ===
 * One nest-aware lock for every console TX entry (hal_uart_send,
 * aos_debug_print, uart_puts). Same-task reentry is allowed so print_driver
 * can hold the lock across multiple aos_debug_print chunk writes.
 * Waiters sleep instead of spinning: on a single core a spinning
 * high-priority task (USB/WiFi) never lets a preempted low-priority owner
 * finish, which starved the USB host ("transport is stopping now").
 * ISR, IRQ-disabled and pre-scheduler callers cannot sleep, so they write
 * without the lock. */
static volatile unsigned char g_mira_uart_tx_busy;
static volatile unsigned short g_mira_uart_tx_depth;
static ktask_t *g_mira_uart_tx_owner;

static int mira_uart_tx_in_isr(void)
{
    cpu_cpsr_t cpsr = cpu_intrpt_save();
    cpu_intrpt_restore(cpsr);
    return ((cpsr & 0x1f) == 0x12) || ((cpsr & 0x1f) == 0x11);
}

static int mira_uart_tx_can_sleep(void)
{
    cpu_cpsr_t cpsr = cpu_intrpt_save();
    cpu_intrpt_restore(cpsr);
    if (cpsr & 0x80)
        return 0;
    if (g_sys_stat != RHINO_RUNNING)
        return 0;
    return krhino_cur_task_get() != NULL;
}

void mira_uart_tx_lock(void)
{
    cpu_cpsr_t cpsr;
    ktask_t *self;

    if (mira_uart_tx_in_isr())
        return;
    self = krhino_cur_task_get();
    cpsr = cpu_intrpt_save();
    if (g_mira_uart_tx_depth && g_mira_uart_tx_owner == self) {
        g_mira_uart_tx_depth++;
        cpu_intrpt_restore(cpsr);
        return;
    }
    while (g_mira_uart_tx_busy) {
        cpu_intrpt_restore(cpsr);
        if (!mira_uart_tx_can_sleep())
            return;
        krhino_task_sleep(1);
        cpsr = cpu_intrpt_save();
    }
    g_mira_uart_tx_busy = 1;
    g_mira_uart_tx_owner = self;
    g_mira_uart_tx_depth = 1;
    cpu_intrpt_restore(cpsr);
}

void mira_uart_tx_unlock(void)
{
    cpu_cpsr_t cpsr;
    ktask_t *self;

    if (mira_uart_tx_in_isr())
        return;
    self = krhino_cur_task_get();
    cpsr = cpu_intrpt_save();
    if (g_mira_uart_tx_depth == 0 || g_mira_uart_tx_owner != self) {
        cpu_intrpt_restore(cpsr);
        return;
    }
    g_mira_uart_tx_depth--;
    if (g_mira_uart_tx_depth == 0) {
        g_mira_uart_tx_owner = NULL;
        g_mira_uart_tx_busy = 0;
    }
    cpu_intrpt_restore(cpsr);
}

'''

# Insert helpers after the smp block / includes.
anchor = "#endif\n\n/**\n * This function will init uartX device.\n */"
if anchor not in text:
    print("mira_patch_kernel_uart_tx_lock: insert anchor not found", file=sys.stderr)
    sys.exit(1)
text = text.replace(anchor, "#endif\n" + helpers + "\n/**\n * This function will init uartX device.\n */", 1)

old_send = """int32_t hal_uart_send(uart_dev_t *uart, const void *data,
    uint32_t size, uint32_t timeout)
{
    char *buf = (char *)data;

    while(size){
        if(*buf == '\\n')
            putch('\\r');
        putch(*buf++);
        size--;
    }
    return 0;
}"""
new_send = """int32_t hal_uart_send(uart_dev_t *uart, const void *data,
    uint32_t size, uint32_t timeout)
{
    char *buf = (char *)data;

    (void)uart;
    (void)timeout;
    mira_uart_tx_lock();
    while(size){
        if(*buf == '\\n')
            putch('\\r');
        putch(*buf++);
        size--;
    }
    mira_uart_tx_unlock();
    return 0;
}"""
if old_send not in text:
    print("mira_patch_kernel_uart_tx_lock: hal_uart_send not found", file=sys.stderr)
    sys.exit(1)
text = text.replace(old_send, new_send, 1)

old_puts = """int uart_puts(const char *s) {
    while (*s) {
        if(*s == '\\n')
            putch('\\r');
        putch(*s++);
    }
    return 0;
}"""
new_puts = """int uart_puts(const char *s) {
    mira_uart_tx_lock();
    while (*s) {
        if(*s == '\\n')
            putch('\\r');
        putch(*s++);
    }
    mira_uart_tx_unlock();
    return 0;
}"""
if old_puts not in text:
    print("mira_patch_kernel_uart_tx_lock: uart_puts not found", file=sys.stderr)
    sys.exit(1)
text = text.replace(old_puts, new_puts, 1)

old_dbg = """int aos_debug_print(const char *buf, int size)
{
    while(size){
        if(*buf == '\\n')
            _serial_putc('\\r');
        _serial_putc(*buf++);
        size--;
    }
    return 0;
}"""
new_dbg = """int aos_debug_print(const char *buf, int size)
{
    mira_uart_tx_lock();
    while(size){
        if(*buf == '\\n')
            _serial_putc('\\r');
        _serial_putc(*buf++);
        size--;
    }
    mira_uart_tx_unlock();
    return 0;
}"""
if old_dbg not in text:
    print("mira_patch_kernel_uart_tx_lock: aos_debug_print not found", file=sys.stderr)
    sys.exit(1)
text = text.replace(old_dbg, new_dbg, 1)

# printk/aos_debug_print used to poke the TX FIFO directly (cpu mode) while
# console_tx drains the async ring in fifo/irq mode; the cpu-mode writer also
# fires UART_FIFO_WRITE_FINISH and cuts the fifo transfer short. Send them
# through the same ring so only console_tx touches the UART, and keep the
# direct path for crash dumps / sync mode.
old_putc = """void _serial_putc(const char c)
{
    uart_write_chr(0, c);
}"""
new_putc = """extern signed long putch(signed char ch);
extern uint32_t debug_cpu_in_crash(void);

void _serial_putc(const char c)
{
    if (console_check_buffer() && !debug_cpu_in_crash()) {
        putch((signed char)c);
        return;
    }
    uart_write_chr(0, c);
}"""
if old_putc not in text:
    print("mira_patch_kernel_uart_tx_lock: _serial_putc not found", file=sys.stderr)
    sys.exit(1)
text = text.replace(old_putc, new_putc, 1)

with open(path, "w", encoding="utf-8", newline="\n") as f:
    f.write(text)
PY
}

# Stock aos_kernel never starts the uart cli task: create_default_console_task
# has no caller, so serial input has no consumer (TX-only console). Start the
# interactive CLI here when the product enables the runtime console.
mira_patch_kernel_cli_start()
{
    local kroot=$1
    local entry="$kroot/projects/aos_kernel/aos_kernel.c"
    test -f "$entry" || { echo "Mira: aos_kernel.c not found, skip cli start"; return 0; }
    grep -q 'MIRA: uart cli console' "$entry" && return 0
    if ! command -v python3 >/dev/null 2>&1 ; then
        echo "ERROR: python3 required for mira_patch_kernel_cli_start"
        return 1
    fi
    echo "Mira: patch kernel aos_kernel.c (start uart cli console task)"
    python3 - "$entry" <<'PY'
import sys

path = sys.argv[1]
with open(path, encoding="utf-8", errors="replace") as f:
    text = f.read().replace("\r\n", "\n").replace("\r", "\n")

old = """    while(1) {
        aos_msleep(5000);
    };
}
"""
new = """    /* === MIRA: uart cli console ===
     * create_default_console_task() has no caller in stock aos_kernel, so the
     * uart cli (meminfo, phymm, ...) is linked but never started and serial
     * input has no consumer. Stack/priority come from cli_conf.h defaults.
     * uart_console_read is patched (see cli_console/uart_console.c) to poll
     * UART0's rx count register + L2 fifo directly, because the vendor rx
     * interrupt path never feeds the datapool on AV130 AOS builds. */
    #include "../../core/cli_console/include/cli_conf.h"
    extern int32_t create_default_console_task(uint32_t stack_size, uint32_t priority);
    {
        int32_t cli_ret = create_default_console_task(CLI_STACK_SIZE, CLI_TASK_PRIORITY);
        printf("Mira: cli console task create ret=%d\\r\\n", cli_ret);
    }

    while(1) {
        aos_msleep(5000);
    };
}
"""
if old not in text:
    print("mira_patch_kernel_cli_start: application_start tail anchor not found", file=sys.stderr)
    sys.exit(1)
text = text.replace(old, new, 1)

with open(path, "w", encoding="utf-8", newline="\n") as f:
    f.write(text)
PY
}

# The vendor uart RX interrupt path never feeds the rx datapool on AV130 AOS
# builds (kernel probe: chars reach the silicon, hw count moves, datapool
# stays empty), so uart_console_read polls the hardware rx write-pointer
# register and the L2 rx fifo directly. Same accounting as the vendor
# uart_read_fifo: cumulative count in bits 31:16 of base+0x04, 128-byte ring.
mira_patch_kernel_uart_console_poll()
{
    local kroot=$1
    local uc="$kroot/kernel/core/cli_console/uart_console.c"
    test -f "$uc" || { echo "Mira: uart_console.c not found, skip rx poll"; return 0; }
    grep -q 'MIRA: poll uart rx' "$uc" && return 0
    if ! command -v python3 >/dev/null 2>&1 ; then
        echo "ERROR: python3 required for mira_patch_kernel_uart_console_poll"
        return 1
    fi
    echo "Mira: patch kernel uart_console.c (poll-based uart rx)"
    python3 - "$uc" <<'PY'
import sys

path = sys.argv[1]
with open(path, encoding="utf-8", errors="replace") as f:
    text = f.read().replace("\r\n", "\n").replace("\r", "\n")

old = """int uart_console_read(void * buf, size_t len, void * privata_data)
{
    uart_dev_t uart_stdio;
    char * inbuf = (char *)buf;

    int32_t  ret       = 0;
    uint32_t recv_size = 0;
	uint8_t ch = 0;

    memset(&uart_stdio, 0, sizeof(uart_dev_t));
    uart_stdio.port = 0;

    if ( g_cli_direct_read == 0 ) {
        ret = hal_uart_recv_II(&uart_stdio, inbuf, 1, &recv_size, HAL_WAIT_FOREVER);
        if ((ret == 0) && (recv_size == 1)) {
            return recv_size;
        } else {
            return 0;
        }
    }
    else {
        do {ch = uart_input_read();}while(ch == 0);
        *inbuf = ch;
        return 1;
    }
}"""

new = """/* === MIRA: poll uart rx ===
 * The vendor rx interrupt path never fires on AV130 AOS builds (the rx
 * datapool stays empty while the hardware count register moves), so read
 * the hardware directly: UART0 rx write pointer lives in bits 31:16 of
 * base+0x04 (cumulative, wraps at 1024); received bytes land in a 128-byte
 * L2 ring at 0xF3401080. Single consumer (the cli task) - no locking. */
#define MIRA_UART0_BASE    0xF0430000ul
#define MIRA_UART_RXCNT    0x04
#define MIRA_UART_RXBUF    0xF3401080ul
#define MIRA_UART_FIFO_SZ  128
#define MIRA_RREG32(a) (*(volatile unsigned long *)(a))
#define MIRA_RREG8(a)  (*(volatile unsigned char *)(a))

static unsigned int s_mira_rx_offset;

int uart_console_read(void * buf, size_t len, void * privata_data)
{
    char * inbuf = (char *)buf;
    unsigned int nbr = (MIRA_RREG32(MIRA_UART0_BASE + MIRA_UART_RXCNT) >> 16) & 0x3FF;
    unsigned int got = 0;

    (void)privata_data;
    if (g_cli_direct_read != 0) {
        do {
            inbuf[got] = uart_input_read();
        } while (inbuf[got++] == 0);
        return got;
    }

    if (nbr == s_mira_rx_offset) {
        /* cli_get_input busy-loops on a 0 return: yield so same-priority
         * tasks (appMain, RHINO_CONFIG_USER_PRI_MAX) keep running. */
        aos_msleep(10);
        return 0;
    }
    while (got < len && nbr != s_mira_rx_offset) {
        inbuf[got++] = (char)MIRA_RREG8(MIRA_UART_RXBUF + s_mira_rx_offset);
        s_mira_rx_offset++;
        if (s_mira_rx_offset == MIRA_UART_FIFO_SZ)
            s_mira_rx_offset = 0;
    }
    return (int)got;
}"""

if old not in text:
    print("mira_patch_kernel_uart_console_poll: uart_console_read block not found", file=sys.stderr)
    sys.exit(1)
text = text.replace(old, new, 1)

with open(path, "w", encoding="utf-8", newline="\n") as f:
    f.write(text)
PY
}

# cli_console_write (ulog async output) sends one char per hal_uart_send, so
# the per-call UART lock only covered single chars; hold it for the buffer.
mira_patch_kernel_cli_console_lock()
{
    local kroot=$1
    local cc="$kroot/kernel/core/cli_console/cli_console.c"
    test -f "$cc" || { echo "Mira: cli_console.c not found, skip cli console lock"; return 0; }
    grep -q 'mira_uart_tx_lock' "$cc" && return 0
    if ! command -v python3 >/dev/null 2>&1 ; then
        echo "ERROR: python3 required for mira_patch_kernel_cli_console_lock"
        return 1
    fi
    echo "Mira: patch kernel cli_console.c (whole-buffer UART lock)"
    python3 - "$cc" <<'PY'
import sys

path = sys.argv[1]
with open(path, encoding="utf-8", errors="replace") as f:
    text = f.read().replace("\r\n", "\n").replace("\r", "\n")

old = """        outbuf = (char *)buf;
        while(nbytes-- > 0)
        {
            if (*(outbuf + i) == '\\n')
            {
                hal_uart_send(&uart_stdio, "\\r", 1, AOS_WAIT_FOREVER);
            }
            hal_uart_send(&uart_stdio, outbuf + i, 1, AOS_WAIT_FOREVER);
            i++;
        }"""
new = """        outbuf = (char *)buf;
        mira_uart_tx_lock();
        while(nbytes-- > 0)
        {
            if (*(outbuf + i) == '\\n')
            {
                hal_uart_send(&uart_stdio, "\\r", 1, AOS_WAIT_FOREVER);
            }
            hal_uart_send(&uart_stdio, outbuf + i, 1, AOS_WAIT_FOREVER);
            i++;
        }
        mira_uart_tx_unlock();"""
anchor_fn = "int cli_console_write(cli_console * console, void * buf, size_t nbytes)\n{"
if old not in text or anchor_fn not in text:
    print("mira_patch_kernel_cli_console_lock: anchor not found", file=sys.stderr)
    sys.exit(1)
text = text.replace(old, new, 1)
text = text.replace(anchor_fn,
    "extern void mira_uart_tx_lock(void);\nextern void mira_uart_tx_unlock(void);\n\n" + anchor_fn, 1)

with open(path, "w", encoding="utf-8", newline="\n") as f:
    f.write(text)
PY
}

mira_patch_kernel_print_lock()
{
    local kroot=$1
    local dp="$kroot/kernel/core/debug/debug_print.c"
    test -f "$dp" || { echo "Mira: debug_print.c not found, skip print lock patch"; return 0; }
    grep -q 'MIRA: print_driver console lock' "$dp" && return 0
    if ! command -v python3 >/dev/null 2>&1 ; then
        echo "ERROR: python3 required for mira_patch_kernel_print_lock"
        return 1
    fi
    # UART lock must exist first (printf/puts call into aos_debug_print).
    mira_patch_kernel_uart_tx_lock "$kroot" || return 1
    echo "Mira: patch kernel debug_print.c (print_driver + printf/puts → UART lock)"
    python3 - "$dp" <<'PY'
import sys

path = sys.argv[1]
with open(path, encoding="utf-8", errors="replace") as f:
    text = f.read().replace("\r\n", "\n").replace("\r", "\n")

anchor_fn = "int print_driver(const char *fmt, va_list ap, unsigned int buf[])\n{"
anchor_exit = "exit:\n    return (err < 0) ? err : index;"

helpers = '''/* === MIRA: print_driver console lock ===
 * Hold the shared UART TX lock for the whole formatted line so chunked
 * aos_debug_print calls cannot interleave with ulog/cli_console/atbm. */
extern void mira_uart_tx_lock(void);
extern void mira_uart_tx_unlock(void);

'''

overrides = '''
/* print_driver already holds mira_uart_tx_lock (nest-aware). */
int printf(const char *fmt, ...)
{
    int ret;
    va_list ap;

    va_start(ap, fmt);
    ret = print_driver(fmt, ap, NULL);
    va_end(ap);

    return ret;
}

extern int aos_debug_print(const char *buf, int size);

int puts(const char *s)
{
    size_t len = strlen(s);

    /* Hold lock across both writes so the newline cannot split from the body. */
    mira_uart_tx_lock();
    (void)aos_debug_print(s, (int)len);
    (void)aos_debug_print("\\n", 1);
    mira_uart_tx_unlock();

    return (int)(len + 1);
}
'''

if anchor_fn not in text:
    print("mira_patch_kernel_print_lock: print_driver anchor not found", file=sys.stderr)
    sys.exit(1)
if anchor_exit not in text:
    print("mira_patch_kernel_print_lock: exit anchor not found", file=sys.stderr)
    sys.exit(1)

# print_driver also locks: nest-aware UART lock allows printf→print_driver→aos_debug_print.
text = text.replace(anchor_fn, helpers + anchor_fn + "\n    mira_uart_tx_lock();", 1)
text = text.replace(anchor_exit, "exit:\n    mira_uart_tx_unlock();\n    return (err < 0) ? err : index;", 1)
text = text + overrides

with open(path, "w", encoding="utf-8", newline="\n") as f:
    f.write(text)
PY
}

# ak_print.c console_write() appends to the 32KB TX ring with an unprotected
# s_send_datlen++ while the console_tx task does s_send_datlen -= ret under
# drv_irq_store. A lost decrement makes console_tx resend bytes it already
# sent, shifted by the head advance: the "same sentence repeated one char
# later" garbage in early boot logs. Append under drv_irq_store instead.
mira_patch_kernel_console_ring()
{
    local kroot=$1
    local akp="$kroot/vendor/anyka/soc/drivers/ak_print.c"
    test -f "$akp" || { echo "Mira: ak_print.c not found, skip console ring patch"; return 0; }
    grep -q 'MIRA: console ring irq' "$akp" && return 0
    if ! command -v python3 >/dev/null 2>&1 ; then
        echo "ERROR: python3 required for mira_patch_kernel_console_ring"
        return 1
    fi
    echo "Mira: patch kernel ak_print.c (atomic ring append + sync UART drain)"
    python3 - "$akp" <<'PY'
import sys

path = sys.argv[1]
with open(path, encoding="utf-8", errors="replace") as f:
    text = f.read().replace("\r\n", "\n").replace("\r", "\n")

old = """    /* cache log */
    if(console_use_buffer_flg){
        for(i = 0; i < len; i++){
            while(s_send_datlen >= CONSOLE_SEND_BUFLEN)
                drv_os_msleep(5);
            wpos = (s_send_head + s_send_datlen) & CONSOLE_SEND_MASK;
            s_send_buf[wpos] = data[i];
            s_send_datlen++;
        }
        return i;
    }"""
new = """    /* cache log */
    if(console_use_buffer_flg){
        /* MIRA: console ring irq - append must not race console_tx's
         * s_send_datlen -= ret, and a whole write stays contiguous. */
        unsigned long flags;

        while(i < len){
            flags = drv_irq_store();
            if(s_send_datlen >= CONSOLE_SEND_BUFLEN){
                drv_irq_restore(flags);
                /* flags is the caller's CPSR: ISR / irq-off callers cannot
                 * sleep for console_tx, so drop instead. */
                if((flags & 0x80) || (flags & 0x1f) == 0x12 || (flags & 0x1f) == 0x11)
                    return i;
                drv_os_msleep(5);
                continue;
            }
            while(i < len && s_send_datlen < CONSOLE_SEND_BUFLEN){
                wpos = (s_send_head + s_send_datlen) & CONSOLE_SEND_MASK;
                s_send_buf[wpos] = data[i++];
                s_send_datlen++;
            }
            drv_irq_restore(flags);
        }
        return i;
    }"""
if old not in text:
    print("mira_patch_kernel_console_ring: console_write anchor not found", file=sys.stderr)
    sys.exit(1)
text = text.replace(old, new, 1)

# Drain path: when buffer_flg=1, __hw_write is only used by console_tx (and
# flush). Using uart_write() (FIFO+IRQ) races with any cpu-mode poke and
# returns a short count → "send N, advance 1" shredding. Always sync-write.
old_hw = """        case default_uart:
            if(!s_ak_stdio.f_uart_init)
                break;
            if (console_use_buffer_flg) {
                wsize = uart_write(s_ak_stdio.uart_id, data, len);
                uart_wait_transmit_finish(s_ak_stdio.uart_id, 5);
            } else {
                wsize = uart_write_sync(s_ak_stdio.uart_id, data, len);
            }
            break;"""
new_hw = """        case default_uart:
            if(!s_ak_stdio.f_uart_init)
                break;
            /* MIRA: always uart_write_sync — fifo uart_write shreds lines. */
            wsize = uart_write_sync(s_ak_stdio.uart_id, data, len);
            break;"""
if old_hw not in text:
    print("mira_patch_kernel_console_ring: __hw_write anchor not found", file=sys.stderr)
    sys.exit(1)
text = text.replace(old_hw, new_hw, 1)

with open(path, "w", encoding="utf-8", newline="\n") as f:
    f.write(text)
PY
}

mira_maybe_patch_memmaps()
{
    # V1.02+ post_load.c maps the post region natively (k_mmap in the non-xip
    # branch); the static g_memmaps entries are only needed on V1.01.
    case "$REL_SOC_PLATFORM_DIR" in
        *V1.01*) mira_patch_kernel_memmaps "$1" ;;
    esac
}

mira_patch_kernel_memmaps()
{
    local kroot=$1
    local soc="$kroot/vendor/anyka/soc/aos/soc_impl.c"
    if test -f "$soc" && ! grep -q 'MIRA_POST_MMAP' "$soc" ; then
        echo "Mira: patch kernel soc_impl.c (map post-load region in g_memmaps)"
        if ! command -v python3 >/dev/null 2>&1 ; then
            echo "ERROR: python3 required for mira_patch_kernel_memmaps"
            return 1
        fi
        python3 - "$soc" <<'PY'
import sys

path = sys.argv[1]
with open(path, encoding="utf-8", errors="replace") as f:
    text = f.read().replace("\r\n", "\n").replace("\r", "\n")

if "MIRA_POST_MMAP" in text:
    sys.exit(0)

ext_anchor = "extern void         *_mmu_bss_heap_len;\n"
ext_block = (
    "/* MIRA_POST_MMAP: post-load region symbols */\n"
    "extern void         *_mmu_post_text_start;\n"
    "extern void         *_mmu_post_text_len;\n"
    "extern void         *_mmu_post_data_start;\n"
    "extern void         *_mmu_post_data_len;\n"
)
map_anchor = (
    "    {(uintptr_t)&_mmu_data_start, (uintptr_t)&_mmu_data_start, "
    "(size_t)&_mmu_data_len, MMU_ATTR_DATA},  /* data */\n"
)
map_block = (
    "    /* MIRA_POST_MMAP: map lazy post-load region at boot (inherited by all procs) */\n"
    "    {(uintptr_t)&_mmu_post_text_start, (uintptr_t)&_mmu_post_text_start, "
    "(size_t)&_mmu_post_text_len, MMU_ATTR_DATA},  /* post text+rodata */\n"
    "    {(uintptr_t)&_mmu_post_data_start, (uintptr_t)&_mmu_post_data_start, "
    "(size_t)&_mmu_post_data_len, MMU_ATTR_DATA},  /* post data */\n"
)

if ext_anchor not in text or map_anchor not in text:
    print("mira_patch_kernel_memmaps: anchors not found", file=sys.stderr)
    sys.exit(1)

text = text.replace(ext_anchor, ext_anchor + ext_block, 1)
text = text.replace(map_anchor, map_anchor + map_block, 1)

with open(path, "w", encoding="utf-8", newline="\n") as f:
    f.write(text)
PY
    fi
}

mira_patch_kernel_build_scripts()
{
    local kroot=$1
    local gac="$kroot/build/scripts/gen_auto_code.py"
    if test -f "$gac" ; then
        sed -i 's/open(os.path.join(root, include), "r")/open(os.path.join(root, include), "r", encoding="latin-1")/g' "$gac"
        sed -i 's/open(os.path.join(root, source), "r")/open(os.path.join(root, source), "r", encoding="latin-1")/g' "$gac"
        sed -i 's/open(sys.argv\[1\], "r")/open(sys.argv[1], "r", encoding="latin-1")/g' "$gac"
    fi
    local kbs="$kroot/build/scripts/build_kernel.sh"
    if test -f "$kbs" && ! grep -q 'MIRA_PATCH_USPACE_TREES' "$kbs" ; then
        local _tmp
        _tmp=$(mktemp)
        {
            head -n 1 "$kbs"
            echo "# MIRA_PATCH_USPACE_TREES"
            echo "bash $_MIRA_SCRIPT_DIR/mira_patch_kernel_uspace_trees.sh || true"
            tail -n +2 "$kbs"
        } > "$_tmp"
        mv "$_tmp" "$kbs"
    fi
    if test -f "$kbs" && grep -q 'buildtool distclean' "$kbs" ; then
        sed -i 's/^\$buildtool distclean; \$buildtool/\$buildtool/' "$kbs"
    fi
    mira_patch_kernel_out_bin_check "$kbs"
    if test -f "$kbs" ; then
        chmod +x "$kbs"
    fi
    local mpg="$kroot/build/scripts/map_parse_gcc.py"
    if test -f "$mpg" ; then
        if grep -q 'reduce(' "$mpg" && ! grep -q 'functools import reduce' "$mpg" ; then
            sed -i '1a from functools import reduce' "$mpg"
        fi
        sed -i 's/reduce(lambda x,y:x+y, map(ram_size_def, sections))/reduce(lambda x,y:x+y, map(ram_size_def, sections), 0)/g' "$mpg"
        sed -i 's/reduce(lambda x,y:x+y, map(rom_size_def, sections))/reduce(lambda x,y:x+y, map(rom_size_def, sections), 0)/g' "$mpg"
    fi
}

mira_patch_kernel_host_python()
{
    local kroot=$1
    local f
    for f in "$kroot/build/cmd/python"/*.py "$kroot/build/scripts"/*.py ; do
        test -f "$f" || continue
        if grep -qE '^[[:space:]]*print[[:space:]]+[^=(]' "$f" 2>/dev/null ; then
            sed -i -E 's/^([[:space:]]*)print[[:space:]]+(.+)$/\1print(\2)/' "$f"
        fi
        if grep -qE '\bfile\(' "$f" 2>/dev/null ; then
            sed -i 's/\bfile(/open(/g' "$f"
        fi
    done
}

mira_fix_kernel_defconfig()
{
    local def="$1"
    if test ! -f "$def" ; then
        return 0
    fi
    if ! grep -q '^AOS_BOARD_SKY3918AV130_MK=y' "$def" ; then
        echo "Patch kernel defconfig: enable AOS_BOARD_SKY3918AV130_MK"
        printf '\nAOS_BOARD_SKY3918AV130_MK=y\n' >> "$def"
    fi
}

mira_patch_kernel_skip_sdk_uspace_libs()
{
    local kroot=$1
    local bks="$kroot/build/scripts/build_kernel.sh"
    test -f "$bks" || return 0
    if grep -q 'MIRA_SKIP_SDK_USPACE_LIBS' "$bks" ; then
        return 0
    fi
    echo "Mira: skip SDK build_uspace.sh alios_libs/aos_libs (user app is Celestia user.strip.elf)"
    # V1.01 calls it "alios_libs", V1.03 renamed to "aos_libs" — match both.
    sed -i -E '/^[[:space:]]*(\.\/)?build_uspace\.sh (alios|aos)_libs/s/^/# MIRA_SKIP_SDK_USPACE_LIBS: /' "$bks"
}

mira_apply_project_soc_knobs()
{
    # Surface the Sky39AV130 V1.03 config knobs (CONFIG_XIP / CONFIG_XIP_KERNEL
    # / CONFIG_DDR_16M / CONFIG_DDR_32M / CONFIG_CPU_CODE_MODE) from the
    # project config.mk (SSOT) into the staged SDK config.mk. Needed because
    # the board overlay replaces the vendor config.mk wholesale, dropping the
    # V1.03 additions; V1.01 ignores the extra keys.
    local proj_config="$SRC_DIR/$REL_PROJECT_DIR/config.mk"
    local key val
    for key in CONFIG_XIP CONFIG_XIP_KERNEL CONFIG_DDR_16M CONFIG_DDR_32M CONFIG_CPU_CODE_MODE; do
        val=$(grep "^${key}\ *[?:]\{0,1\}=\ *" "$proj_config" 2>/dev/null | cut -d '=' -f2 | tr -d ' \r\n' | tail -1)
        test -n "$val" || continue
        if grep -qE "^${key}=" "$SDK_BUILD/config.mk" ; then
            sed -i "s|^${key}=.*|${key}=${val}|" "$SDK_BUILD/config.mk"
        else
            echo "${key}=${val}" >> "$SDK_BUILD/config.mk"
        fi
    done
}

mira_flatten_isa_libs()
{
    # SDK >= V1.02 (release_id V1.03 layout) ships prebuilt sets as
    #   <area>/dep_lib/{arm,thumb}/, platform/lib_isa/{arm,thumb}/,
    #   os/driver_isa/{arm,thumb}/
    # and auto_build.sh flattens the CONFIG_CPU_CODE_MODE set to the top-level
    # dirs that the kernel glob / user link / link_intall consume. Mirror that
    # here on the SDK_BUILD staging copy only (vendor tree stays read-only).
    # Old flat layout (V1.01): no {arm,thumb} subdirs -> nothing to do.
    local mode=${CONFIG_CPU_CODE_MODE:-arm}
    local src dst
    for src in "$SDK_BUILD/os/dep_lib" "$SDK_BUILD/platform/dep_lib" \
               "$SDK_BUILD/platform/lib_isa" "$SDK_BUILD/os/driver_isa"; do
        test -d "$src/arm" || test -d "$src/thumb" || continue
        if test ! -d "$src/$mode" ; then
            echo "ERROR: $src/$mode not found (CONFIG_CPU_CODE_MODE=$mode)"
            exit 1
        fi
        dst=$src
        case "$src" in
            */lib_isa) dst="${src%lib_isa}lib" ;;
            */driver_isa) dst="${src%driver_isa}driver" ;;
        esac
        echo "Selecting $mode libraries: $src/$mode -> $dst"
        mkdir -p "$dst"
        rm -f "$dst"/*.a
        cp -f "$src/$mode"/*.a "$dst/" || exit 1
    done
}

tar_gz_dir()
{
    src_file=$1
    dest_dir=$2
    if test ! -f "$src_file" ; then
        echo "ERROR: missing $src_file"
        exit 1
    fi
    rel_tar_dir=$(tar -tf "$src_file" | head -n 1 | xargs | sed 's|/*$||')
    need_extract=0
    if test ! -e "$dest_dir/$rel_tar_dir" ; then
        need_extract=1
    elif test "$rel_tar_dir" = "kernel" ; then
        if test ! -x "$dest_dir/kernel/build/cmd/linux64/dash" \
            || test ! -f "$dest_dir/kernel/build/simplebuild/make.py" ; then
            echo "Warning: incomplete kernel tree, re-extract $src_file"
            rm -rf "$dest_dir/kernel"
            need_extract=1
        fi
    elif test "$rel_tar_dir" = "uboot" && test ! -f "$dest_dir/uboot/Makefile" ; then
        echo "Warning: incomplete uboot tree, re-extract $src_file"
        rm -rf "$dest_dir/uboot"
        need_extract=1
    fi
    if test "$need_extract" -eq 1 ; then
        echo "$src_file -> $dest_dir"
        mkdir -p "$dest_dir"
        tar xfz "$src_file" -C "$dest_dir"
    fi
}

process_wifi_driver() {
    rm -rf "$DRIVER_INSTALL_DIR"/link/*wifi* 2>/dev/null || true
    if test -z "$CONFIG_WIFI_TYPE" || test "$CONFIG_WIFI_TYPE" = "NO_WIFI" ; then
        return 0
    fi
    if test "$CONFIG_WIFI_TYPE" = rtl8188ftv ; then
        cp -f "$DRIVER_INSTALL_DIR"/libdrv_wifi_*"$CONFIG_WIFI_TYPE"*.a "$DRIVER_INSTALL_DIR"/link
    else
        cp -f "$DRIVER_INSTALL_DIR"/libdrv_wifi_*"$CONFIG_WIFI_TYPE".a "$DRIVER_INSTALL_DIR"/link
    fi
}

process_sensor_driver() {
    OLD_IFS="$IFS"
    IFS=","
    # shellcheck disable=SC2206
    sensor_list=($CONFIG_CIS_TYPE)
    IFS=$OLD_IFS
    rm -rf "$DRIVER_INSTALL_DIR"/link/libdrv_sensor_*.a
    for var in "${sensor_list[@]}" ; do
        cp -f "$DRIVER_INSTALL_DIR"/libdrv_sensor_"$var".a "$DRIVER_INSTALL_DIR"/link
    done
}

process_driver_lib()
{
    # Mirror V1.03 auto_build.sh process_driver_lib (quick_start gate + link_intall).
    if test ! -f "$CONFIG_TOP_DIR/configs/$CONFIG_DRIVER_FILE" ; then
        echo "ERROR: driver defconfig missing: $CONFIG_TOP_DIR/configs/$CONFIG_DRIVER_FILE"
        exit 1
    fi
    cp -f "$CONFIG_TOP_DIR/configs/$CONFIG_DRIVER_FILE" "$DRIVER_INSTALL_DIR/.config"

    # CONFIG_DRV_QUICK_START=y requires libdrv_quick_start.a in the SDK package;
    # with quick start off the lib may be absent (it is not linked in).
    if grep -q '^CONFIG_DRV_QUICK_START=y' "$DRIVER_INSTALL_DIR/.config" 2>/dev/null && \
       test ! -f "$DRIVER_INSTALL_DIR/libdrv_quick_start.a" ; then
        echo "process_driver_lib: libdrv_quick_start.a not found in $DRIVER_INSTALL_DIR"
        echo "process_driver_lib: SDK package is incomplete, rebuild/repackage SDK"
        exit 1
    fi

    (
        cd "$DRIVER_INSTALL_DIR"
        rm -rf link
        mkdir -p link
        # Link quick_start only when fast launch is on; otherwise force it off.
        quick_start_link=
        if test "$CONFIG_FAST_LAUNCH" != "y" ; then
            quick_start_link="CONFIG_DRV_QUICK_START=n"
        fi
        # shellcheck disable=SC2086
        make link_intall $quick_start_link || exit 1
    )
    process_wifi_driver
    process_sensor_driver
}

SDK_SRC="$SRC_DIR/$REL_SOC_PLATFORM_DIR"
SDK_BUILD="$BUILD_SRC_DIR/$REL_SOC_PLATFORM_DIR"
PROJ_BOARD="$SRC_DIR/$REL_PROJECT_DIR/$REL_SOC_PLATFORM_DIR/board/$CONFIG_BOARD"
PROJ_RULES="$SRC_DIR/$REL_PROJECT_DIR/$REL_SOC_PLATFORM_DIR/rules.mk"

mkdir -p "$SDK_BUILD"
cd "$SDK_BUILD"

if test ! -f "$PROJ_BOARD/config.mk" ; then
    echo "ERROR: board config missing: $PROJ_BOARD/config.mk"
    exit 1
fi
cp -f "$PROJ_BOARD/config.mk" "$SDK_BUILD/config.mk"
tr -d '\r' < "$SDK_BUILD/config.mk" > "$SDK_BUILD/config.mk.lf"
mv -f "$SDK_BUILD/config.mk.lf" "$SDK_BUILD/config.mk"

tar_gz_dir "$SDK_SRC/os/kernel.tar.gz" "$SDK_BUILD/os"
tar_gz_dir "$SDK_SRC/os/uboot.tar.gz" "$SDK_BUILD/os"
tar_gz_dir "$SDK_SRC/rootfs/rootfs.tar.gz" "$SDK_BUILD/rootfs"
# V1.03 auto_build.sh: driver_src.tar.gz carries wifi firmware bins for
# build_rootfs; extract only when the package ships it.
if test -f "$SDK_SRC/os/driver_src.tar.gz" ; then
    tar_gz_dir "$SDK_SRC/os/driver_src.tar.gz" "$SDK_BUILD/os"
fi

copy_dir "$SDK_SRC/rootfs" "$SDK_BUILD/rootfs"
copy_dir "$SDK_SRC/scripts" "$SDK_BUILD/scripts"
copy_dir "$SDK_SRC/tools" "$SDK_BUILD/tools"
copy_dir "$SDK_SRC/configs" "$SDK_BUILD/configs"
PROJ_CONFIGS="$SRC_DIR/$REL_PROJECT_DIR/$REL_SOC_PLATFORM_DIR/configs"
if test -d "$PROJ_CONFIGS" ; then
    copy_dir "$PROJ_CONFIGS" "$SDK_BUILD/configs"
fi
copy_dir "$SDK_SRC/os/driver" "$SDK_BUILD/os/driver"
# SDK >= V1.02 ships driver libs under os/driver_isa/{arm,thumb}/ (flat layout
# in V1.01); stage it so the ISA flatten below can pick the right set.
# Matches auto_build.sh prepare_dep_lib: driver_isa/{arm,thumb} -> os/driver.
copy_dir "$SDK_SRC/os/driver_isa" "$SDK_BUILD/os/driver_isa"
copy_dir "$SDK_SRC/os/dep_lib" "$SDK_BUILD/os/dep_lib"
copy_dir "$SDK_SRC/os/dtc" "$SDK_BUILD/os/dtc"
copy_dir "$SDK_SRC/platform" "$SDK_BUILD/platform"

cp -f "$SDK_SRC/rules.mk" "$SDK_BUILD/rules.mk"
if test -f "$PROJ_RULES" ; then
    cp -f "$PROJ_RULES" "$SDK_BUILD/rules.mk"
fi
cp -f "$SDK_SRC/aos_user.ld" "$SDK_BUILD/aos_user.ld"
cp -f "$SDK_SRC/Makefile" "$SDK_BUILD/Makefile"
mkdir -p "$SDK_BUILD/image"

cp -rf "$PROJ_BOARD"/* "$SDK_BUILD/"

if test -d "$PROJ_BOARD/dts" && ls "$PROJ_BOARD"/dts/*.dts >/dev/null 2>&1 ; then
    mkdir -p "$SDK_BUILD/os/dtc/dts"
    cp -f "$PROJ_BOARD"/dts/*.dts "$SDK_BUILD/os/dtc/dts/"
fi

# Project SOC knobs must be applied AFTER the wholesale board copy above (the
# board overlay's config.mk would otherwise overwrite the injected keys).
mira_apply_project_soc_knobs

mira_ensure_kernel_tree "$SDK_BUILD/os" "$SDK_SRC/os/kernel.tar.gz"

tr -d '\r' < "$SDK_BUILD/config.mk" > "$SDK_BUILD/config.mk.lf"
mv -f "$SDK_BUILD/config.mk.lf" "$SDK_BUILD/config.mk"
# shellcheck disable=SC1091
source "$SDK_BUILD/config.mk"

# Flatten arm/thumb library sets before uboot/driver/kernel builds consume them.
mira_flatten_isa_libs

mira_setup_toolchain "$SRC_DIR" || exit 1
if grep -q '^CONFIG_TOOLCHAIN_PATH=' "$SDK_BUILD/config.mk" ; then
    sed -i "s|^CONFIG_TOOLCHAIN_PATH=.*|CONFIG_TOOLCHAIN_PATH=$MIRA_TOOLCHAIN_ROOT|" "$SDK_BUILD/config.mk"
else
    echo "CONFIG_TOOLCHAIN_PATH=$MIRA_TOOLCHAIN_ROOT" >> "$SDK_BUILD/config.mk"
fi
export CONFIG_TOOLCHAIN_PATH="$MIRA_TOOLCHAIN_ROOT"

mkdir -p "$SOC_PLATFORM_INSTALL_DIR"
cp -rf "$SDK_BUILD/platform"/* "$SOC_PLATFORM_INSTALL_DIR/"

echo "Building uboot CONFIG_FAST_LAUNCH=${CONFIG_FAST_LAUNCH} MAKEFLAGS=-j${MIRA_UBOOT_JOBS:-1}..."
_uboot_makeflags=${MAKEFLAGS:-}
export MAKEFLAGS=-j"${MIRA_UBOOT_JOBS:-1}"
if test "$CONFIG_FAST_LAUNCH" = y ; then
    ./scripts/build_uboot.sh spl
else
    ./scripts/build_uboot.sh normal
fi
export MAKEFLAGS="${_uboot_makeflags}"

echo "Linking kernel driver libraries..."
process_driver_lib

echo "Re-staging kernel tree for compile..."
rm -rf "$SDK_BUILD/os/kernel"
tar xzf "$SDK_SRC/os/kernel.tar.gz" -C "$SDK_BUILD/os"
mira_ensure_kernel_tree "$SDK_BUILD/os" "$SDK_SRC/os/kernel.tar.gz"
mira_patch_kernel_uspace "$SDK_BUILD/os/kernel"
mira_patch_kernel_uart_tx_lock "$SDK_BUILD/os/kernel"
mira_patch_kernel_print_lock "$SDK_BUILD/os/kernel"
mira_patch_kernel_console_ring "$SDK_BUILD/os/kernel"
mira_patch_kernel_cli_console_lock "$SDK_BUILD/os/kernel"
# Interactive serial CLI only with the runtime console on (product config.mk SSOT).
if grep -qE '^CONFIG_FW_RUNTIME_CONSOLE[[:space:]]*=[[:space:]]*y' "$SRC_DIR/$REL_PROJECT_DIR/config.mk" 2>/dev/null ; then
    mira_patch_kernel_cli_start "$SDK_BUILD/os/kernel"
    mira_patch_kernel_uart_console_poll "$SDK_BUILD/os/kernel"
else
    echo "Mira: CONFIG_FW_RUNTIME_CONSOLE != y, skip uart cli start"
fi
mira_maybe_patch_memmaps "$SDK_BUILD/os/kernel"
mira_patch_kernel_skip_sdk_uspace_libs "$SDK_BUILD/os/kernel"
mira_fix_kernel_defconfig "$SDK_BUILD/os/kernel/vendor/anyka/configs/anyka_ak3918av130_defconfig"

if ! command -v python3 >/dev/null 2>&1 ; then
    echo "ERROR: python3 is required for the kernel host scripts"
    exit 1
fi
export PYTHON=python3

if test ! -x "$SDK_BUILD/os/kernel/build/cmd/linux64/dash" ; then
    echo "ERROR: kernel host tool dash missing after staging"
    exit 1
fi

echo "Building kernel..."
bash "$_MIRA_SCRIPT_DIR/mira_patch_kernel_uspace_trees.sh" || true
set +e
# Point the Aos mk build at $SDK_BUILD: its out tree (alios_kernel@...-mkkernel)
# then sits beside image/ instead of buried under os/kernel/out or at $BUILD_SRC_DIR.
env BUILD_DIR="$SDK_BUILD" ./scripts/build_kernel.sh all
_kr=$?
set -e
if test "$_kr" -ne 0 ; then
    # SDK >= V1.02 renames alios_kernel@ -> aos_kernel@; accept either.
    _kb=""
    for _kp in aos_kernel@ alios_kernel@ ; do
        test -f "$SDK_BUILD/${_kp}sky3918av130-mkkernel/binary/${_kp}sky3918av130-mk.kernel.bin" || continue
        _kb="$SDK_BUILD/${_kp}sky3918av130-mkkernel/binary/${_kp}sky3918av130-mk.kernel.bin"
        break
    done
    if test -n "$_kb" ; then
        echo "Mira: kernel.bin under SDK_BUILD; installing images and uImage..."
        cp -f "$_kb" "$SDK_BUILD/image/aos.bin"
        cp -f "${_kb%.bin}.elf" "$SDK_BUILD/image/aos.elf" 2>/dev/null || true
        cp -f "${_kb%.bin}.map" "$SDK_BUILD/image/aos.map" 2>/dev/null || true
        env BUILD_DIR="$SDK_BUILD" ./scripts/build_kernel.sh image || exit 1
    else
        exit 1
    fi
fi

echo "Building DTB..."
./scripts/build_dtb.sh all
