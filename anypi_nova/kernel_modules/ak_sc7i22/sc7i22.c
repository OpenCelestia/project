#include "ak_sc7i22.h"
#include "ak_sc7i22_umap.h"

static struct sc7i22_dev *sc7i22_device;

/* Forward declarations */
static int sc7i22_set_bank(struct sc7i22_dev *dev, u8 bank);
static int sc7i22_check_id(struct sc7i22_dev *dev);
static int sc7i22_soft_reset(struct sc7i22_dev *dev);
static int sc7i22_power_down(struct sc7i22_dev *dev);
static int sc7i22_power_up(struct sc7i22_dev *dev);

static int int_pin = 20;   /* 无 DT 时 IMU 中断脚, <=0 表示无中断(纯轮询) */
module_param(int_pin, int, S_IRUGO);
MODULE_PARM_DESC(int_pin, "IMU interrupt gpio (no-DT fallback), <=0 = polling only");

int ak_i2c_nopoll_read(struct i2c_adapter *adap,
            struct i2c_msg *msgs, int num);
int ak_no_pool_get_result(struct i2c_adapter *adap, unsigned char *buf, int length);

#define IS_QS_MODE(hw)   ((hw)->quick_start_flag == 1)



/**
*@brief: sc7i22_i2c_read
* i2c read func
*@param[in] struct sc7i22_dev *dev
*@param[in] uint8_t reg
*@param[in] uint8_t *buf
*@param[in] uint16_t len
*@return: int
**/
static int sc7i22_i2c_read(struct sc7i22_dev *dev, uint8_t reg, uint8_t *buf, uint16_t len)
{
    struct i2c_client *client;
    struct i2c_msg msgs[2];
    int ret;
    
    // 参数验证
    if (!dev || !buf || !len)
        return -EINVAL;
        
    client = dev->i2c;
    if (!client)
        return -EINVAL;
    
    // 写寄存器地址阶段
    msgs[0].addr = client->addr;
    msgs[0].flags = 0; // 写标志
    msgs[0].buf = &reg;
    msgs[0].len = 1;
    
    // 读数据阶段
    msgs[1].addr = client->addr;
    msgs[1].flags = I2C_M_RD; // 读标志
    msgs[1].buf = buf;
    msgs[1].len = len;

    ret = i2c_transfer(client->adapter, msgs, ARRAY_SIZE(msgs));

    if (ret < 0) {
        // 直接返回底层驱动返回的错误码
        dev_err(&client->dev, "%s: I2C transfer failed: %d reg:%0x\n", __func__, ret, reg);
        return ret;
    } else if (ret != ARRAY_SIZE(msgs)) {
        dev_err(&client->dev, "%s: I2C transfer incomplete: %d reg:%0x\n", __func__, ret, reg);
        return -EIO;
    }
    
    return 0;
}

/**
*@brief: sc7i22_i2c_write_byte
* i2c write func
*@param[in] struct sc7i22_dev *dev
*@param[in] uint8_t reg
*@param[in] uint8_t data
*@return: int
**/
static int sc7i22_i2c_write_byte(struct sc7i22_dev *dev, uint8_t reg, uint8_t data)
{
    struct i2c_client *client;
    uint8_t buf[2];
    struct i2c_msg msg;
    int ret;

    // 参数验证
    if (!dev)
        return -EINVAL;

    client = dev->i2c;
    if (!client)
        return -EINVAL;
    
    // 准备数据: [寄存器地址, 数据]
    buf[0] = reg;
    buf[1] = data;
    
    // 配置I2C消息
    msg.addr = client->addr;
    msg.flags = 0; // 写标志
    msg.buf = buf;
    msg.len = 2;   // 寄存器地址(1字节) + 数据(1字节)
    
    ret = i2c_transfer(client->adapter, &msg, 1);

    if (ret < 0) {
        // 直接返回底层驱动返回的错误码
        dev_err(&client->dev, "%s: I2C write failed: %d reg:0x%x\n", __func__, ret, reg);
        return ret;
    } else if (ret != 1) {
        dev_err(&client->dev, "%s: I2C write incomplete: %d reg:0x%x\n", __func__, ret, reg);
        return -EIO;
    }
    
    return 0;
}

/**
*@brief: sc7i22_ring_buffer_init
* Ring buffer functions
*@param[in] struct sc7i22_ring_buffer *buffer
*@param[in] unsigned int size
*@return: int
**/
static int sc7i22_ring_buffer_init(struct sc7i22_ring_buffer *buffer, unsigned int size)
{
    buffer->data = kzalloc(size * sizeof(struct sc7i22_data_packet), GFP_KERNEL);
    if (!buffer->data)
        return -ENOMEM;
    
    buffer->head = 0;
    buffer->timestamp_head = 0;
    buffer->tail = 0;
    buffer->size = size;
    spin_lock_init(&buffer->lock);

    return 0;
}

/**
*@brief: sc7i22_ring_buffer_reset
* Ring buffer functions
*@param[in] struct sc7i22_ring_buffer *buffer
*@return: int
**/
static int sc7i22_ring_buffer_reset(struct sc7i22_ring_buffer *ring)
{
    if (!ring->data)
        return -ENOMEM;
    
    ring->head = 0;
    ring->tail = 0;
    ring->timestamp_head = 0;

    return 0;
}

/**
 *@brief: sc7i22_read_drdy_status_work
 * Work queue handler to read SC7I22_DRDY_STATUS register
 *@param[in] struct work_struct *work
 *@return: void
 **/
static void sc7i22_read_data_work(struct work_struct *work)
{
    struct sc7i22_dev *dev = container_of(work, struct sc7i22_dev, work);
    int ret;
    int retry_cnt = 0;
    uint8_t raw_data[12];
    ktime_t timeout_ktime;

    mutex_lock(&dev->lock); 
    /* Read accelerometer and gyroscope data */
    do {
        ret = sc7i22_i2c_read(dev, SC7I22_DATA_START, raw_data, 12);
        retry_cnt++;
    } while (ret && retry_cnt < 2);
    mutex_unlock(&dev->lock); 

    if(!ret){
        /* 同步读成功：样本+时间戳入环形缓冲并唤醒读者 */
        uint32_t head, next;
        unsigned long irqflags;
        struct raw_data *entry;

        spin_lock_irqsave(&dev->ring_buffer.lock, irqflags);
        head = dev->ring_buffer.head;
        next = (head + 1) % dev->ring_buffer.size;
        entry = &dev->ring_buffer.data[head];
        memcpy(entry->raw_data, raw_data, 12);
        if (next == dev->ring_buffer.tail) {
            dev->ring_buffer.tail = (dev->ring_buffer.tail + 1) % dev->ring_buffer.size;
            dev->full_cover_cnt++;
        }
        entry->timestamp = ktime_get_ns();
        dev->ring_buffer.head = next;
        spin_unlock_irqrestore(&dev->ring_buffer.lock, irqflags);
        wake_up(&dev->data_ready);
    }

    if (dev->irq > 0)
        enable_irq(dev->irq);
    if(!ret){
        if (dev->odr > 0) {
            timeout_ktime = ktime_set(0, (2 * 1000000000ULL) / dev->odr);
        } else {
            timeout_ktime = ktime_set(0, 4 * 1000000);
        }
        hrtimer_start(&dev->hr_timer, timeout_ktime, HRTIMER_MODE_REL);
    }else{
        //严重错误
        pr_crit("%s i2c transfer err! imu corrupt!\n", __func__);
    }
}

