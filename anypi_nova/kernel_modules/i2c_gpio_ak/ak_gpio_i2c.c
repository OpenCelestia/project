/*
 * ak_gpio_i2c.c - Nova 专用: 在任意两个 GPIO 上位拆(bit-bang)出一条 I2C 总线
 *
 * 背景: 38.13 产品板 I2C2 控制器为单 pad 对复用, 触摸(GT911, 53/54)与
 * IMU(SC7U22, 17/18)不能同时挂硬件 I2C2。本模块保持 17/18 为 GPIO 功能,
 * 用 i2c-algo-bit 位拆协议为 IMU 提供独立总线。
 *
 * 用法: 先 insmod i2c-algo-bit.ko 再 insmod ak_gpio_i2c.ko sda_pin=18 scl_pin=17
 * 依赖: i2c-algo-bit 模块 (i2c_bit_add_bus)，与本模块同目录一起编译
 */
#include <linux/module.h>
#include <linux/init.h>
#include <linux/i2c.h>
#include <linux/i2c-algo-bit.h>
#include <linux/gpio.h>
#include <linux/platform_device.h>

static int sda_pin = 18;
static int scl_pin = 17;
static int udelay = 5;      /* 位周期半长 us: 5 ≈ 100kHz */
static int timeout = 100;   /* SCL 卡死等待 ms */

module_param(sda_pin, int, S_IRUGO);
module_param(scl_pin, int, S_IRUGO);
module_param(udelay, int, S_IRUGO);
module_param(timeout, int, S_IRUGO);
MODULE_PARM_DESC(sda_pin, "SDA gpio number (default 18)");
MODULE_PARM_DESC(scl_pin, "SCL gpio number (default 17)");

struct ak_bit_priv {
    int sda;
    int scl;
};

/*
 * 开漏(open-drain)语义，与 i2c-gpio 相同：
 *   拉低 = direction_output(pin, 0)；释放 = direction_input(pin)（外部 4.7K 上拉拉高）。
 * 不可推挽输出高——SDA 的 ACK 位/SCL 时钟拉伸期间从机会拉低，
 * 主机推挽驱高会与之对顶（过流且读不到正确的线状态）。
 */
static void ak_setsda(void *data, int state)
{
    struct ak_bit_priv *p = data;

    if (state)
        gpio_direction_input(p->sda);
    else
        gpio_direction_output(p->sda, 0);
}

static void ak_setscl(void *data, int state)
{
    struct ak_bit_priv *p = data;

    if (state)
        gpio_direction_input(p->scl);
    else
        gpio_direction_output(p->scl, 0);
}

static int ak_getsda(void *data)
{
    struct ak_bit_priv *p = data;

    gpio_direction_input(p->sda);
    return gpio_get_value(p->sda);
}

static int ak_getscl(void *data)
{
    struct ak_bit_priv *p = data;

    gpio_direction_input(p->scl);
    return gpio_get_value(p->scl);
}

static struct ak_bit_priv ak_priv;
static struct i2c_algo_bit_data ak_bit_data;
static struct i2c_adapter ak_adapter;

static int __init ak_gpio_i2c_init(void)
{
    int ret;

    ret = gpio_request(sda_pin, "ak-gpio-i2c-sda");
    if (ret) {
        pr_err("ak_gpio_i2c: request sda gpio%d fail %d\n", sda_pin, ret);
        return ret;
    }
    ret = gpio_request(scl_pin, "ak-gpio-i2c-scl");
    if (ret) {
        gpio_free(sda_pin);
        pr_err("ak_gpio_i2c: request scl gpio%d fail %d\n", scl_pin, ret);
        return ret;
    }

    ak_priv.sda = sda_pin;
    ak_priv.scl = scl_pin;

    /*
     * 关键：i2c-algo-bit 调回调时传的第一个参数是本结构体的 data 字段
     * （bit_setsda: data->setsda(data->data, val)），不是 adapter 的 algo_data。
     * 漏设此字段 = 回调收到 NULL -> p->sda 解引用 NULL（实测 probe 首次
     * 传输即 oops, badaddr=0）。
     */
    ak_bit_data.data = &ak_priv;
    ak_bit_data.setsda = ak_setsda;
    ak_bit_data.setscl = ak_setscl;
    ak_bit_data.getsda = ak_getsda;
    ak_bit_data.getscl = ak_getscl;
    ak_bit_data.udelay = udelay;
    ak_bit_data.timeout = timeout;

    ak_adapter.owner = THIS_MODULE;
    ak_adapter.class = I2C_CLASS_HWMON;
    ak_adapter.algo_data = &ak_bit_data;
    ak_adapter.dev.parent = NULL;
    strlcpy(ak_adapter.name, "ak-gpio-i2c", sizeof(ak_adapter.name));

    ret = i2c_bit_add_bus(&ak_adapter);
    if (ret) {
        pr_err("ak_gpio_i2c: add bus fail %d\n", ret);
        gpio_free(sda_pin);
        gpio_free(scl_pin);
        return ret;
    }
    pr_info("ak_gpio_i2c: bus ready on gpio sda=%d scl=%d\n", sda_pin, scl_pin);
    return 0;
}

static void __exit ak_gpio_i2c_exit(void)
{
    i2c_del_adapter(&ak_adapter);
    gpio_free(sda_pin);
    gpio_free(scl_pin);
    pr_info("ak_gpio_i2c: removed\n");
}

module_init(ak_gpio_i2c_init);
module_exit(ak_gpio_i2c_exit);
MODULE_LICENSE("GPL v2");
MODULE_DESCRIPTION("AK nova gpio bit-bang i2c bus for IMU");
