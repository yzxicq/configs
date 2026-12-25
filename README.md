# Configs | IT 基础架构配置库

集中管理家庭实验室（Home Lab）、企业 IT 环境及云服务器的配置模板、自动化脚本和运维文档。

本仓库以**分类清晰、版本可追溯、部署可复用、变更可回滚**为原则，为网络、系统、虚拟化、容器、基础服务和安全管理提供统一入口。

> **使用提醒**：仓库中的配置可能涉及不同网络环境和软件版本。部署前请核对适用场景、版本、接口、地址及依赖，不要直接将家庭配置用于企业生产环境。

## 目录导航 | Repository Index

| 分类 | 子目录 | 用途 |
| --- | --- | --- |
| 🌐 [Network](network/) | [OpenWrt](network/openwrt/) · [sing-box](network/sing-box/) · [Mihomo](network/mihomo/) · [Tailscale](network/tailscale/) · [WireGuard](network/wireguard/) | 路由、分流、DNS、VPN、网络互联 |
| 🖥️ [Systems](systems/) | [Linux](systems/linux/) · [Windows](systems/windows/) · [OpenWrt](systems/openwrt/) | 系统初始化、基础设置、维护及加固 |
| 🗄️ [Virtualization](virtualization/) | [Proxmox](virtualization/proxmox/) · [Hyper-V](virtualization/hyper-v/) | 虚拟化宿主机、虚拟机、存储及备份 |
| 📦 [Containers](containers/) | [Docker](containers/docker/) · [LXC](containers/lxc/) | Compose、容器模板、部署和维护 |
| ⚙️ [Services](services/) | [Nginx](services/nginx/) · [Vaultwarden](services/vaultwarden/) · [Synology](services/synology/) | 反向代理、密码管理、NAS 服务 |
| 🔐 [Security](security/) | [SSH](security/ssh/) · [Fail2ban](security/fail2ban/) · [Firewall](security/firewall/) | 访问控制、身份验证和安全加固 |
| 🛠️ [Scripts](scripts/) | 自动化脚本 | 初始化工具、批量部署、健康检查及回滚 |
| 📚 [Docs](docs/) | 运维文档 | 架构说明、部署手册、故障排查和恢复流程 |

### 目录结构

```text
infra-configs/
├── network/
│   ├── openwrt/
│   ├── sing-box/
│   ├── mihomo/
│   ├── tailscale/
│   └── wireguard/
├── systems/
│   ├── linux/
│   ├── windows/
│   └── openwrt/
├── virtualization/
│   ├── proxmox/
│   └── hyper-v/
├── containers/
│   ├── docker/
│   └── lxc/
├── services/
│   ├── nginx/
│   ├── vaultwarden/
│   └── synology/
├── security/
│   ├── ssh/
│   ├── fail2ban/
│   └── firewall/
├── scripts/
├── docs/
├── .gitignore
└── README.md
```

### 内容归档规则

- `network/openwrt/`：网络相关配置，例如 UCI 网络、DHCP、DNS、路由和防火墙策略。
- `systems/openwrt/`：系统相关配置，例如软件源、系统维护、时间同步、服务管理和固件部署说明。
- `security/firewall/`：跨平台防火墙安全基线、通用访问控制和审计策略。
- `scripts/`：可直接执行的独立工具；应用专用部署清单留在对应应用目录，避免重复维护。
- `docs/`：跨系统的操作手册、拓扑说明、灾难恢复及故障排查记录。

> Git 不会跟踪空目录；新分类可在首次提交文件时出现。上方目录链接仅在对应路径已提交后可用。

## 快速查找 | Deployment Scenarios

### 网络与代理

以下为已有设计文件的**建议归档路径**，文件上传后即可从此处定位。实际部署状态以对应配置的验证记录为准。

| 场景 | 配置文件 | 初始化工具 |
| --- | --- | --- |
| HOME · 家庭主路由 | [linux-home.json](network/sing-box/linux-home.json) | [home-immortalwrt-tool.sh](scripts/home-immortalwrt-tool.sh) |
| DMS · 企业旁路由 | [linux-dms.json](network/sing-box/linux-dms.json) | [dms-immortalwrt-tool.sh](scripts/dms-immortalwrt-tool.sh) |

| 特性 | HOME | DMS |
| --- | --- | --- |
| 角色 | 家庭主路由 | 企业旁路由 |
| DHCP | 保留或按需启用 | 禁用 |
| DNS | 家庭解析与互联网分流，VPN 客户端负责企业 DNS | 企业域名交给获授权的企业 DNS |
| WAN / NAT | 按家庭上网方式配置，保留现有转发策略 | 不接管上级路由 |
| sing-box | 目标版本 1.14.11（当前模板） | 目标版本 1.14.11（当前模板） |

**注意：** sing-box 模板需由合法的节点来源生成完整运行配置（例如 Sub-Store），并通过目标内核校验。未注入节点的模板不能当作成品运行配置。两套初始化工具不可混用；首次部署应在隔离环境或本地控制台完成验收。当前版本尚需真实设备完整部署验证。

### 常见运维需求