/**
*@brief: sc7i22_ring_buffer_free
* Ring buffer functions
*@param[in] struct sc7i22_ring_buffer *buffer
*@return: void
**/
static void sc7i22_ring_buffer_free(struct sc7i22_ring_buffer *ring)
{
    kfree(ring->data);
    ring->data = NULL;
}

/**
 * sc7i22_set_bank - Set register bank
 * @dev: Device data structure
 * @bank: Bank number to select
 *
 * Returns 0 on success or negative error code
 */
static int sc7i22_set_bank(struct sc7i22_dev *dev, u8 bank)
{
    return sc7i22_i2c_write_byte(dev, SC7I22_BANK_SEL, bank);
}

/**
 * sc7i22_check_id - Check device ID
 * @dev: Device data structure
 *
 * Returns 0 on success or negative error code
 */
static int sc7i22_check_id(struct sc7i22_dev *dev)
{
    int ret;
    uint8_t val;

    ret = sc7i22_set_bank(dev, 0x00);
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_read(dev, SC7I22_WHO_AM_I, &val, 1);
    if (ret < 0)
        return ret;

    if (val != SC7I22_WHO_AM_I_VALUE) {
        dev_err(dev->dev, "Device ID mismatch: got 0x%02x, expected 0x%02x\n",
                val, SC7I22_WHO_AM_I_VALUE);
        return -ENODEV;
    }
    else{
        dev_info(dev->dev, "Device ID match success\n");
    }

    return 0;
}

/**
 * sc7i22_power_down - Power down the device
 * @dev: Device data structure
 *
 * Returns 0 on success or negative error code
 */
static int sc7i22_power_down(struct sc7i22_dev *dev)
{
    int ret;
    uint8_t val;

    ret = sc7i22_set_bank(dev, 0x00);
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_write_byte(dev, SC7I22_PWR_CTRL, SC7I22_PWR_CTRL_OFF);
    if (ret < 0)
        return ret;

    msleep(5);

    ret = sc7i22_i2c_read(dev, SC7I22_PWR_CTRL, &val, 1);
    if (ret < 0)
        return ret;

    if (val != SC7I22_PWR_CTRL_OFF) {
        dev_err(dev->dev, "Failed to power down device\n");
        return -EIO;
    }

    return 0;
}

/**
 * sc7i22_soft_reset - Perform soft reset
 * @dev: Device data structure
 *
 * Returns 0 on success or negative error code
 */
static int sc7i22_soft_reset(struct sc7i22_dev *dev)
{
    int ret;
    uint8_t val;

    ret = sc7i22_set_bank(dev, 0x00);
    if (ret < 0)
        return ret;
#ifndef SC7U22
    ret = sc7i22_i2c_write_byte(dev, SC7I22_HPF_LPF_CFG, 0x87);
    if (ret < 0)
        return ret;

    msleep(10);

    ret = sc7i22_i2c_write_byte(dev, SC7I22_COM_CFG, 0x80);
    if (ret < 0)
        return ret;
#else
    ret = sc7i22_i2c_write_byte(dev, SC7I22_COM_CFG, 0x10);
    if (ret < 0)
        return ret;
#endif

    ret = sc7i22_i2c_write_byte(dev, SC7I22_SOFT_RESET, SC7I22_SOFT_RESET_VALUE);
    if (ret < 0)
        return ret;
#ifdef SC7U22
    //原厂7u22示例程序写了两次reset，实际试的话只写一次有可能soft reset失败
    ret = sc7i22_i2c_write_byte(dev, SC7I22_SOFT_RESET, SC7I22_SOFT_RESET_VALUE);
    if (ret < 0)
        return ret;
#endif

    msleep(SC7I22_STARTUP_DELAY_MS);
#ifndef SC7U22
    ret = sc7i22_i2c_read(dev, SC7I22_HPF_LPF_CFG, &val, 1);
    if (ret < 0)
        return ret;

    if (val != 0x80) {
        dev_err(dev->dev, "Soft reset failed\n");
        return -EIO;
    }
#else
    ret = sc7i22_i2c_read(dev, SC7I22_COM_CFG, &val, 1);
    if (ret < 0)
        return ret;

    dev_info(dev->dev, "Soft reset val=0x%x\n", val);
    if (val != 0x50) {
        dev_err(dev->dev, "Soft reset failed val=0x%x\n", val);
        return -EIO;
    }

#endif
    return 0;
}

/**
 * sc7i22_power_up - Power up the device
 * @dev: Device data structure
 *
 * Returns 0 on success or negative error code
 */
static int sc7i22_power_up(struct sc7i22_dev *dev)
{
    int ret;

    ret = sc7i22_set_bank(dev, 0x00);
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_write_byte(dev, SC7I22_PWR_CTRL, SC7I22_PWR_CTRL_ALL_ON);
    if (ret < 0)
        return ret;

    msleep(5);

    return 0;
}

/**
 * sc7i22_config_registers - Configure device registers
 * @dev: Device data structure
 *
 * Configure device registers without delay operations
 * Returns 0 on success, negative error code on failure
 */
