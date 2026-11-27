/*
 * OV8856 fast-boot sensor driver for AV200 (nova / 4-lane 1440Mbps)
 *
 * V3.00 SDK 的 fastsys 只带 sc450ai、gc 系列、imx 系列等型号，nova 用的 OV8856 需要单独
 * 移植进来：初始化表取自内核 drivers/media/i2c/ov8856.c 的 mode_3280x2464_regs
 * （0x3018=0x72，即 1440Mbps，和 nova 预编译 sensor_ov8856.ko 的
 * MIPI_LANES=4 MAX_FPS=20 参数一致）。
 */

#include "ak_sensor.h"
#include "ak_sensor_internal.h"

#include "sensor_init_para.h"

#define OV8856_CHIP_ID_H        0x88
#define OV8856_CHIP_ID_L        0x5a
#define OV8856_SENSOR_ID        0x885a

#define EXP_EFFECT_FRAMES       1
#define A_GAIN_EFFECT_FRAMES    1
#define D_GAIN_EFFECT_FRAMES    1

#define EXP_EN                  (1)
#define GAIN_EN                 (1)

#define SENSOR_POWER_LEVEL      1
#define SENSOR_RESET_LEVEL      0

/**
 * snsr_detect - 读 0x300a/0x300b 校验 OV8856 ID(0x885a)
 */
static bool snsr_detect(struct sensor_device *dev)
{
    int value;
    int id = 0;

    value = ak_sensor_i2c_read(dev, 0x300a);
    if (value < 0) {
        pr_err("ov8856: read sensor id H failed, ret=%d\n", value);
        return false;
    }
    id |= (value & 0xff) << 8;

    value = ak_sensor_i2c_read(dev, 0x300b);
    if (value < 0) {
        pr_err("ov8856: read sensor id L failed, ret=%d\n", value);
        return false;
    }
    id |= (value & 0xff);

    if (id == OV8856_SENSOR_ID)
        return true;

    pr_err("ov8856: unexpected id 0x%04x\n", id);
    return false;
}

static int snsr_config_init_sequence(struct sensor_device *dev, AK_ISP_SENSOR_INIT_PARA *init_param)
{
    return ak_sensor_config_init_sequence_common(dev, init_param);
}

static int snsr_stream_on(struct sensor_device *dev)
{
    return ak_sensor_i2c_write(dev, 0x0100, 0x01);
}

static int snsr_stream_off(struct sensor_device *dev)
{
    return ak_sensor_i2c_write(dev, 0x0100, 0x00);
}

static int snsr_get_max_exp_for_fps(struct sensor_device *dev, int fps);

/**
 * snsr_update_exp_time - 曝光，单位与快启 AE 一致：半行
 *
 * OV8856 的 0x3500[3:0]/0x3501/0x3502 是 1/16 行单位，所以半行值要 *8。
 */
static int snsr_update_exp_time(struct sensor_device *dev, unsigned int exp_time)
{
    unsigned int val = exp_time;
    int max_exp;

    if (!dev || !dev->cur_snsr_mode)
        return -EINVAL;

    max_exp = snsr_get_max_exp_for_fps(dev, dev->fps_info.current_fps);
    if (max_exp <= 0)
        max_exp = dev->cur_snsr_mode->max_exp;

    if (val < 4)
        val = 4;
    else if (val > (unsigned int)max_exp)
        val = (unsigned int)max_exp;

    val *= 8;
    if (val > 0xFFFFF)
        val = 0xFFFFF;

#if EXP_EN
    ak_sensor_i2c_write(dev, 0x3500, (val >> 16) & 0x0f);
    ak_sensor_i2c_write(dev, 0x3501, (val >> 8) & 0xff);
    ak_sensor_i2c_write(dev, 0x3502, val & 0xff);
#endif

    return 0;
}

/**
 * snsr_update_a_gain - 模拟增益，入参口径 256 = 1x
 *
 * OV8856 0x3508/0x3509 是 16bit gain，128 = 1x（0x80）。
 */
static int snsr_update_a_gain(struct sensor_device *dev, unsigned int gain)
{
    unsigned int again;

    again = gain * 128 / 256;
    if (again < 0x80)
        again = 0x80;
    if (again > 0x4000)
        again = 0x4000;

#if GAIN_EN
    ak_sensor_i2c_write(dev, 0x3508, (again >> 8) & 0xff);
    ak_sensor_i2c_write(dev, 0x3509, again & 0xff);
#endif

    return 0;
}

