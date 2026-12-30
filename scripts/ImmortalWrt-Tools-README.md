# ImmortalWrt + sing-box 部署与运维工具说明

| 项目 | 内容 |
|---|---|
| 文档版本 | V1.0 |
| 脚本版本 | V1.0.1 |
| 预设 sing-box 版本 | 1.14.11 |
| 更新日期 | 2026-12-31 |
| 适用平台 | ImmortalWrt；DMS 版可在确认后进入其他 OpenWrt 环境 |
| 执行环境 | BusyBox ash / POSIX sh，root 用户 |
| 文档用途 | 安装、配置、维护、故障诊断及恢复 |

> **内部运维资料：** 本文包含公司内网 IP、企业域名及家庭网络规划。建议仅保存于私有仓库或受控文档库；如需公开发布，请先脱敏。仅在获得授权的设备和网络中使用。

## 1. 工具概述

这两个脚本用于自动化部署 ImmortalWrt 与 sing-box，分别面向三河公司旁路由及家庭主路由。

| 对比项 | DMS 公司版 | HOME 家庭版 |
|---|---|---|
| 原始文件名 | `dms-immortalwrt-tool(1).sh` | `home-immortalwrt-tool(1).sh` |
| 建议文件名 | `dms-immortalwrt-tool.sh` | `home-immortalwrt-tool.sh` |
| 路由器角色 | 企业专用旁路由 | 家庭主路由 |
| LAN IP | 10.19.20.3 | 192.168.10.1 |
| DHCP | 初始化时禁用 | 初始化时启用 |
| DNS 设计 | 企业 AD DNS + TUN DNS | 公共 DNS + TUN DNS，保留本地条件转发 |
| WAN | 不自动接管上游网关 | 可选配置 DHCP 或 PPPoE |
| IPv6 | 初始化时关闭本机各 DHCP 池的 RA、DHCPv6、NDP | 保留现有 IPv6 配置 |
| 主要用途 | 企业资源解析、授权客户端互联网访问 | 家庭网络、NAS、公司 VPN 兼容性及互联网访问 |

**两个脚本不能混用。** 公司版会关闭本机 DHCP 服务，家庭版会启用 DHCP 和调整地址池。错误运行网络初始化可能导致网络中断或地址冲突。

## 2. DMS：三河公司旁路由

### 2.1 网络架构

```mermaid
flowchart TD
    GW["公司主网关<br/>10.19.20.1"]
    DMS["ImmortalWrt 旁路由<br/>10.19.20.3<br/>sing-box-dms"]
    AD["AD DNS<br/>10.19.0.8"]
    PC["授权办公终端"]
    MAIL["Exchange<br/>10.19.0.6"]
    PC --> DMS
    DMS --> GW
    DMS --> AD
    PC -. 企业资源访问 .-> MAIL
```

此图为逻辑示意，不表示脚本自动修改公司客户端网关、上游防火墙或路由策略。

### 2.2 预设网络参数

| 参数 | 默认值 |
|---|---|
| 旁路由地址 | `10.19.20.3` |
| 子网掩码 | `255.255.254.0`（/23） |
| 默认网关 | `10.19.20.1` |
| AD DNS | `10.19.0.8` |
| 企业 DNS 域 | `doppelmayr.local`、`doppelmayr.cn` |
| 企业反向解析区域 | `19.10.in-addr.arpa` |
| Exchange 域名 | `mail.doppelmayr.cn` |
| Exchange 内网 IP | `10.19.0.6` |
| TUN DNS | `172.19.0.2` |
| Mixed 代理测试端口 | `7890` |
| DHCP | 初始化时禁用 |
| RA / DHCPv6 / NDP | 初始化时禁用 |

### 2.3 核心功能

- 配置静态 IP、网关及 AD 初始 DNS。
- 关闭专用旁路由自身的 DHCP 地址分配和相关 IPv6 通告服务，避免与企业网络冲突。
- 对企业域名执行 AD DNS 条件转发，添加必要的 DNS Rebind 域例外，而非关闭全局保护。
- 安装匹配当前固件的软件依赖和独立 sing-box 内核。
- 导入 Sub-Store 完整 JSON，执行内核配置校验。
- 创建独立 procd 服务，启动后进行 TUN DNS 验证。
- 集成 dnsmasq，并在 DNS 验收失败时尝试恢复本次备份。
- 测试企业邮件域名、国内外网站 DNS、透明访问及 Mixed 代理。
- 备份和选择性恢复配置。

### 2.4 部署顺序

新设备应先在隔离网络或本地控制台中部署，并确认 IP 未被占用。