static int sc7i22_config_registers(struct sc7i22_dev *dev)
{
    int ret;
    uint8_t val;
    struct sensor_config* sc7i22_config = &dev->sensor_config;

#ifndef SC7U22
    // 非必须
    /* Initialize bank 0x81 register */
    ret = sc7i22_set_bank(dev, 0x81);
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_write_byte(dev, 0x68, 0x03);
    if (ret < 0)
        return ret;
#endif

    /* Configure acceleration and gyroscope */
    /* 配置acc计量程和速率 */
    ret = sc7i22_set_bank(dev, 0x00);
    if (ret < 0)
        return ret;

#if 0
    if(sc7i22_config->acc_config.acc_filter_perf_enable){
        val = 0x80;
    }
    else{
        val = 0;
    }
#else
    val = 0x80;
#endif
    val |= sc7i22_config->acc_config.acc_odr;    //速率
    // val |= (sc7i22_config->acc_config.acc_bwp << 4); //带宽选择、滤波模式选择
    /* BWP 按 ODR 分档（SC7U22 规格 5.40：NORM_AVG4 仅 25/50/100Hz 允许，
     * 强设非法组合芯片自动回落默认值并置 ACC_CONF_ERR=1，滤波配置失效）：
     *   ODR>=200Hz -> 000 OSR4_AVG1（内部 1.6kHz 不平均）
     *   ODR<=100Hz -> 010 NORM_AVG4（内部 1.6kHz/ODR*4 平均） */
    if (sc7i22_config->acc_config.acc_odr > ACC_ORD_100Hz)
        val |= (0x0 << 4);
    else
        val |= (0x2 << 4); //默认带宽、滤波模式
    /* ACC_CONF */
    ret = sc7i22_i2c_write_byte(dev, SC7I22_ACC_CONF, val);
    if (ret < 0)
        return ret;
    
    val = sc7i22_config->acc_config.acc_range;
    /* ACC_RANGE - 2000dps */
    ret = sc7i22_i2c_write_byte(dev, SC7I22_ACC_RANGE, val);
    if (ret < 0)
        return ret;

    /* 配置gyro计量程和速率 */
#if 0
    if(sc7i22_config->gyro_config.filter_perf_enable){
        val = 0x80;
    }
    else{
        val = 0;
    }
    //噪声优化使能
    if(sc7i22_config->gyro_config.noise_perf_enable){
        val |= (1 << 6);
    }
    else{
        val &= ~(1 << 6);
    }
#else
    val = 0x80;
    val |= (1 << 6);
#endif


    val |= sc7i22_config->gyro_config.gyro_odr; //速率
    // val |= (sc7i22_config->gyro_config.gyro_bwp << 4); //带宽选择、滤波模式选择
    /* GYR BWP 2bit 按 ODR 分档（规格 5.42：10b NORM_AVG4 仅 25/50/100Hz 允许，
     * >=200Hz 非法组合会回落默认 0xA9 并置 GYR_CONF_ERR=1）：
     *   ODR>=200Hz -> 00b OSR4_AVG1；ODR<=100Hz -> 10b NORM_AVG4 */
    if (sc7i22_config->gyro_config.gyro_odr > GYRO_ORD_100Hz)
        val |= (0x0 << 4);
    else
        val |= (0x2 << 4);
    /* GYR_CONF */
    ret = sc7i22_i2c_write_byte(dev, SC7I22_GYR_CONF, val);
    if (ret < 0)
        return ret;

    val = sc7i22_config->gyro_config.gyro_range;
    /* GYR_RANGE - 2000dps */
    ret = sc7i22_i2c_write_byte(dev, SC7I22_GYR_RANGE, val);
    if (ret < 0)
        return ret;

    /* COM_CFG */
    ret = sc7i22_i2c_write_byte(dev, SC7I22_COM_CFG, 0x50);
    if (ret < 0)
        return ret;

#ifndef SC7U22
    /* Enable DLPF */
    ret = sc7i22_i2c_write_byte(dev, SC7I22_HPF_LPF_CFG, 0x05);
    if (ret < 0)
        return ret;
#endif

#if SC7I22_HPF_ENABLE
    /* Enable high-pass filter for raw data */
    ret = sc7i22_i2c_read(dev, SC7I22_HPF_LPF_CFG, &val, 1);
    if (ret < 0)
        return ret;

    val |= 0xA0;
    ret = sc7i22_i2c_write_byte(dev, SC7I22_HPF_LPF_CFG, val);
    if (ret < 0)
        return ret;
#endif

#ifndef SC7U22
    //sc7i22配置
    /* Configure interrupt default level */
    ret = sc7i22_i2c_read(dev, SC7I22_INT_CFG, &val, 1);
    if (ret < 0)
        return ret;

#if SC7I22_INT_DEFAULT_HIGH
    val |= 0x20; /* Default high level & push-pull */
#else
    val &= 0xDF; /* Default low level & push-pull */
#endif

    val &= ~(0x1f << 0);
    val |= 3;   //GYR_RDY位挂中断

    ret = sc7i22_i2c_write_byte(dev, SC7I22_INT_CFG, val);
    if (ret < 0)
        return ret;

    /* Configure FIFO if enabled */
#if SC7I22_FIFO_ENABLE
    ret = sc7i22_i2c_read(dev, SC7I22_COM_CFG, &val, 1);
    if (ret < 0)
        return ret;

    val &= 0xEF; /* addr_add_auto disable */
    ret = sc7i22_i2c_write_byte(dev, SC7I22_COM_CFG, val);
    if (ret < 0)
        return ret;

    /* Initialize FIFO */
    ret = sc7i22_i2c_write_byte(dev, SC7I22_FIFO_EN, 0x00); /* FIFO disable */
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_write_byte(dev, SC7I22_FIFO_EN, 0x07); /* FIFO enable with header code */
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_write_byte(dev, SC7I22_FIFO_MODE, 0x00); /* FIFO: By-Pass mode */
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_read(dev, SC7I22_FIFO_MODE, &val, 1);
    if (ret < 0)
        return ret;

#if SC7I22_FIFO_STREAM_MODE
    /* FIFO stream mode */
    val &= 0xCF;
    val |= 0x20; /* FIFO stream mode enable */
    ret = sc7i22_i2c_write_byte(dev, SC7I22_FIFO_MODE, val);
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_write_byte(dev, SC7I22_FIFO_FTH, 0xC1); /* FIFO threshold */
    if (ret < 0)
        return ret;
#else
    /* FIFO watermark mode */
    val &= 0xCF;
    val |= 0x10; /* FIFO mode enable */
    ret = sc7i22_i2c_write_byte(dev, SC7I22_INT_CFG, 0x09); /* FIFO_WTM:INT1 */
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_write_byte(dev, SC7I22_FIFO_MODE, val);
    if (ret < 0)
        return ret;

    //中断水位线
    ret = sc7i22_i2c_write_byte(dev, SC7I22_FIFO_FTH, 0x13); /* FIFO threshold */
    if (ret < 0)
        return ret;
#endif
if(dev->fifo_enabled)
    dev->config_finish = true;

#else
    /* Auto-increment address mode */
    ret = sc7i22_i2c_read(dev, SC7I22_COM_CFG, &val, 1);
    if (ret < 0)
        return ret;

    val |= 0x10; /* addr_add_auto enable */
    ret = sc7i22_i2c_write_byte(dev, SC7I22_COM_CFG, val);
    if (ret < 0)
        return ret;
    
#endif
#else
//sc7u22
    ret = sc7i22_i2c_read(dev, INT1_OUT_SEL1, &val, 1);
    if (ret < 0)
        return ret;

    val = 0x4;   //GYR_RDY位挂中断
    ret = sc7i22_i2c_write_byte(dev, INT1_OUT_SEL1, val);
    if (ret < 0)
        return ret;

    //default low level && push-pull
    ret = sc7i22_i2c_read(dev, SC7I22_COM_CFG, &val, 1);
    if (ret < 0)
        return ret;

    val &= ~(0x3 << 2);
    val |= (0x1 << 6);

    ret = sc7i22_i2c_write_byte(dev, SC7I22_COM_CFG, val);
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_read(dev, SC7I22_COM_CFG, &val, 1);
    if (ret < 0)
        return ret;
    pr_info("SC7I22_COM_CFG=%d\n",val);
#endif

    /* Configure SDO pull-up if enabled */
#if SC7I22_SDO_PULLUP_ENABLE
    ret = sc7i22_set_bank(dev, 0x8C);
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_read(dev, 0x30, &val, 1);
    if (ret < 0)
        return ret;

    val &= 0xFE; /* CS PullUP enable */
    val &= 0xFD; /* SDO PullUP enable */
    ret = sc7i22_i2c_write_byte(dev, 0x30, val);
    if (ret < 0)
        return ret;
#else
    ret = sc7i22_set_bank(dev, 0x8C);
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_read(dev, 0x30, &val, 1);
    if (ret < 0)
        return ret;

    val &= 0xFE; /* CS PullUP enable */
    val |= 0x02; /* SDO PullUP disable */
    ret = sc7i22_i2c_write_byte(dev, 0x30, val);
    if (ret < 0)
        return ret;
#endif

    /* Return to bank 0 */
    ret = sc7i22_set_bank(dev, 0x00);
    if (ret < 0)
        return ret;

    return 0;
}/*end of func*/


