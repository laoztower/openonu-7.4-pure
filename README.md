# OpenONU Linux 7.4 纯净版固件云编译仓库

基于 [OpenONU/OpenONU](https://github.com/OpenONU/OpenONU) 官方 `main` 分支（Linux 7.4 内核）构建的 4 款纯净版固件，保留官方基础架构、完整 USB 支持、eBPF/BTF 与 OpenWrt 底层依赖，不杂糅多余第三方插件。

## 目标机型与默认配置

| 变体名称 | 适用设备 | SoC | 类型 | 默认管理 IP | root 密码 | 无线 | USB |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `hg5585f-cu-router` | 烽火 HG5585F-CU | AN7581 | 纯路由器 | `192.168.6.1` | `password` | MT7916 Wi-Fi 6 | 完整保留 |
| `hg5585f-cu-pon` | 烽火 HG5585F-CU | AN7581 | 光猫版 | `192.168.1.1` | `password` | MT7916 Wi-Fi 6 | 完整保留 |
| `xg-040g-md-pon` | 诺基亚 XG-040G-MD (UBI) | AN7581 | 光猫版 | `192.168.1.1` | `password` | 彻底移除 | 完整保留 |
| `xg-040g-mf-pon` | 诺基亚 XG-040G-MF (UBI) | AN7583 | 光猫版 | `192.168.1.1` | `password` | 彻底移除 | 完整保留 |

## 核心特性

- **纯净特性**：保留 `luci-theme-openonu` 主题、简体中文与 HTTPS，光猫版保留完整 PON/OMCI 与 `luci-app-pon`；纯路由版彻底剥离 PON/OMCI/光模块驱动及管理界面，并将 `lan1` 设为 WAN 口。
- **完整 USB 支持**：所有机型保留 USB 2.0/3.0（OHCI/UHCI/EHCI/XHCI）、USB 存储与 UAS、ext4/exfat/ntfs3/vfat 文件系统、USB 网卡与串口驱动。
- **eBPF / BTF 与软件依赖**：开启完整 eBPF/BTF（`CONFIG_BPF`, `CONFIG_BPF_SYSCALL`, `CONFIG_BPF_JIT`, `CONFIG_DEBUG_INFO_BTF`, `CONFIG_CGROUP_BPF`, `CONFIG_NET_CLS_BPF`）及容器/代理所需内核模块，支持后续通过 `opkg` 安装 Mihomo、sing-box、Docker 等软件。

> [!CAUTION]
> 刷机前请务必备份原机光模块校准与身份分区（如 `bosa`、`ri`、`factory`、`reservearea` 等）。
