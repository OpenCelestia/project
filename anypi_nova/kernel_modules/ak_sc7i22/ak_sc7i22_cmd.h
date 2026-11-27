#ifndef __LINUX_SC7I22_CMD_H__
#define __LINUX_SC7I22_CMD_H__

#include <linux/types.h>
#include <linux/ioctl.h>

#define IOC_MAGIC 'm'

// 命令类型定义
// #define _IOC(cmd, nr, type) _IOWR(IOC_MAGIC, nr, type)

// 命令分组（每个功能模块分配不同的命令号）
enum ioctl_commands {
    IOC_SET_CONFIG,
    IOC_GET_LATEST_TIMESTAMP,

    // 传感器配置
    IOC_SET_ACCEL_RANGE,
    IOC_SET_GYRO_RANGE,
    IOC_SET_ACCEL_CONFIG,        // 配置加速度计（量程、带宽等）
    IOC_SET_GYRO_CONFIG,         // 配置陀螺仪（量程、带宽等）
    IOC_SET_PWR_MGMT,            // 配置电源管理
    IOC_SET_SLEEP_MODE,
    IOC_SET_HCPF, 
    IOC_SET_DLPF,                
    IOC_SET_SAMPLE_RATE_DIV,

    // FIFO控制
    IOC_ENABLE_FIFO,             // 使能FIFO + 配置加速度计、陀螺仪写入FIFO

    // 寄存器读写
    IOC_READ_REGISTER,
    IOC_WRITE_REGISTER,

    // 传感器数据读取
    // IOC_READ_ACCEL_DATA,         // 读取实时加速度计数据
    // IOC_READ_GYRO_DATA,          // 读取实时陀螺仪数据
    // IOC_READ_TEMP_DATA,          // 读取温度数据

    // 校准与自检
    // IOC_TRIGGER_SELF_TEST,       // 触发自检测试
    // IOC_SET_OFFSETS,             // 设置传感器偏移值
    IOC_SET_GYRO_SELF_TEST,
    IOC_SET_ACCEL_SELF_TEST,

    // 中断控制
    // IOC_SET_INT_PIN_CFG,         // 配置中断引脚（触发模式、极性等）
    IOC_SET_INT_ENABLE,          // 使能中断源（如FIFO溢出、数据就绪）
    // IOC_READ_INT_STATUS,         // 读取中断状态寄存器
    IOC_SET_QUICK_START_FLAG,
};

#define IOC_SET_ACCEL_RANGE        _IOW(IOC_MAGIC, 1, uint8_t*)
#define IOC_SET_GYRO_RANGE         _IOW(IOC_MAGIC, 2, uint8_t*)
#define IOC_SET_ACCEL_CONF        _IOW(IOC_MAGIC, 3, uint8_t*)
#define IOC_SET_GYRO_CONF        _IOW(IOC_MAGIC, 4, uint8_t*)
#define IOC_SET_PWR_MGMT            _IOW(IOC_MAGIC, 5, uint8_t*)
#define IOC_SET_HCPF                _IOW(IOC_MAGIC, 6, uint8_t*)
#define IOC_SET_DLPF                _IOW(IOC_MAGIC, 7, struct low_pass_filter)
#define IOC_FIFO_CONF             _IOW(IOC_MAGIC, 8, uint8_t*)
#define IOC_READ_REGISTER           _IOWR(IOC_MAGIC, 9, struct reg_access)
#define IOC_WRITE_REGISTER          _IOW(IOC_MAGIC,  10, struct reg_access)
#define IOC_SET_INT_CONF          _IOW(IOC_MAGIC, 11, uint8_t*)
#define IOC_SET_CONFIG          _IOW(IOC_MAGIC, 12, struct sensor_config*)
#define IOC_GET_LATEST_TIMESTAMP          _IOW(IOC_MAGIC, 13, uint64_t*)
#define IOC_SET_QUICK_START_FLAG          _IOW(IOC_MAGIC, 14, uint8_t*)

struct reg_access {
    uint8_t reg_addr; // 寄存器地址
    uint8_t value;    // 读/写的数据（32位足够存放16/8位寄存器值）
};


// FIFO配置参数
struct fifo_config {
    uint8_t fifo_en;      // FIFO使能位（如加速度计+陀螺仪）
    uint16_t watermark;   // FIFO水位标记（可选）
};

// 中断配置参数
struct int_config {
    uint8_t latching_en;  // 中断电平保持使能
    uint8_t active_high;  // 中断引脚极性（高/低有效）
    uint8_t int_sources;  // 使能的中断源（如FIFO溢出）
};

// 传感器数据结构
union sensor_data {
    struct {
        int16_t x, y, z;  // 16位原始数据
    } raw;
    struct {
        float x, y, z;    // 转换后的物理量（可选）
    } scaled;
};