/**
 * sc7i22_config_work - Asynchronous configuration work queue handler
 * @work: Work item pointer
 *
 * Execute the complete configuration process in workqueue context to avoid blocking user processes
 */
static void sc7i22_config_work(struct work_struct *work)
{
    struct sc7i22_dev *dev = container_of(work, struct sc7i22_dev, config_work);
    int ret = 0;
    struct sensor_config* sc7i22_config = &dev->sensor_config;

    mutex_lock(&dev->lock);

    // 设置ODR值
    if((int)sc7i22_config->acc_config.acc_odr != (int)sc7i22_config->gyro_config.gyro_odr) {
        dev_crit(dev->dev, "acc odr != gyro odr!\n");
        dev->config_result = -EINVAL;
        mutex_unlock(&dev->lock);
        return;
    } else {
        switch (sc7i22_config->gyro_config.gyro_odr) {
            case GYRO_ORD_25Hz:
                dev->odr = 25;
                break;
            case GYRO_ORD_50Hz:
                dev->odr = 50;
                break;
            case GYRO_ORD_100Hz:
                dev->odr = 100;
                break;
            case GYRO_ORD_200Hz:
                dev->odr = 200;
                break;
            case GYRO_ORD_400Hz:
                dev->odr = 400;
                break;
            case GYRO_ORD_800Hz:
                dev->odr = 800;
                break;
            case GYRO_ORD_1600Hz:
                dev->odr = 1600;
                break;
            default:
                break;
        }
    }

    // 第一步：关机
    ret = sc7i22_power_down(dev);
    if (ret < 0) {
        dev->config_result = ret;
        mutex_unlock(&dev->lock);
        goto config_err;
    }

    // 第二步：软复位
    ret = sc7i22_soft_reset(dev);
    if (ret < 0) {
        dev->config_result = ret;
        mutex_unlock(&dev->lock);
        goto config_err;
    }

    // 第三步：上电
    ret = sc7i22_power_up(dev);
    if (ret < 0) {
        dev->config_result = ret;
        mutex_unlock(&dev->lock);
        goto config_err;
    }

    // 第四步：配置寄存器
    ret = sc7i22_config_registers(dev);
    if (ret < 0) {
        dev->config_result = ret;
        mutex_unlock(&dev->lock);
        goto config_err;
    }

{
    if(dev->fifo_enabled){

    }else{
        uint8_t val;
        uint8_t raw_data[12];
        ktime_t timeout_ktime;
        if (dev->odr > 0) {
            timeout_ktime = ktime_set(0, (20 * 1000000000ULL) / dev->odr);
        } else {
            timeout_ktime = ktime_set(0, 40 * 1000000);
        }
        ret = sc7i22_i2c_read(dev, SC7I22_DRDY_STATUS, &val, 1);
        pr_info("[%s][%d]val=0x%x\n", __func__, __LINE__, val);
        dev->config_finish = true;
        if(val & 0x03)
            sc7i22_i2c_read(dev, SC7I22_DATA_START, raw_data, 12);
        ret = sc7i22_i2c_read(dev, SC7I22_DRDY_STATUS, &val, 1);
        pr_info("[%s][%d]val=0x%x\n", __func__, __LINE__, val);
        hrtimer_start(&dev->hr_timer, timeout_ktime, HRTIMER_MODE_REL);
        enable_irq(dev->irq);
    }
}
    pr_info("[%s][%d]config finish\n", __func__, __LINE__);
    mutex_unlock(&dev->lock);
    return;

config_err:
    dev->retry_cnt++;
    dev_crit(dev->dev, "imu config err! result:%d retry %d/%d\n", dev->config_result, dev->retry_cnt, RETRY_CNT_MAX);
    if(dev->retry_cnt < RETRY_CNT_MAX){
        schedule_work(&dev->config_work);
    }
    return;
}/*end of func*/

/**
 * sc7i22_ioctl_config - Configure device (asynchronous version)
 * @dev: Device data structure
 *
 * Asynchronously execute configuration process through workqueue to avoid blocking user process
 * Returns 0 on success, negative error code on failure
 */
static int sc7i22_ioctl_config(struct sc7i22_dev *dev)
{
    if ((sc7i22_device->opend_count > 1) && IS_QS_MODE(dev)) {
        pr_info("%s, multi ioctl_config\n", __func__);
        return 0;
    }

    // 初始化异步配置
    dev->config_result = 0;
    
    // 启动异步配置过程
    schedule_work(&dev->config_work);
    
    return 0;
}

#if SC7I22_FIFO_ENABLE
/**
 * sc7i22_read_fifo - Read data from FIFO
 * @dev: Device data structure
 * @accx: Buffer for X-axis accelerometer data
 * @accy: Buffer for Y-axis accelerometer data
 * @accz: Buffer for Z-axis accelerometer data
 * @gyrx: Buffer for X-axis gyroscope data
 * @gyry: Buffer for Y-axis gyroscope data
 * @gyrz: Buffer for Z-axis gyroscope data
 *
 * Returns number of data sets read or negative error code
 */