static int snsr_set_frame_rate(struct sensor_device *dev, int fps)
{
    unsigned int val;

    if (!dev || !dev->cur_snsr_mode)
        return -EINVAL;

    if (fps > dev->cur_snsr_mode->max_fps)
        fps = dev->cur_snsr_mode->max_fps;
    if (fps <= 0)
        return -EINVAL;

    val = dev->cur_snsr_mode->pixclk / dev->cur_snsr_mode->line_length / fps;
    if (val > 0x7fff)
        val = 0x7fff;

    ak_sensor_i2c_write(dev, 0x380e, (val >> 8) & 0xff);
    ak_sensor_i2c_write(dev, 0x380f, val & 0xff);

    return 0;
}

static int snsr_get_frame_rate(struct sensor_device *dev)
{
    int val;
    int vts = 0;

    if (!dev || !dev->cur_snsr_mode)
        return -EINVAL;

    val = ak_sensor_i2c_read(dev, 0x380e);
    if (val < 0)
        return -EIO;
    vts |= (val & 0xff) << 8;

    val = ak_sensor_i2c_read(dev, 0x380f);
    if (val < 0)
        return -EIO;
    vts |= val & 0xff;

    if (!vts)
        return -EIO;

    return dev->cur_snsr_mode->pixclk / dev->cur_snsr_mode->line_length / vts;
}

/**
 * snsr_get_max_exp_for_fps - 最大曝光，半行单位（上限 2*VTS-8）
 */
static int snsr_get_max_exp_for_fps(struct sensor_device *dev, int fps)
{
    int vts;

    if (!dev || !dev->cur_snsr_mode || !fps)
        return -EINVAL;

    vts = dev->cur_snsr_mode->pixclk / dev->cur_snsr_mode->line_length / fps;

    return (vts - 4) * 2;
}

static struct sensor_ops snsr_ops = {
    .detect                 = snsr_detect,
    .config_init_sequence   = snsr_config_init_sequence,
    .stream_on              = snsr_stream_on,
    .stream_off             = snsr_stream_off,
    .update_exp_time        = snsr_update_exp_time,
    .update_a_gain          = snsr_update_a_gain,
    .get_frame_rate         = snsr_get_frame_rate,
    .set_frame_rate         = snsr_set_frame_rate,
    .get_max_exp_for_fps    = snsr_get_max_exp_for_fps,
};

static struct sensor_mode snsr_modes[] = {
    {   /* 3280x2464@20fps, RAW10, 4-lane 1440Mbps; hts=1928 vts=2488 */
        .mode_id = SNSR_MODE_ID_NORMAL,
        .pixclk = 95934080,          /* 1928 * 2488 * 20 */
        .frame_length = 2488,
        .line_length = 1928,
        .sensor_valid_offset_x = 0,
        .sensor_valid_offset_y = 0,
        .sensor_output_width = 3280,
        .sensor_output_height = 2464,
        .max_fps = 20,
        .max_exp = (2488 - 4) * 2,
        .max_again_x = 16,
        .max_dgain_x = 1,
        .raw_pixel_bits = 10,
        .init_param = {
            .reg_info = (AK_ISP_SENSOR_REG_INFO *)ov8856_3280x2464_20fps_4lane_10bit_master,
            .num = ARRAY_SIZE(ov8856_3280x2464_20fps_4lane_10bit_master) / 2,
        },
    },
};

static struct sensor_driver snsr_drv = {
    .name               = "ov8856",
    .sensor_id          = OV8856_SENSOR_ID,
    .sensor_mclk        = 24,
    .regaddr_bytes      = 2,
    .rd_regval_bytes    = 1,
    .wr_regval_bytes    = 1,
    .regval_endian      = BIG_ENDIAN,
    .exp_effect_frames  = EXP_EFFECT_FRAMES,
    .a_gain_effect_frames = A_GAIN_EFFECT_FRAMES,
    .d_gain_effect_frames = D_GAIN_EFFECT_FRAMES,
    .bus_if             = MIPI_INTERFACE,
    .data_fmt           = DATA_FMT_RAW,
    .io_level           = IO_LEVEL_1V8,
    .dual_sync_mode     = DUAL_SYNC_PWM_FREQ_FIXED,
    .raw_format         = RAW_BAYER_BGGR,
    .mipi_mbps          = 1440,
    .snsr_modes         = snsr_modes,
    .snsr_mode_cnt      = ARRAY_SIZE(snsr_modes),
    .ops                = &snsr_ops,
};

static int __init snsr_module_init(void)
{
    pr_err("%s OV8856\n", __func__);
    ak_register_sensor_drv(&snsr_drv);
    return 0;
}

static void __exit snsr_module_exit(void)
{
    ak_unregister_sensor_drv(&snsr_drv);
}

module_init(snsr_module_init);
module_exit(snsr_module_exit);

MODULE_DESCRIPTION("OV8856 sensor driver (nova fast boot)");