typedef enum  
{
    FUNC_DISABLE = 0x00,        /**< disable function */
    FUNC_ENABLE  = 0x01,        /**< enable function */
}enable_mode_t;

typedef enum  
{
    TEMP_ACC_GYR_OFF,
    TEMP_ACC_GYR_ON,
}pwr_ctrl_t;

typedef enum  
{
    FULL_SCALE_RANGE_125    = 0x4,
    FULL_SCALE_RANGE_250    = 0x3,
    FULL_SCALE_RANGE_500    = 0x2,
    FULL_SCALE_RANGE_1000   = 0x1,
    FULL_SCALE_RANGE_2000   = 0x0,
}gyro_scale_range_t;

typedef enum  
{
    FULL_SCALE_RANGE_2G    = 0x0,
    FULL_SCALE_RANGE_4G    = 0x1,
    FULL_SCALE_RANGE_8G   = 0x2,
    FULL_SCALE_RANGE_16G   = 0x3,
}accel_scale_range_t;

typedef enum  
{
    ACC_ORD_0_78Hz    = 0x1,
    ACC_ORD_1_5Hz    = 0x2,
    ACC_ORD_3_125Hz   = 0x3,
    ACC_ORD_6_25Hz   = 0x4,
    ACC_ORD_12_5Hz    = 0x5,
    ACC_ORD_25Hz    = 0x6,
    ACC_ORD_50Hz   = 0x7,
    ACC_ORD_100Hz   = 0x8,
    ACC_ORD_200Hz   = 0x9,
    ACC_ORD_400Hz   = 0xa,
    ACC_ORD_800Hz   = 0xb,
    ACC_ORD_1600Hz   = 0xc,
}acc_odr_t;

struct acc_conf {
    accel_scale_range_t         acc_range;  //量程
    acc_odr_t                   acc_odr;    //输出频率
    uint8_t                     acc_bwp;
    bool                        acc_filter_perf_enable; //高性能模式
};

typedef enum  
{
    GYRO_ORD_25Hz    = 0x6,
    GYRO_ORD_50Hz    = 0x7,
    GYRO_ORD_100Hz   = 0x8,
    GYRO_ORD_200Hz   = 0x9,
    GYRO_ORD_400Hz   = 0xa,
    GYRO_ORD_800Hz   = 0xb,
    GYRO_ORD_1600Hz   = 0xc,
}gyro_odr_t;

struct gyro_conf {
    gyro_scale_range_t          gyro_range;
    gyro_odr_t        gyro_odr;
    uint8_t           gyro_bwp;
    bool              filter_perf_enable;
    bool              noise_perf_enable;
};

/*
DLPF  Ft[Hz]@12.5Hz  Ft[Hz]@25Hz  Ft[Hz]@50Hz  Ft[Hz]@100Hz  Ft[Hz]@200Hz  Ft[Hz]@400Hz
====  ==============  ===========  ===========  ============  ============  ============
 00           0.45         0.90         1.84          3.70          7.42         14.86
 01           1.07         2.15         4.32          8.67         17.37         34.76
 10           1.39         2.79         5.60         11.23         22.49         45.00
 11           1.50         2.99         6.01         12.05         24.13         48.28
*/
typedef enum                         
{                                    
    LOW_PASS_FILTER_0 = 0x00,        
    LOW_PASS_FILTER_1 = 0x01,        
    LOW_PASS_FILTER_2 = 0x02,        
    LOW_PASS_FILTER_3 = 0x03,        

} low_pass_filter_t;

struct low_pass_filter {
    low_pass_filter_t lpf_sel;
    bool              lpf_enable;
};

/*
HPCF  Ft[Hz]@12.5Hz  Ft[Hz]@25Hz  Ft[Hz]@50Hz  Ft[Hz]@100Hz  Ft[Hz]@200Hz  Ft[Hz]@400Hz
====  ==============  ===========  ===========  ============  ============  ============
00         1.000         2.000         4.000         8.000        16.000        32.000
01         0.500         1.000         2.000         4.000         8.000        16.000
10         0.100         0.200         0.400         0.800         1.600         3.200
11         0.025         0.050         0.100         0.200         0.400         0.800
*/
typedef enum                         
{                                    
    HIGH_PASS_FILTER_0 = 0x00,        
    HIGH_PASS_FILTER_1 = 0x01,        
    HIGH_PASS_FILTER_2 = 0x02,        
    HIGH_PASS_FILTER_3 = 0x03,        

} high_pass_filter_t;

struct high_pass_filter {
    high_pass_filter_t hpf_sel;
    bool              hpf_enable;
};


// 传感器配置参数
struct sensor_config {
    struct acc_conf             acc_config;
    struct gyro_conf            gyro_config;
    struct high_pass_filter     hpf_config;
    struct low_pass_filter      lpf_config;
};

#endif