static int sc7i22_read_fifo(struct sc7i22_dev *dev, s16 *accx, s16 *accy, s16 *accz,
                          s16 *gyrx, s16 *gyry, s16 *gyrz)
{
    int ret;
    uint8_t fifo_num1, fifo_num2;
    u16 fifo_num = 0;
    u16 fifo_len = 0;
    u16 j;
    u8 header_code_gyrx, header_code_gyry, header_code_gyrz;
    u8 header_code_accx, header_code_accy, header_code_accz;

    /* Read FIFO status and count */
    ret = sc7i22_i2c_read(dev, SC7I22_FIFO_STATUS, &fifo_num1, 1);
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_read(dev, SC7I22_FIFO_COUNT, &fifo_num2, 1);
    if (ret < 0)
        return ret;

    if ((fifo_num1 & 0x10) == 0x10) {
        fifo_num = 2048;
    } else {
        fifo_num = ((fifo_num1 & 0x0F) << 8) + fifo_num2;
    }

    /* Read FIFO data */
    ret = sc7i22_i2c_read(dev, SC7I22_FIFO_DATA, dev->fifo_buffer, fifo_num * 2);
    if (ret < 0)
        return ret;

    /* Parse FIFO data */
    for (j = 4; (j + 11) < fifo_num * 2;) {
        header_code_gyrx = (dev->fifo_buffer[j] & 0xE0) >> 5;
        header_code_gyry = (dev->fifo_buffer[j + 2] & 0xE0) >> 5;
        header_code_gyrz = (dev->fifo_buffer[j + 4] & 0xE0) >> 5;
        header_code_accx = (dev->fifo_buffer[j + 6] & 0xE0) >> 5;
        header_code_accy = (dev->fifo_buffer[j + 8] & 0xE0) >> 5;
        header_code_accz = (dev->fifo_buffer[j + 10] & 0xE0) >> 5;

        /* Check header codes */
        if ((header_code_gyrx == SC7I22_FIFO_HEAD_GYR_X) &&
            (header_code_gyry == SC7I22_FIFO_HEAD_GYR_Y) &&
            (header_code_gyrz == SC7I22_FIFO_HEAD_GYR_Z) &&
            (header_code_accx == SC7I22_FIFO_HEAD_ACC_X) &&
            (header_code_accy == SC7I22_FIFO_HEAD_ACC_Y) &&
            (header_code_accz == SC7I22_FIFO_HEAD_ACC_Z)) {
            
            /* Parse data */
            gyrx[fifo_len] = (s16)(((dev->fifo_buffer[j] & 0x1F) << 8) |
                                  dev->fifo_buffer[j + 1]) << 3;
            gyry[fifo_len] = (s16)(((dev->fifo_buffer[j + 2] & 0x1F) << 8) |
                                  dev->fifo_buffer[j + 3]) << 3;
            gyrz[fifo_len] = (s16)(((dev->fifo_buffer[j + 4] & 0x1F) << 8) |
                                  dev->fifo_buffer[j + 5]) << 3;
            accx[fifo_len] = (s16)(((dev->fifo_buffer[j + 6] & 0x1F) << 8) |
                                  dev->fifo_buffer[j + 7]) << 3;
            accy[fifo_len] = (s16)(((dev->fifo_buffer[j + 8] & 0x1F) << 8) |
                                  dev->fifo_buffer[j + 9]) << 3;
            accz[fifo_len] = (s16)(((dev->fifo_buffer[j + 10] & 0x1F) << 8) |
                                  dev->fifo_buffer[j + 11]) << 3;
            
            fifo_len++;
            j += 12;
        } else {
            j += 2;
        }
    }

    /* Reset FIFO */
#if SC7I22_FIFO_STREAM_MODE
    ret = sc7i22_i2c_write_byte(dev, SC7I22_FIFO_EN, 0x00); /* FIFO disable */
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_write_byte(dev, SC7I22_FIFO_EN, 0x07); /* FIFO enable with header code */
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_write_byte(dev, SC7I22_FIFO_MODE, 0x00); /* BY PASS MODE */
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_write_byte(dev, SC7I22_FIFO_MODE, 0x20); /* Stream MODE */
    if (ret < 0)
        return ret;
#else
    ret = sc7i22_i2c_write_byte(dev, SC7I22_FIFO_EN, 0x00); /* FIFO disable */
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_write_byte(dev, SC7I22_FIFO_EN, 0x07); /* FIFO enable with header code */
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_write_byte(dev, SC7I22_FIFO_MODE, 0x00); /* BY PASS MODE */
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_write_byte(dev, SC7I22_FIFO_MODE, 0x10); /* FIFO MODE */
    if (ret < 0)
        return ret;
#endif

    return fifo_len;
}
#endif

// 高分辨率定时器回调函数
static enum hrtimer_restart hrtimer_timeout_handler(struct hrtimer *timer)
{
    struct sc7i22_dev *dev = container_of(timer, struct sc7i22_dev, hr_timer);

pr_info_ratelimited("[%s][%d]irq time out!\n", __func__, __LINE__);
    dev->irq_timeout_cnt++;
#if 1
    if (dev->irq > 0)
        disable_irq(dev->irq);
    schedule_work(&dev->work);
#endif

    return HRTIMER_NORESTART;
}

/**
*@brief: gpio_nopool_i2c_isr
* 
*@param[in] int irq
*@param[in] void *_dev
*@return: irqreturn_t
**/
static irqreturn_t gpio_nopool_i2c_isr(int irq, void *_dev)
{
    struct sc7i22_dev* dev = _dev;

    //直读模式
    if(!dev->config_finish)
        return IRQ_HANDLED;

    /* 本板 ak_i2c 无 no_pool 异步接口：中断里只做调度，
       同步读+入环形缓冲在 work（进程上下文）完成 */
    hrtimer_cancel(&dev->hr_timer);
    if (dev->irq > 0)
        disable_irq_nosync(dev->irq);
    schedule_work(&dev->work);

    return IRQ_HANDLED;
}

/* Character device operations */
static int sc7i22_dev_open(struct inode *inode, struct file *file)
{
    int ret;
    struct i2c_client *client;
    struct sc7i22_dev *dev = sc7i22_device;
    int retry_cnt = 0;
    if (!sc7i22_device) return -ENODEV;

    if ((sc7i22_device->opend_count > 0) && IS_QS_MODE(dev)) {
        pr_info("%s, multi open\n", __func__);
        /* Check device ID */
        if (dev->dev_not_exist) 
            return -ENODEV;

        file->private_data = sc7i22_device;
        dev->opend_count++;
        return 0;
    }

    /* Check device ID */
    mutex_lock(&dev->lock); 
    while(retry_cnt < 3){
        ret = sc7i22_check_id(dev);
        if(ret > 0)
            break;
        retry_cnt++;
    }
    mutex_unlock(&dev->lock);
    if (ret < 0) {
        dev->dev_not_exist = 1;
        pr_crit("%s Device ID check failed: %d\n", __func__, ret);
        return -ENODEV;
    }

    dev->opend_count++;
    file->private_data = sc7i22_device;
    client = sc7i22_device->i2c;

    /* Initialize ring buffer */
    ret = sc7i22_ring_buffer_reset(&dev->ring_buffer);
    if (ret < 0) {
        dev_err(&client->dev, "Failed to reset ring buffer: %d\n", ret);
        return ret;
    }

    dev->pre_kernel_timestamp = 0;
    dev->kernel_interval_time = 0;
    dev->idx                  = 0;
    dev->last_irq_time        = 0;

    return 0;
}

static int sc7i22_dev_release(struct inode *inode, struct file *file)
{
    struct sc7i22_dev *dev = file->private_data;
    int ret;

    if (IS_QS_MODE(dev) && (dev->opend_count > 1)) {
        pr_info("%s, multi release\n", __func__);
        dev->opend_count--;
        return 0;
    }

    /* 不响应中断 */
    if (dev->irq > 0)
        disable_irq(dev->irq);
    hrtimer_cancel(&dev->hr_timer);

    mutex_lock(&dev->lock); 

    //soft reset
    ret = sc7i22_soft_reset(dev);

    mutex_unlock(&dev->lock);

    sc7i22_ring_buffer_reset(&dev->ring_buffer);

    dev->config_finish = false;
    dev->kernel_interval_time = 0;
    dev->sensor_interval_time = 0;
    dev->idx           = 0;
    dev->pre_kernel_timestamp = 0;
    dev->last_irq_time      = 0;
    dev->opend_count--;

    if (dev->irq > 0)
        enable_irq(dev->irq);

    return 0;
}

