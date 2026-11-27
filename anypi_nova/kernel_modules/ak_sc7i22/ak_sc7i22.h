#ifndef __LINUX_SC7I22_H__
#define __LINUX_SC7I22_H__

#include <linux/sched.h>
#include <linux/sched/task.h>
// #include <linux/task.h>
#include <uapi/linux/sched/types.h>
#include <linux/module.h>
#include <linux/init.h>
#include <linux/i2c.h>
#include <linux/spi/spi.h>
#include <linux/fs.h>
#include <linux/delay.h>
#include <linux/of.h>
#include <linux/gpio.h>
#include <linux/of_gpio.h>
#include <linux/of_irq.h>
#include <linux/interrupt.h>
#include <linux/regmap.h>
#include <linux/kthread.h>
#include <linux/kernel.h>
#include <linux/ktime.h>
#include <linux/cdev.h>
#include <linux/device.h>
#include <linux/uaccess.h>
#include <linux/wait.h>
#include <linux/spinlock.h>
#include <linux/mutex.h>
#include <linux/slab.h>
#include <linux/cpumask.h>
#include <linux/hrtimer.h>

#include "ak_sc7i22_cmd.h"

// #define SC7U22

#ifdef SC7U22
#define SC7I22_COM_CFG            0x04

#define INT1_OUT_SEL1            0x05
#define INT1_OUT_SEL2            0x06
#define INT2_OUT_SEL1            0x07
#define INT2_OUT_SEL2            0x08
#define INT1_STAT                0x09
#define INT2_STAT                0x0A  /* SC7U22 规格: INT2_STAT=0x0A（原误写 0xA0）*/

#define SC7I22_STARTUP_DELAY_MS   300

#else
//SC7I22
#define SC7I22_COM_CFG            0x05

#define SC7I22_INT_CFG            0x06
#define SC7I22_INT2_CFG           0x07

#define SC7I22_STARTUP_DELAY_MS   200

#endif


/* SC7I22 Register definitions */
#define SC7I22_WHO_AM_I           0x01
#define SC7I22_WHO_AM_I_VALUE     0x6A

#define SC7I22_PWR_CTRL           0x7D
#define SC7I22_PWR_CTRL_ALL_ON    0x0E  /* Enable ACC+GYR+TEMP */
#define SC7I22_PWR_CTRL_OFF       0x00  /* Power down */

#define SC7I22_SOFT_RESET         0x4A
#define SC7I22_SOFT_RESET_VALUE   0xA5

#define SC7I22_ACC_CONF           0x40
#define SC7I22_ACC_RANGE          0x41
#define SC7I22_GYR_CONF           0x42
#define SC7I22_GYR_RANGE          0x43

#define SC7I22_HPF_LPF_CFG        0x08

#define SC7I22_FIFO_EN            0x1C
#define SC7I22_FIFO_MODE          0x1D
#define SC7I22_FIFO_FTH           0x1E
#define SC7I22_FIFO_STATUS        0x1F
#define SC7I22_FIFO_COUNT         0x20
#define SC7I22_FIFO_DATA          0x21

#define SC7I22_DATA_START         0x0C
#define SC7I22_DRDY_STATUS        0x0B

#define SC7I22_TIMESTAMP_START    0x18

/* Bank selection register */
#define SC7I22_BANK_SEL           0x7F

/* Configuration options */
#define SC7I22_FIFO_ENABLE        0
#define SC7I22_FIFO_STREAM_MODE   0
#define SC7I22_FIFO_WATERMARK     1

#define SC7I22_HPF_ENABLE         0
#define SC7I22_INT_DEFAULT_HIGH   0
#define SC7I22_SDO_PULLUP_ENABLE  1
#define SC7I22_AOI_WAKEUP_ENABLE  0

/* Max FIFO size */
#define SC7I22_MAX_FIFO_SIZE      2048

/* Delay times */
#define SC7I22_RESET_DELAY_MS     20

/* Buffer related definitions */
#define SC7I22_RING_BUFFER_SIZE   4096  // 环形缓冲区大小

/* FIFO Header Codes */
#define SC7I22_FIFO_HEAD_GYR_X    5
#define SC7I22_FIFO_HEAD_GYR_Y    6
#define SC7I22_FIFO_HEAD_GYR_Z    7
#define SC7I22_FIFO_HEAD_ACC_X    2
#define SC7I22_FIFO_HEAD_ACC_Y    3
#define SC7I22_FIFO_HEAD_ACC_Z    4

/* Device structure */
struct sc7i22_data_packet {
    s16 acc_x;
    s16 acc_y;
    s16 acc_z;
    s16 gyr_x;
    s16 gyr_y;
    s16 gyr_z;
    u64 timestamp;  // nanoseconds timestamp
};

struct raw_data {
    uint8_t raw_data[12]; // 假设每个数据包是12字节
    uint64_t timestamp;   // 时间戳
};

struct sc7i22_ring_buffer{
    struct raw_data *data;      // 缓冲区数组（每个元素是12 + 8字节数据包）
    uint32_t size;               // 缓冲区总容量（元素个数）
    uint32_t head;               // 写指针（生产者）
    uint32_t timestamp_head;               // 写指针（生产者）
    uint32_t tail;               // 读指针（消费者）
    spinlock_t lock;             // 保护缓冲区访问
};

struct sc7i22_dev {
    struct device *dev;
    /* Character device related */
    struct cdev cdev;
    dev_t devt;
    struct class *class;

    struct mutex lock;
    
    /* Bus specific data */
    union {
        struct i2c_client *i2c;
        struct spi_device *spi;
    };
    bool use_spi;

    /* Sensor configuration */
    bool fifo_enabled;
    unsigned int odr;

    //fd close时要重置
    uint64_t pre_kernel_timestamp;
    uint64_t latest_kernel_timestamp;
    uint64_t kernel_interval_time;
    uint64_t kennel_interval_time_array[9];
    uint64_t last_irq_time;
    uint64_t expected_kernel_timestamp_max;
    unsigned int sensor_interval_time;
    unsigned int sensor_interval_time_array[9];
    uint8_t  idx;

    int gpio;
    unsigned int irq;
    

    /* Ring buffer */
    struct sc7i22_ring_buffer ring_buffer;

    /* FIFO buffer */
    u8 fifo_buffer[SC7I22_MAX_FIFO_SIZE];
    
    spinlock_t               irq_lock;

    /* 工作队列相关 */
    struct work_struct work;
    struct workqueue_struct *wq;
    wait_queue_head_t data_ready;    // 数据就绪等待队列

    /* 高优先级线程 */
    struct task_struct *high_prio_task;
    wait_queue_head_t thread_ready;    // 数据就绪等待队列
    atomic_t wake_flag;
    struct sensor_config sensor_config;
    bool config_finish;

    /* 异步配置相关 */
    struct work_struct config_work;         // 配置工作项
    struct completion config_completion;    // 配置完成通知
    int config_result;                      // 配置结果
#define RETRY_CNT_MAX 3
    int retry_cnt;

    /* umap统计 */
    struct proc_dir_entry *umap_root_dir;
    int missing_cnt;
    int full_cover_cnt;
    int irq_timeout_cnt;        /* hrtimer 兜底触发次数，反映 IMU IRQ 失效程度 */

    /* 高分辨率定时器 */
    struct hrtimer hr_timer;

    unsigned char dev_not_exist;
    /* QS支持 */
    unsigned char opend_count;
    unsigned char quick_start_flag;
};

#endif