1. 菜单 1：状态及环境检查。
2. 菜单 2：初始化网络（仅在必要时执行）。
3. 菜单 3、4：安装依赖及预设 sing-box 核心。
4. 菜单 5：导入完整企业配置。
5. 菜单 6：启动服务、验证 TUN DNS。
6. 菜单 7：集成 dnsmasq。
7. 菜单 9：健康检查，同时从授权客户端验证企业资源。
8. 依据菜单提示设置服务开机启动。

## 3. HOME：家庭主路由

### 3.1 网络架构

```mermaid
flowchart TD
    ISP["联通宽带 / 光猫"]
    HOME["ImmortalWrt 主路由<br/>192.168.10.1<br/>PPPoE / DHCP / sing-box-home"]
    NAS["群晖 NAS<br/>192.168.10.8"]
    PVE["PVE<br/>192.168.10.10"]
    DEV["电脑 / 手机 / 平板<br/>DHCP"]
    ISP --> HOME
    HOME --> NAS
    HOME --> PVE
    HOME --> DEV
```

NAS、PVE 地址为原家庭网络规划示例，脚本不会自动配置这些设备。

### 3.2 预设网络参数

| 参数 | 默认值 |
|---|---|
| LAN IP | `192.168.10.1/24` |
| IPv4 DHCP 池 | `192.168.10.100–192.168.10.199` |
| DHCP 租期 | 12 小时 |
| WAN 接入方式 | 可选 DHCP / PPPoE |
| TUN DNS | `172.19.0.2` |
| Mixed 代理测试端口 | `7893` |
| Clash API 预期地址 | `127.0.0.1:9090` |
| IPv6 | 保留现有配置 |
| DNS Rebind 例外 | `cwac.cc` |
| 备用直连 DNS | `223.5.5.5`、`114.114.114.114` |

### 3.3 核心功能

- 初始化家庭 LAN 及 IPv4 DHCP，保留既有静态租约和自定义 DHCP 选项。
- 可选配置已经绑定正确物理接口的 WAN 为 DHCP 或 PPPoE。
- 保留已有 WAN6、NAT、防火墙、VLAN 与 IPv6 配置，不自动重建这些规则。
- 安装独立 sing-box 核心，导入家庭专用 JSON。
- 检查 native TUN、实际代理节点、策略组以及本地管理接口。
- 创建独立 procd 服务。
- 启动前检查 OpenClash、Nikki、HomeProxy、PassWall 等已启用或运行的冲突服务；不擅自停止其他服务。
- 验证国内 DNS、Fake-IP、Mixed 和透明访问。
- 保留本地 DNS 规则及条件转发；切换 dnsmasq 通用上游并进行验收。
- 支持恢复直连 DNS、停止专用服务、备份及恢复。
- 验收后再单独启用开机启动。

### 3.4 部署顺序

1. 菜单 1：检查 WAN、LAN、DHCP、firewall4 及 TUN 环境。
2. 菜单 2：按需初始化 LAN，已正常运行的主路由可跳过。
3. 菜单 13：按需配置 WAN；正常拨号时跳过。
4. 菜单 3、4：安装依赖及核心。
5. 菜单 5：导入家庭配置。
6. 菜单 6：启动服务，验证 TUN DNS。
7. 菜单 7：集成 dnsmasq。
8. 菜单 9：健康检查，并从 LAN 客户端验证 NAS、网站、公司 VPN、Outlook、SMB 及 IPv6（如已启用）。
9. 菜单 12：全部验收通过后启用开机启动。

## 4. 菜单功能对照

| 菜单 | DMS 公司版 | HOME 家庭版 |
|---:|---|---|
| 1 | 系统状态 / 环境检查 | WAN、LAN、DHCP、firewall4 检查 |
| 2 | 静态 IP、禁用 DHCP/RA、AD 初始 DNS | 初始化 LAN / 启用 IPv4 DHCP |
| 3 | 安装依赖 | 安装依赖 |
| 4 | 安装或更新 sing-box 1.14.11 | 安装 sing-box 1.14.11 |
| 5 | 导入 Sub-Store 完整 JSON，创建专用服务 | 导入家庭 JSON，创建专用服务 |
| 6 | 启动服务、验证 TUN DNS、选择开机启动 | 启动服务，暂不启用开机启动 |
| 7 | 集成 dnsmasq、等待端口、重试验证、失败回滚 | 集成 dnsmasq、等待端口、重试验证、失败回滚 |
| 8 | 恢复 AD DNS / 安全停止服务 | 恢复公共 DNS / 安全停止服务 |
| 9 | 企业 DNS、Mixed、透明访问健康检查 | 家庭 DNS、Mixed、透明访问健康检查 |
| 10 | 备份配置 | 备份配置 |
| 11 | 选择备份恢复 | 选择备份恢复 |
| 12 | — | 验收后启用开机启动 |
| 13 | — | 可选设置 WAN 为 DHCP 或 PPPoE |
| 0 | 退出 | 退出 |