static ssize_t sc7i22_dev_read(struct file *file, char __user *buf,
                             size_t count, loff_t *offset)
{
    struct sc7i22_dev *dev = file->private_data;
    ssize_t copied = 0;
    int to_read;
    int available;
    uint32_t tail,next_tail;
    bool wrap;
    unsigned long flags;
    int req;

    if (count % sizeof(struct raw_data) != 0)
        return -EINVAL;

    // 用户要读取的元素数量
    req = count / sizeof(struct raw_data);

    spin_lock_irqsave(&dev->ring_buffer.lock, flags);
    available = (dev->ring_buffer.head + dev->ring_buffer.size - dev->ring_buffer.tail) % dev->ring_buffer.size;
    spin_unlock_irqrestore(&dev->ring_buffer.lock, flags);

    if (available <= 0) {
        if (file->f_flags & O_NONBLOCK) {
            return 0;
        }
        wait_event_interruptible(dev->data_ready,
            (dev->ring_buffer.head != dev->ring_buffer.tail));
    }
    
    spin_lock_irqsave(&dev->ring_buffer.lock, flags);
    available = (dev->ring_buffer.head + dev->ring_buffer.size - dev->ring_buffer.tail) % dev->ring_buffer.size;
    // 可读取的元素数
    to_read = min(available, req);
    if (to_read == 0) {
        spin_unlock_irqrestore(&dev->ring_buffer.lock, flags);
        return 0;
    }

    // spin_lock_irqsave(&dev->ring_buffer.lock, flags);
    tail = dev->ring_buffer.tail;
    next_tail = (tail + to_read) % dev->ring_buffer.size;

    // 数据是否跨缓冲区末端
    wrap = next_tail < tail;
    if (wrap) {
        int part1 = dev->ring_buffer.size - tail;
        int part2 = to_read - part1;

        if (copy_to_user(buf, 
            &dev->ring_buffer.data[tail], 
            part1 * sizeof(struct raw_data))) {
            spin_unlock_irqrestore(&dev->ring_buffer.lock, flags);
            return -EFAULT;
        }

        copied += part1 * sizeof(struct raw_data);

        if (copy_to_user((void *)((uintptr_t)buf + copied),
            dev->ring_buffer.data,
            part2 * sizeof(struct raw_data))) {
            spin_unlock_irqrestore(&dev->ring_buffer.lock, flags);
            return -EFAULT;
        }

        copied += part2 * sizeof(struct raw_data);
    } else {
        if (copy_to_user(buf,
            &dev->ring_buffer.data[tail],
            to_read * sizeof(struct raw_data))) {
            spin_unlock_irqrestore(&dev->ring_buffer.lock, flags);
            return -EFAULT;
        }
        copied = to_read * sizeof(struct raw_data);
    }

//应用获取时间戳测试
#if 0
{
    uint32_t end_tail;
    uint64_t timestamp1, timestamp2, timestamp3, timestamp4;
    end_tail = (tail + to_read - 1) % dev->ring_buffer.size;
    timestamp2 = ktime_get_ns();
    timestamp4 = dev->ring_buffer.data[end_tail].timestamp;
    pr_info("timestamp: %ld %ldms\n",   timestamp2 / 1000 / 1000, \
        timestamp4 / 1000 / 1000);
}
#endif
    dev->ring_buffer.tail = next_tail;
    spin_unlock_irqrestore(&dev->ring_buffer.lock, flags);

    return copied;
}/* end of func */

static ssize_t sc7i22_dev_write(struct file *file, const char __user *buf,
                              size_t count, loff_t *offset)
{
    /* Write operation not supported */
    return -EINVAL;
}

static int32_t set_accel_scale_range(struct sc7i22_dev *dev, accel_scale_range_t scale_range)
{
    uint8_t val;
    int32_t ret;

    ret = sc7i22_i2c_read(dev, SC7I22_ACC_RANGE, &val, 1);
    if (ret < 0)
        return ret;

    /* Configure acceleration and gyroscope */
    ret = sc7i22_set_bank(dev, 0x00);
    if (ret < 0)
        return ret;

    val &= ~(3 << 0);
    val |= scale_range;

    return sc7i22_i2c_write_byte(dev, SC7I22_ACC_RANGE, val);
}

static int32_t set_accel_conf(struct sc7i22_dev *dev, struct acc_conf config)
{
    uint8_t val;
    int32_t ret;

    ret = sc7i22_i2c_read(dev, SC7I22_ACC_CONF, &val, 1);
    if (ret < 0)
        return ret;

    /* Configure acceleration and gyroscope */
    ret = sc7i22_set_bank(dev, 0x00);
    if (ret < 0)
        return ret;

    //低功耗使能
    if(config.acc_filter_perf_enable){
        val |= (1 << 7);
    }
    else{
        val &= ~(1 << 7);
    }

    //ODR速率
    val &= ~(0xf << 0);
    val |= config.acc_odr;

    //带宽选择、滤波模式选择
    val &= ~(0x7 << 3);
    val |= (config.acc_bwp << 3);

    return sc7i22_i2c_write_byte(dev, SC7I22_ACC_CONF, val);
}

static int32_t set_gyro_conf(struct sc7i22_dev *dev, struct gyro_conf config)
{
    uint8_t val;
    int32_t ret;

    ret = sc7i22_i2c_read(dev, SC7I22_GYR_CONF, &val, 1);
    if (ret < 0)
        return ret;

    /* Configure acceleration and gyroscope */
    ret = sc7i22_set_bank(dev, 0x00);
    if (ret < 0)
        return ret;

    //低功耗使能
    if(config.filter_perf_enable){
        val |= (1 << 7);
    }
    else{
        val &= ~(1 << 7);
    }

    //噪声优化使能
    if(config.noise_perf_enable){
        val |= (1 << 6);
    }
    else{
        val &= ~(1 << 6);
    }

    //ODR速率
    val &= ~(0xf << 0);
    val |= config.gyro_odr;

    //带宽选择、滤波模式选择
    val &= ~(0x7 << 3);
    val |= (config.gyro_bwp << 3);

    return sc7i22_i2c_write_byte(dev, SC7I22_ACC_CONF, val);
}

static int32_t set_gyro_scale_range(struct sc7i22_dev *dev, gyro_scale_range_t scale_range)
{
    uint8_t val;
    int32_t ret;

    ret = sc7i22_i2c_read(dev, SC7I22_GYR_RANGE, &val, 1);
    if (ret < 0)
        return ret;

    /* Configure acceleration and gyroscope */
    ret = sc7i22_set_bank(dev, 0x00);
    if (ret < 0)
        return ret;

    val &= ~(7 << 0);
    val |= scale_range;

    return sc7i22_i2c_write_byte(dev, SC7I22_ACC_RANGE, val);
}

static int32_t set_pwr_mgmt(struct sc7i22_dev *dev, pwr_ctrl_t pwr_ctrl_val)
{
    int32_t ret;
    uint8_t val = 0;

    ret = sc7i22_set_bank(dev, 0x00);
    if (ret < 0)
        return ret;

    if(pwr_ctrl_val){
        val |= (7 << 1);
    }

    ret = sc7i22_i2c_write_byte(dev, SC7I22_PWR_CTRL, val);
    if (ret < 0)
        return ret;

    if(pwr_ctrl_val)
        msleep(SC7I22_STARTUP_DELAY_MS);

    return ret; 
}