| 我需要…… | 从这里开始 |
| --- | --- |
| 配置跨网络远程访问 | [Tailscale](network/tailscale/) / [WireGuard](network/wireguard/) |
| 初始化 Linux 或 Windows | [Linux](systems/linux/) / [Windows](systems/windows/) |
| 配置 PVE 或 Hyper-V | [Proxmox](virtualization/proxmox/) / [Hyper-V](virtualization/hyper-v/) |
| 部署 Docker 或 LXC 服务 | [Docker](containers/docker/) / [LXC](containers/lxc/) |
| 配置 Nginx 反向代理 | [Nginx](services/nginx/) |
| 部署密码管理服务 | [Vaultwarden](services/vaultwarden/) |
| 管理群晖 NAS | [Synology](services/synology/) |
| 设置 SSH 密钥登录或防暴力破解 | [SSH](security/ssh/) / [Fail2ban](security/fail2ban/) |
| 查找自动化工具、部署手册 | [Scripts](scripts/) / [Docs](docs/) |

## 使用方法 | Usage

1. 找到对应技术分类，确认使用场景（HOME、DMS、DMR、LAB、VPS 或通用模板）。
2. 阅读对应配置说明，确认目标平台、软件版本、前置条件及配置差异。
3. 备份当前系统配置，私下替换环境变量、地址和凭据。
4. 先做语法、依赖和配置校验，再在测试环境执行。
5. 验证网络连通性、服务访问、安全边界和重启后状态；确认无误后投入使用。
6. 提交变更记录，保留上一个可恢复版本。

例如，对已生成完整运行配置的 sing-box 执行：

```sh
sing-box version
sing-box check -c /path/to/config.json
```

对两套初始化脚本进行只读参数预览（不是完整部署模拟）：

```sh
sh scripts/home-immortalwrt-tool.sh --dry-run
sh scripts/dms-immortalwrt-tool.sh --dry-run
```
上传后，家庭路由器可以执行：
```sh
curl -fL \
  https://raw.githubusercontent.com/yzxicq/configs/refs/heads/main/scripts/home-immortalwrt-tool.sh \
  -o /tmp/home-immortalwrt-tool.sh

sh /tmp/home-immortalwrt-tool.sh
```
在公司旁路由可以执行：
```sh
curl -fL \
  https://raw.githubusercontent.com/yzxicq/configs/refs/heads/main/scripts/dms-immortalwrt-tool.sh \
  -o /tmp/dms-immortalwrt-tool.sh
sh /tmp/dms-immortalwrt-tool.sh --version
```
请先审阅脚本，再以适当权限运行。不建议直接执行未经检查的远程脚本，例如将下载内容直接管道传给 Shell。

## 文件命名与版本 | Naming & Versioning

统一采用小写英文、连字符分隔，使用原生文件格式。

**建议格式**

```text
<platform>-<purpose>-<environment>.<ext>
<purpose>-<environment>-<platform>-tool.sh
```

| 环境标识 | 含义 |
| --- | --- |
| `home` | 家庭主网络 |
| `dms` | 三河企业环境 |
| `dmr` | 日照企业环境 |
| `lab` | 测试与实验环境 |
| `vps` | 云服务器环境 |
| `generic` | 通用配置 |

已有的文件名保持不变，例如 `linux-home.json`、`linux-dms.json`。新文件可参考 `ssh-hardening-generic.sh`、`compose-vaultwarden-home.yaml`、`proxmox-backup-lab.md`（仅为命名示例）。

- **配置模板**：使用稳定文件名，通过 Git 历史、提交和标签追踪版本，不反复创建日期后缀副本。
- **自动化工具**：建议在脚本内维护独立版本号，例如 `1.0.0`。
- **软件兼容性**：记录目标软件版本以及已验证的操作系统、硬件架构和内核版本。
- **发布版本**：有必要时建立组件标签，例如 `sing-box-home-v1.0.0`，便于定位及回滚。

建议提交说明：

```text
feat(network): add home sing-box configuration
fix(scripts): improve DNS rollback
docs: update deployment instructions
security(ssh): update hardening baseline
```

## 安全与备份 | Security & Recovery

本仓库用于配置和文档管理，**不是密码库，也不是完整的生产系统备份库**。

- 不提交密码、订阅 Token、API Key、SSH 私钥、WireGuard 私钥、VPN 凭据、真实证书私钥及含密钥的环境文件。
- 使用脱敏模板（如 `.env.example`）并在部署环境中单独提供真实值。
- 企业内部域名、IP、拓扑、防火墙策略等应按公司信息安全政策管理；敏感企业配置建议保存在独立的、获授权的私有仓库。
- 提交前检查 `.gitignore` 是否覆盖私密文件、真实环境文件、临时导出和备份；已跟踪的文件不会仅因加入忽略列表而停止跟踪。
- 如果敏感凭据已经提交，立即轮换凭据，并评估 Git 历史及远程副本的清理。
- 系统备份、数据库、VM/LXC 镜像和 NAS 数据应使用专门的备份方案，而不是 Git。
- 第三方规则和脚本保留来源及授权说明；避免直接提交无权分发的材料。

## 维护与验收 | Maintenance

建议每个子目录在内容增长后增设自己的说明文件，记录：

- 文件用途、部署位置、适用环境及依赖版本
- 配置参数及敏感项说明
- 安装步骤、检查命令及验收结果
- 变更影响和回滚方法
- 上游来源和最近一次验证日期

验证状态可使用以下统一描述：

| 状态 | 含义 |
| --- | --- |
| Template | 配置模板，需填充环境参数或凭据 |
| Validated | 已通过指定版本的语法或配置校验 |
| Tested | 已在测试环境完成实际功能验证 |
| Verified | 已在指定目标环境完成验收 |
| Deprecated | 已停止维护，不建议继续部署 |

---

**Infra Configs** · Infrastructure Configuration & Automation Repository
