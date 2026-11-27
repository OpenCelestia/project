# Celestia · project

各产品/目标板的工程配置与打包入口。当前包含三套产品：

| 产品 | 目标板 / SoC |
|------|--------------|
| `anypi_luna` | AK3918 系列（AnyCloud39AV100_V2） |
| `anypi_nova_dev` | AK3918AV200（AnyCloud39AV200） |
| `anypi_nova_dev` | AK3918AV200 精简版 |

每个产品目录包含 `config`、`config.mk`、`include`、`build_soc_system.sh`、`package.sh` 等构建与打包配置。

## 构建

由顶层 `repo` 工程统一构建，使用工程根目录的 `build.sh` 选择对应产品目标。

## 许可

以 **Apache License 2.0** 授权，详见 [LICENSE](LICENSE) 与 [NOTICE](NOTICE)。

> ⚠️ **重要**：各产品 `system/AnyCloud39AV*` 目录为 **Anyka SoC BSP/SDK（厂商专有）**，以及 `patch/platform/lib/` 下的 `libak_nne`、`libak_nna`、`libmpi_svp` 等**厂商二进制**、模型/字库/烧录工具，均**不受 Apache-2.0 覆盖**，不得随开源版本公开分发，须经授权渠道单独获取。
>
> 板级配置（`wpa_supplicant.conf`、`*_wlan_config.ini` 等）**不得**包含真实 Wi-Fi 凭据，请使用占位符。

## 贡献

见 [CONTRIBUTING.md](CONTRIBUTING.md)（采用 DCO，提交需 `-s` 签名）。