static int32_t set_digtal_low_pass_filter(struct sc7i22_dev *dev, struct low_pass_filter config)
{
    int32_t ret;
    uint8_t val = 0;

    ret = sc7i22_set_bank(dev, 0x00);
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_read(dev, SC7I22_HPF_LPF_CFG, &val, 1);
    if (ret < 0)
        return ret;
    
    //截至频率配置
    val &= ~(3 << 0);
    val |= config.lpf_sel;

    //使能配置
    if(config.lpf_enable){
        val |= (1 << 2);
    }
    else{
        val &= ~(1 << 2);
    }

    ret = sc7i22_i2c_write_byte(dev, SC7I22_HPF_LPF_CFG, val);
    if (ret < 0)
        return ret;

    return ret; 
}

static int32_t set_digtal_high_pass_filter(struct sc7i22_dev *dev, struct high_pass_filter config)
{
    int32_t ret;
    uint8_t val = 0;

    ret = sc7i22_set_bank(dev, 0x00);
    if (ret < 0)
        return ret;

    ret = sc7i22_i2c_read(dev, SC7I22_HPF_LPF_CFG, &val, 1);
    if (ret < 0)
        return ret;
    
    //截至频率配置
    val &= ~(3 << 6);
    val |= config.hpf_sel;

    //使能配置
    if(config.hpf_enable){
        val |= (1 << 5);
    }
    else{
        val &= ~(1 << 5);
    }

    ret = sc7i22_i2c_write_byte(dev, SC7I22_HPF_LPF_CFG, val);
    if (ret < 0)
        return ret;

    return ret; 
}

static long sc7i22_dev_ioctl(struct file *file, unsigned int cmd,
                           unsigned long arg)
{
    int32_t ret = ENOIOCTLCMD;
    struct sc7i22_dev* dev;
    unsigned int n = _IOC_SIZE(cmd);

    dev = file->private_data;

    switch(cmd) {
        case IOC_SET_CONFIG:
        {
            if (access_ok((void __user *)arg, n)) {
                if (copy_from_user(&dev->sensor_config, (void __user *)arg, sizeof(struct sensor_config))) 
                    return -EFAULT;
            } else {
                memcpy(&dev->sensor_config, (void *)arg, sizeof(struct sensor_config));
            }

            mutex_lock(&dev->lock);
            ret = sc7i22_ioctl_config(dev);
            mutex_unlock(&dev->lock);
            break;
        }
        case IOC_SET_QUICK_START_FLAG:
        {
            uint8_t quick_start_flag;

            if (access_ok((void __user *)arg, n)) {
                if (copy_from_user(&quick_start_flag, (void __user *)arg, sizeof(quick_start_flag))) 
                    return -EFAULT;
            } else {
                memcpy(&quick_start_flag, (void *)arg, sizeof(quick_start_flag));
            }

            if(quick_start_flag != 1 && quick_start_flag != 0)
                return -EINVAL;
            dev->quick_start_flag = 1;
            break;
        }
        case IOC_GET_LATEST_TIMESTAMP:
        {
            uint64_t timestamp;
            struct raw_data *entry;
            entry = &dev->ring_buffer.data[ dev->ring_buffer.head];
            timestamp = entry->timestamp;
            if (copy_to_user((void *)arg, &timestamp, sizeof(timestamp))) {
                ret = -EFAULT;
            }
            break;
        }
        //传感器配置
        case IOC_SET_ACCEL_RANGE:
        {
            accel_scale_range_t config;

            if (copy_from_user(&config, (void *)arg, sizeof(config)))
                return -EFAULT;

            ret = set_accel_scale_range(dev, config);
            break;
        }
        case IOC_SET_GYRO_RANGE:
        {
            gyro_scale_range_t config;

            if (copy_from_user(&config, (void *)arg, sizeof(config)))
                return -EFAULT;

            ret = set_gyro_scale_range(dev, config);
            break;
        }
        case IOC_SET_ACCEL_CONFIG:
        {
            struct acc_conf config;
            if (copy_from_user(&config, (void *)arg, sizeof(config)))
                return -EFAULT;

            ret = set_accel_conf(dev, config);
            break;
        }
        case IOC_SET_GYRO_CONFIG:
        {
            struct gyro_conf config;
            if (copy_from_user(&config, (void *)arg, sizeof(config)))
                return -EFAULT;

            ret = set_gyro_conf(dev, config);
            break;
        }
        case IOC_SET_PWR_MGMT:
        {
            pwr_ctrl_t pwr_ctrl_val;
            if (copy_from_user(&pwr_ctrl_val, (void *)arg, sizeof(pwr_ctrl_val)))
                return -EFAULT;

            ret = set_pwr_mgmt(dev, pwr_ctrl_val);
            break;
        }
        case IOC_SET_HCPF:
        {
            struct high_pass_filter config;

            if (copy_from_user(&config, (void *)arg, sizeof(config)))
                return -EFAULT;

            ret = set_digtal_high_pass_filter(dev, config);
            break;
        }
        case IOC_SET_DLPF:
        {
            struct low_pass_filter config;

            if (copy_from_user(&config, (void *)arg, sizeof(config)))
                return -EFAULT;

            ret = set_digtal_low_pass_filter(dev, config);
            break;
        }
        default:
            break;
    }

    return ret;
}/*end of func*/

static const struct file_operations sc7i22_dev_fops = {
    .owner = THIS_MODULE,
    .open = sc7i22_dev_open,
    .release = sc7i22_dev_release,
    .read = sc7i22_dev_read,
    .write = sc7i22_dev_write,
    .unlocked_ioctl = sc7i22_dev_ioctl,
};

/* Device tree match table */
static const struct of_device_id sc7i22_of_match[] = {
    { .compatible = "anyka,ak-sc7i22" },
    { }
};
MODULE_DEVICE_TABLE(of, sc7i22_of_match);

/**
 * sc7i22_i2c_probe - I2C probe function
 */