## 5. 文件及服务管理

| 项目 | DMS | HOME |
|---|---|---|
| 二进制 | `/usr/local/bin/sing-box-dms` | `/usr/local/bin/sing-box-home` |
| 配置目录 | `/etc/sing-box-dms/` | `/etc/sing-box-home/` |
| 配置文件 | `/etc/sing-box-dms/config.json` | `/etc/sing-box-home/config.json` |
| 服务文件 | `/etc/init.d/sing-box-dms` | `/etc/init.d/sing-box-home` |
| 备份目录 | `/root/dms-router-backups/` | `/root/home-router-backups/` |

独立内核、配置目录和 procd 服务可以避免直接覆盖系统的通用 sing-box 核心或第三方代理插件配置，但不代表多个透明代理服务可以安全地同时运行。

## 6. 使用方法

### 6.1 启动交互菜单

以下命令使用建议文件名。如仍保留上传时的 `(1)` 后缀，请使用实际文件名并加引号。

公司旁路由：

```sh
sh dms-immortalwrt-tool.sh
```

家庭主路由：

```sh
sh home-immortalwrt-tool.sh
```

### 6.2 查看版本及只读预览

```sh
sh dms-immortalwrt-tool.sh --version
sh dms-immortalwrt-tool.sh --dry-run
sh home-immortalwrt-tool.sh --version
sh home-immortalwrt-tool.sh --dry-run
```

帮助参数为 `--help`。只读预览不会下载、修改配置或重启服务。

### 6.3 导入配置

菜单 5 支持两种来源：

- **本地 JSON 文件（推荐）**：通过 SCP 等受控方式上传。
- **HTTPS 分享链接**：使用 Sub-Store 生成的完整配置链接，交互输入时不回显。

不要将包含真实节点凭据、令牌或订阅链接的配置文件提交到公开仓库。脚本不是订阅转换器，必须提供含实际节点的完整配置。

### 6.4 查看服务日志

```sh
logread | grep -E 'sing-box|dnsmasq' | tail -n 100
```

查看服务状态：

```sh
/etc/init.d/sing-box-dms status
# 或
/etc/init.d/sing-box-home status
```

### 6.5 更新配置及重复运行

- 正常运行后，不需要每次更新配置都重新初始化网络。
- 更新配置前，通过菜单 8 按提示恢复适合当前场景的 DNS，并安全停止专用服务。
- 重新导入配置后，依次执行服务启动、DNS 集成和健康检查。
- HOME 版最终需要在验收后执行菜单 12。
- 如出现故障，优先使用菜单 8 恢复 DNS；必要时选择菜单 11，从对应设备的备份恢复。
- 并非所有网络/WAN 重载失败都能自动回滚；进行高风险网络变更前应准备本地控制台。

## 7. 运行前检查及安全注意事项

- 确认目标设备确实是对应的主路由或旁路由。
- 确认 DHCP 地址池、静态 IP、WAN/LAN 网段不存在冲突。
- 公司部署应遵循总部与当地 IT 的授权及网络安全政策。
- 在安装 kmod 前确认固件版本、内核 ABI 和软件源匹配；不要强制安装不匹配的内核模块。
- 检查 firewall4、nftables 和 `/dev/net/tun`。
- 检查现有代理插件和 DNS 服务，不要重复接管流量。
- 保留本地控制台或直连管理电脑，避免网络重载后失去管理入口。
- 备份可能包含 PPPoE 凭据、订阅节点和企业网络信息，务必限制访问。
- DNS 健康检查通过不代表所有终端、公司 VPN 或服务均已通过验收。
- 脚本绑定当时的网络参数和 sing-box 1.14.11 配置格式；升级固件、内核、配置生成器或 sing-box 后，需要重新验证兼容性。

## 8. 工具定位及维护建议

- **DMS 版**：保留为三河获授权企业旁路由的标准部署及恢复工具。
- **HOME 版**：保留为家庭主路由从 OpenClash 等插件迁移至 sing-box 独立核心时的部署工具。
- **SingBoxStudio / Sub-Store**：负责生成和提供配置；上述脚本负责落地部署、服务管理、DNS 集成及恢复。
- 已稳定运行的路由器不需要为使用这些脚本而重新初始化。
- 本文依据现有 V1.0.1 脚本源代码整理，不代表对新版本固件或新场景进行了实际部署测试。

建议在私有 `infra-configs` 仓库中按如下结构维护（公开仓库仅使用脱敏版本）：

```text
infra-configs/
└── openwrt/
    ├── README.md
    ├── dms/
    │   └── dms-immortalwrt-tool.sh
    └── home/
        └── home-immortalwrt-tool.sh
```