static int sc7i22_i2c_probe(struct i2c_client *client)
{
    struct sc7i22_dev *dev;
    struct device_node *np;
    enum of_gpio_flags flags;
    int error;
    irq_handler_t isr;
    const char *desc = "sc7i22_gpio";
    int ret;
#ifdef SC7U22
    pr_info("sc7u22_i2c_probe SC7I22_COM_CFG=0x%x\n", SC7I22_COM_CFG);
#else
    pr_info("sc7i22_i2c_probe SC7I22_COM_CFG=0x%x\n", SC7I22_COM_CFG);
#endif
    if (!i2c_check_functionality(client->adapter, I2C_FUNC_I2C)) 
    {
        pr_err("I2C check functionality failed.\n");
        return -ENODEV;
    }

    /* Allocate device data structure */
    dev = devm_kzalloc(&client->dev, sizeof(*dev), GFP_KERNEL);
    if (!dev)
        return -ENOMEM;
    memset(dev, 0, sizeof(*dev));


    dev->dev = &client->dev;
    dev->i2c = client;
    dev->use_spi = false;

    mutex_init(&dev->lock);
    init_waitqueue_head(&dev->data_ready);
    init_waitqueue_head(&dev->thread_ready);
    i2c_set_clientdata(client, dev);

    // 初始化高分辨率定时器
    hrtimer_init(&dev->hr_timer, CLOCK_MONOTONIC, HRTIMER_MODE_REL);
    dev->hr_timer.function = hrtimer_timeout_handler;

    // 初始化工作队列
    dev->wq = create_singlethread_workqueue("imu_timer_wq");
    if (!dev->wq) {
        dev_err(&client->dev, "Failed to create workqueue\n");
        ret = -ENOMEM;
        goto err_free_ring_buffer;
    }
    /* Initialize and schedule work queue to read SC7I22_DRDY_STATUS register */
    INIT_WORK(&dev->work, sc7i22_read_data_work);
    INIT_WORK(&dev->config_work, sc7i22_config_work);

    /* Check device ID */
    mutex_lock(&dev->lock); 
    ret = sc7i22_check_id(dev);
    mutex_unlock(&dev->lock);
    if (ret < 0) {
        dev_err(&client->dev, "Device ID check failed: %d\n", ret);
        // return ret;
    }

    /* Initialize ring buffer */
    ret = sc7i22_ring_buffer_init(&dev->ring_buffer, SC7I22_RING_BUFFER_SIZE);
    if (ret < 0) {
        dev_err(&client->dev, "Failed to initialize ring buffer: %d\n", ret);
        return ret;
    }

    /* Save global device pointer for character device */
    sc7i22_device = dev;

    /* Create character device */
    ret = alloc_chrdev_region(&dev->devt, 0, 1, "sc7i22");
    if (ret < 0) {
        dev_err(&client->dev, "Failed to allocate character device region: %d\n", ret);
        goto err_free_ring_buffer;
    }

    cdev_init(&dev->cdev, &sc7i22_dev_fops);
    dev->cdev.owner = THIS_MODULE;
    ret = cdev_add(&dev->cdev, dev->devt, 1);
    if (ret < 0) {
        dev_err(&client->dev, "Failed to add character device: %d\n", ret);
        goto err_unregister_chrdev;
    }

    /* Create device class */
    dev->class = class_create(THIS_MODULE, "sc7i22");
    if (IS_ERR(dev->class)) {
        ret = PTR_ERR(dev->class);
        dev_err(&client->dev, "Failed to create device class: %d\n", ret);
        goto err_del_cdev;
    }

    /* Create device node */
    if (IS_ERR(device_create(dev->class, &client->dev, dev->devt, NULL, "sc7i22"))) {
        ret = PTR_ERR(dev->class);
        dev_err(&client->dev, "Failed to create device node: %d\n", ret);
        goto err_destroy_class;
    }

    //中断相关
    np = client->dev.of_node;
    if (np) {
        dev->gpio = of_get_gpio_flags(np, 0, &flags);
        if (dev->gpio < 0) {
            error = dev->gpio;
            if (error != -ENOENT) {
                if (error != -EPROBE_DEFER)
                    pr_err(
                        "Failed to get gpio flags, error: %d\n",
                        error);
                // return ERR_PTR(error);
            }
        }

        dev->irq = irq_of_parse_and_map(np, 0);
    } else {
        /* 无 DT 节点（经 sysfs new_device 实例化）：中断脚由模块参数指定 */
        dev->gpio = int_pin;
        dev->irq = 0;
    }

    if (gpio_is_valid(dev->gpio)) {
        error = devm_gpio_request(&client->dev, dev->gpio,
                        desc);
        if (error < 0) {
            pr_err("Failed to request GPIO %d, error %d\n",
                dev->gpio, error);
            return error;
        }
        gpio_direction_input(dev->gpio);
    }
    else{
        pr_err("gpio is not valid!\n");
    }

    if(!dev->irq)
    {
        dev->irq = gpio_to_irq(dev->gpio);
        if(dev->irq < 0)
        {
            error = dev->irq;
            pr_err(
                "Unable to get irq number for GPIO %d, error %d\n",
                dev->gpio, error);
        }
    }

    isr = gpio_nopool_i2c_isr;

    if (dev->irq > 0) {
        error = devm_request_any_context_irq(&client->dev, dev->irq,
                         isr, IRQF_TRIGGER_RISING, desc, dev);
        if (error < 0) {
            pr_warn("Unable to claim irq %d; error %d (polling mode)\n",
                dev->irq, error);
            dev->irq = 0;
        }
    }
    if (dev->irq > 0)
        disable_irq(dev->irq);

    /*umap*/
    create_umap_root_dir(dev);
    umap_sc7i22_init(dev);

#if SC7I22_FIFO_ENABLE
    dev->fifo_enabled = true;
#else
    dev->fifo_enabled = false;
#endif
    dev->retry_cnt = 0;

    dev_info(&client->dev, "SC7I22 IMU initialized in I2C mode\n");
    return 0;

// err_destroy_device:
    device_destroy(dev->class, dev->devt);
err_destroy_class:
    class_destroy(dev->class);
err_del_cdev:
    cdev_del(&dev->cdev);
err_unregister_chrdev:
    unregister_chrdev_region(dev->devt, 1);
err_free_ring_buffer:
    sc7i22_ring_buffer_free(&dev->ring_buffer);
    return ret;
}/* end of func */

/**
 * sc7i22_i2c_remove - I2C remove function
 */
static int sc7i22_i2c_remove(struct i2c_client *client)
{
    struct sc7i22_dev *dev = i2c_get_clientdata(client);

    /* Power down device */
    sc7i22_power_down(dev);

    /* Clean up workqueue */
    if (dev->wq) {
        flush_workqueue(dev->wq);
        destroy_workqueue(dev->wq);
        cancel_work_sync(&dev->config_work);
    }

    /* Clean up character device */
    device_destroy(dev->class, dev->devt);
    class_destroy(dev->class);
    cdev_del(&dev->cdev);
    unregister_chrdev_region(dev->devt, 1);

    /* Free ring buffer */
    sc7i22_ring_buffer_free(&dev->ring_buffer);
    umap_sc7i22_exit(dev);
    remove_umap_root_dir(dev);
    return 0;
}

static const struct i2c_device_id sc7i22_i2c_id[] = {
    { "sc7i22", 0 },
    { }
};
MODULE_DEVICE_TABLE(i2c, sc7i22_i2c_id);

static struct i2c_driver sc7i22_i2c_driver = {
    .driver = {
        .name = "sc7i22",
        .of_match_table = of_match_ptr(sc7i22_of_match),
    },
    .probe_new = sc7i22_i2c_probe,
    .remove = sc7i22_i2c_remove,
    .id_table = sc7i22_i2c_id,
};

static int32_t sc7i22_init(void)
{ 
    int32_t ret = -1;

    ret = i2c_add_driver(&sc7i22_i2c_driver);
    if (ret) {
        pr_info("Failed to register I2C driver\n");
        goto err_i2c;
    }

    return 0;

err_i2c:
    i2c_del_driver(&sc7i22_i2c_driver);
    return ret;
}

static void  sc7i22_exit(void)
{
    i2c_del_driver(&sc7i22_i2c_driver);
}

module_init(sc7i22_init);
module_exit(sc7i22_exit);


MODULE_AUTHOR("Anyka Microelectronic");
MODULE_DESCRIPTION("Anyka SC7I22 6-axis IMU driver");
MODULE_VERSION("1.0.04_wk");
MODULE_LICENSE("GPL v2");
