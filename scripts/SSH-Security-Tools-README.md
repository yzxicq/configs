# SSH Security Tools — VPS SSH 安全加固与运维说明

| 项目 | 内容 |
|---|---|
| 文档版本 | V1.0 |
| 更新日期 | 2026-12-31 |
| 适用场景 | Debian / Ubuntu VPS 的标准 systemd OpenSSH 环境 |
| 精简版 | SSH Key Security Setup V3.0 |
| Fail2ban 版 | SSH Key Setup V2.2.3 |
| 执行方式 | Bash，root 或 sudo |
| 主要目标 | 强制 SSH 公钥认证、允许 root 密钥登录、禁止所有 SSH 用户的密码认证、降低维护成本 |

> **重要：** 两个脚本都会自动实施全局 SSH 密钥认证策略，不再提示输入 `DISABLE`。运行前必须确保持有相应私钥、其他需要登录的账户已具备有效密钥，以及 VPS 服务商应急控制台可用。保留当前 SSH 会话，直到另一条独立的 SSH 连接验证成功。

---

## 1. 工具概述

这两个脚本不是必须同时运行的组件，而是面向不同需求的两套 SSH 加固方案。

| 比较项 | 精简版 | Fail2ban 版 |
|---|---|---|
| 上传文件名 | `setup-ssh-key(2).sh` | `setup-ssh-key-Fail2ban(1).sh` |
| 建议文件名 | `setup-ssh-key.sh` | `setup-ssh-key-Fail2ban.sh` |
| 实际脚本版本 | **V3.0** | **V2.2.3** |
| 脚本自身 Python 依赖 | 无 | Python 3 |
| 安装额外软件 | 否 | 按需安装 Fail2ban、python3-systemd |
| 自动 APT 更新 | 否 | 缺少依赖时执行 |
| 强制公钥认证 | 是 | 是 |
| root 密钥登录 | 允许（须具有有效密钥且符合其他策略） | 同左 |
| SSH 密码及交互式认证 | 禁止 | 禁止 |
| OpenSSH 原生连接限制 | 主动加固 | 不主动增加 |
| 基础公钥重复检测 | 增强 | 有 |
| 危险文件与配置检查 | 增强 | 基础 |
| 备份、语法检查及回滚 | 有 | 有 |
| 独立只读状态参数 | `--status` | 无 |
| Fail2ban | 不安装、不管理 | 自动配置并启用 |
| 新增常驻服务 | 无 | Fail2ban |
| 推荐定位 | 默认 VPS 初始化工具 | 需要按来源 IP 自动封禁的节点 |

### 1.1 如何选择

- 默认采用 V3.0：适合已有 Vaultwarden Ed25519 密钥、仅需 SSH 加固且希望尽量减少运维依赖的个人 VPS。
- 选择 V2.2.3：适合公网 SSH 扫描较多，或者明确需要根据失败日志自动封禁 IP 的 VPS。
- 已部署 Fail2ban 的服务器可以直接升级使用 V3.0；V3.0 不会停止、卸载或清理现有 Fail2ban。
- V3.0 的原生连接限制不等价于 IP 封禁；是否保留 Fail2ban 应结合实际管理需求决定。

---

## 2. 共同功能及认证策略

### 2.1 公钥认证

两个脚本均支持有效的 OpenSSH 单行公钥，包括 Ed25519、RSA、ECDSA 以及相应的安全密钥类型。实际登录还受 OpenSSH 算法策略、账户状态、文件权限及其他访问控制影响。

推荐使用 Vaultwarden 中 SSH Key 条目的 **Public Key（公钥）**，例如：

```text
ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA... admin-key
```

不要录入私钥或 SHA256 指纹。脚本会使用 `ssh-keygen -lf` 输出公钥指纹，便于比对。

公钥文件按选定用户的 Home 目录存放：

| 用户 | 默认公钥文件示例 |
|---|---|
| root | `/root/.ssh/authorized_keys` |
| 普通用户 alice | `/home/alice/.ssh/authorized_keys`（以实际 Home 为准） |

两者均以目标用户身份处理密钥文件，并将 `.ssh` 和 `authorized_keys` 权限设置为 700、600。已有文件所有者不符合预期时会拒绝处理，而不是擅自批量修改所有者。

### 2.2 共同实施的 SSH 策略

```ini
PubkeyAuthentication yes
AuthenticationMethods publickey
PermitRootLogin prohibit-password
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
```

| 参数 | 说明 |
|---|---|
| PubkeyAuthentication | 启用公钥认证 |
| AuthenticationMethods | 要求公钥认证 |
| PermitRootLogin | 允许 root 密钥登录，禁止其密码和键盘交互式认证 |
| PasswordAuthentication | 禁止 SSH 密码认证 |
| KbdInteractiveAuthentication | 禁止 SSH 键盘交互式认证 |
| PermitEmptyPasswords | 禁止空密码 |

部分 OpenSSH 版本会把 `prohibit-password` 显示为 `without-password`，含义相同。

脚本不会删除系统用户密码，不会改变正常的本地控制台或 sudo 密码验证策略，也不会把所录入的同一个公钥自动分配给其他用户。

### 2.3 管理配置块

两个脚本在 `/etc/ssh/sshd_config` 开头维护同一组标记：

```text
# BEGIN setup-ssh-key managed settings
...
# END setup-ssh-key managed settings
```

以此避免重复添加配置块，并使普通全局默认设置按预期被管理配置优先覆盖。特殊 `Match`、Include 或服务命令行配置需要单独审查。

---

## 3. 精简版 V3.0

### 3.1 执行方法

```bash
chmod +x setup-ssh-key.sh
sudo bash setup-ssh-key.sh
```

如已经是 root，直接执行即可。若未重命名附件，则使用实际文件名：

```bash
bash "setup-ssh-key(2).sh"
```

常规交互仅包括：

1. 输入要配置的 SSH 登录用户，直接回车使用默认用户。
2. 粘贴完整 SSH 公钥并回车。

其余步骤自动完成，不再要求输入 DISABLE。

### 3.2 新增 OpenSSH 原生加固参数

除共同认证策略外，V3.0 默认实施：

```ini
StrictModes yes
MaxAuthTries 3
MaxSessions 5
LoginGraceTime 60
MaxStartups 10:30:30
LogLevel VERBOSE
```

| 参数 | 说明 |
|---|---|
| StrictModes | 检查密钥文件及目录的安全权限 |
| MaxAuthTries 3 | 单个连接最多 3 次认证尝试，不是按 IP 跨连接计数 |
| MaxSessions 5 | 单个 SSH 连接最多 5 个会话，不是整台服务器的登录人数上限 |
| LoginGraceTime 60 | 未认证连接的登录宽限时间，单位秒 |
| MaxStartups 10:30:30 | 从 10 个并行未认证连接起按概率拒绝，初始概率 30%，达到 30 个时完全拒绝新增未认证连接 |
| LogLevel VERBOSE | 增强 SSH 认证日志 |

脚本对现有数值限制采取较严格的设置：MaxAuthTries、MaxSessions、LoginGraceTime 采用不超过默认上限的现有值（原 LoginGraceTime 为 0，即不限制时，改为 60）；MaxStartups 保留较低的起始、满载阈值及较高的初始拒绝概率。实际输出不一定与上面的默认值完全相同。

### 3.3 执行逻辑

```mermaid
flowchart TD
    A["检查权限、依赖、SSH 服务与既有配置"] --> B["扫描 Include / Match 及服务启动选项"]
    B --> C["选择用户、录入并验证公钥"]
    C --> D["构建候选配置并验证最终策略"]
    D --> E["检查密钥文件并安全安装公钥"]
    E --> F{"配置是否变化？"}
    F -- 否 --> H["输出有效配置"]
    F -- 是 --> G["备份、原子替换、重载服务"]
    G --> I{"配置及服务检查通过？"}
    I -- 是 --> H
    I -- 否 --> R["尝试恢复 SSH 配置，保留已添加公钥"]
    H --> J["保留当前会话，在新窗口验证密钥登录"]
```

### 3.4 安全保护

- 使用 Bash 与系统基础工具完成配置，不调用 Python、APT 或其他安装程序。
- 检查标准 OpenSSH 服务、服务启动命令及环境文件；遇到不支持的自定义服务或复杂 Include、Match 时停止，避免覆盖特殊策略。
- 验证公钥算法是否被现有 SSH 配置允许；不自动放宽算法策略。
- 防止将注释中的公钥误认为已授权的公钥。
- 检测同一公钥的已有授权限制（如 from、command、no-pty），拒绝绕过。
- 检查 Home 所有者及可写权限，拒绝危险的符号链接、硬链接和异常密钥文件。
- 采用临时文件、备份及原子替换；在覆盖前检查原配置是否被其他程序修改。
- 检测原有 SSH 端口、监听地址及地址族是否在候选配置中保持不变。
- 使用 flock 与 Fail2ban 版共享并发锁。
- 失败或可捕获中断时尝试恢复 SSH 配置；公钥变更通常保留。
- 不关闭既有 SSH 转发、SFTP、NetBird 或其他服务，也不修改业务防火墙。

### 3.5 查询状态和帮助

```bash
sudo bash setup-ssh-key.sh --status
bash setup-ssh-key.sh --help
```

--status 为只读操作，显示 SSH 配置及 ssh.service 状态，不修改文件、不重载服务。它读取配置，不代表实际客户端认证已成功；非标准服务名称或 Match 策略需额外核对。

---

## 4. Fail2ban 版 V2.2.3

### 4.1 执行方法

```bash
chmod +x setup-ssh-key-Fail2ban.sh
sudo bash setup-ssh-key-Fail2ban.sh
```

如使用原上传文件名：

```bash
bash "setup-ssh-key-Fail2ban(1).sh"
```

通常只需输入登录用户及公钥。遇到自定义 AuthorizedKeysFile 或禁止 root 登录的特殊配置时，会额外询问是否调整。

### 4.2 执行逻辑

1. 检测基础环境及原有 OpenSSH 配置。
2. 录入用户与公钥并安装到 authorized_keys。
3. 应用全局强制公钥认证策略（特殊 Match 策略会阻止全局加固）。
4. 识别 SSH TCP 端口，包括能够识别的当前连接端口。
5. 缺少 Fail2ban 或相关依赖时更新 APT 并安装软件。
6. 生成独立 SSH Jail 配置并执行配置检查。
7. 启动或重载 Fail2ban，等待服务 Socket 与 sshd Jail 就绪。
8. 检查实际 maxretry、findtime、bantime 后启用服务开机启动。
9. 失败时输出诊断；在本次修改了 Jail 文件的情况下尝试回滚该文件。

V2.2.3 保留 Python 3 作为前置依赖，用于递归配置扫描、管理块编辑和 Fail2ban 参数解析。脚本只在需要时通过 APT 安装 Fail2ban 和 python3-systemd；不会主动补装缺失的 Python 解释器。

### 4.3 Fail2ban 配置

路径：

```text
/etc/fail2ban/jail.d/zz-setup-ssh-key.local
```

以 SSH 端口 22 为例，实际生成的配置：

```ini
# Managed by setup-ssh-key V2.2.3
[sshd]
enabled = true
port = 22
protocol = tcp
backend = systemd
filter = sshd[mode=aggressive]
maxretry = 3
findtime = 1800
bantime = 172800
bantime.increment = true
bantime.factor = 2
bantime.maxtime = 2592000
usedns = no
```

| 参数 | 设置 |
|---|---|
| 失败阈值 | 3 次匹配的失败记录 |
| 统计窗口 | 30 分钟（1800 秒） |
| 初始封禁 | 48 小时（172800 秒） |
| 递增封禁 | 启用 |
| 递增系数 | 2 |
| 最大封禁时间 | 30 天（2592000 秒） |
| 日志后端 | systemd |
| 检测模式 | aggressive |
| 封禁动作 | 使用系统及已有配置中的有效 ban action |
| IPv4 / IPv6 | 取决于 Fail2ban 版本和实际防火墙后端 |

> 3 次指同一来源 IP 在统计窗口中匹配到的失败日志记录，不一定是一一对应的 SSH 登录次数。递增封禁的具体时长由所用版本、公式、已有配置及历史数据库决定；不能仅凭 factor=2 认定每次必然按固定倍数增长。

### 4.4 服务可靠性

- 启动后轮询 fail2ban-client ping，每秒检查一次，最多 30 次。
- 独立等待 sshd Jail 状态就绪。
- 服务 Socket 长时间不可用时尝试一次受控重启。
- 失败时输出 systemctl 状态与最近 50 条 journal 服务日志。
- 检查三个基础封禁参数的生效值。
- 不清空系统防火墙或其他 Jail，正常重载时尽量保留现有封禁记录。
- Fail2ban 部署失败时，不自动恢复已经完成的 SSH 加固。

### 4.5 常用运维命令

```bash
fail2ban-client ping
fail2ban-client status
fail2ban-client status sshd
fail2ban-client get sshd maxretry
fail2ban-client get sshd findtime
fail2ban-client get sshd bantime
fail2ban-client get sshd banip
systemctl is-enabled fail2ban
systemctl is-active fail2ban
```

预期基础参数为 3、1800、172800；服务应为 enabled、active。

查看日志与检查配置：

```bash
journalctl -u fail2ban -n 50 --no-pager
fail2ban-client -t
fail2ban-client reload
```

通过 VPS 服务商应急控制台解除误封（替换示例地址为实际来源 IP）：

```bash
fail2ban-client set sshd unbanip 192.0.2.10
```

家庭 PPPoE 动态 IP 不应被自动加入永久白名单；脚本未添加此类白名单。若使用 NetBird/Tailscale 的虚拟地址登录，也应留意误封。

---

## 5. 重复运行及版本升级

| 场景 | 处理方式 |
|---|---|
| 同一用户、相同公钥 | 两者均尝试去重；V3.0 更严格地区分注释与授权限制 |
| 同一用户、新公钥 | 保留其他既有公钥并追加新公钥 |
| 新用户 | 配置新用户自己的授权密钥文件 |
| 配置内容一致 | 跳过 SSH 配置备份和重载 |
| 配置发生变化 | 创建 SSH 配置备份，再验证、替换和重载 |
| 同时运行两个脚本 | 使用同一个锁避免相互并发修改 |
| V2.2.3 升级到 V3.0 | 迁移已知管理块，保留既有公钥和标准路径 |
| V3.0 后运行 V2.2.3 | 通常保留管理块中的原生连接限制，并额外配置 Fail2ban；仍需验收 |
| V3.0 后需要撤销 Fail2ban | 不会自动撤销，需人工评估既有 Jail 和服务依赖 |
| V2.2.3 重复运行 | Jail 内容不变时跳过文件替换，但仍可能重载 Fail2ban 并检查运行状态 |

V3.0 的检查更加保守，部分旧版可处理的自定义公钥路径、特殊 Include 和服务参数在 V3.0 中会拒绝自动修改。如遇此类情况，应人工审查而不是取消检查强行运行。

---

## 6. 文件、备份及恢复

| 对象 | 路径 / 说明 |
|---|---|
| SSH 主配置 | `/etc/ssh/sshd_config` |
| SSH Include 目录 | 通常为 `/etc/ssh/sshd_config.d/`，以实际配置为准 |
| 用户密钥 | `~/.ssh/authorized_keys` |
| SSH 配置备份 | `/etc/ssh/sshd_config.backup.XXXXXXXX` |
| V3.0 既有密钥备份 | `~/.ssh/authorized_keys.bak.XXXXXXXX` |
| V2.2.3 既有密钥备份 | `~/.ssh/authorized_keys.bak.<日期时间>.<PID>` |
| Fail2ban Jail | `/etc/fail2ban/jail.d/zz-setup-ssh-key.local` |
| Fail2ban Jail 备份 | `/etc/fail2ban/jail.d/.setup-ssh-key.backup.XXXXXXXX` |
| 共享并发锁 | `/run/lock/setup-ssh-key.lock` |

### 6.1 SSH 配置恢复

通过 VPS 服务商的应急控制台或仍在运行的管理会话，先查找并确认需要恢复的备份：

```bash
ls -lt /etc/ssh/sshd_config.backup.*
```

以下为恢复模板，必须替换为实际存在、已核对的备份文件：

```bash
backup='/etc/ssh/sshd_config.backup.XXXXXXXX'
sshd -t -f "$backup" && cp -a -- "$backup" /etc/ssh/sshd_config && sshd -t && systemctl reload ssh
```

如果实际服务名是 sshd.service，则改用该名称。V3.0 在修改成功后会直接输出对应实际备份路径的应急恢复命令。恢复前确认旧配置安全且兼容当前 Include 文件；恢复可能重新启用密码登录。

### 6.2 回滚边界

- 自动回滚主要针对 SSH 配置和 Fail2ban Jail 配置的可检测故障。
- 不保证回滚已安装的软件包、权限调整、新增公钥或所有其他状态变化。
- 无法验证客户端是否真的持有匹配私钥；不会因客户端登录失败自动定时恢复密码。
- SIGKILL、断电、系统崩溃等故障不一定能触发自动回滚。
- 不应通过删除 sshd_config 或清空 authorized_keys 来尝试恢复。

---

## 7. 部署验收与常见故障

### 7.1 验收 SSH

在 VPS 执行：

```bash
sshd -t
sshd -T | grep -E '^(permitrootlogin|pubkeyauthentication|passwordauthentication|kbdinteractiveauthentication|authenticationmethods|strictmodes|maxauthtries|maxsessions|logingracetime|maxstartups|loglevel) '
```

两个版本共通的预期认证配置：

```text
permitrootlogin without-password
pubkeyauthentication yes
passwordauthentication no
kbdinteractiveauthentication no
authenticationmethods publickey
```

V3.0 还会设置 StrictModes、连接限制和详细日志。遇到特殊上下文规则，应使用实际来源 IP、账户和端口通过 sshd -T -C 核查。

使用另一客户端终端测试实际登录（替换示例地址、用户和私钥路径）：

```bash
ssh -o IdentitiesOnly=yes -i /path/to/private-key -o PreferredAuthentications=publickey root@192.0.2.20
```

SSH 非默认端口需添加 `-p <端口>`。若选择 Bitwarden SSH Agent，可使用相应的客户端密钥选择方式，不必导出私钥。确认新会话可用后再关闭旧会话。

### 7.2 常见故障

| 日志或现象 | 处理建议 |
|---|---|
| Permission denied (publickey) | 核对用户名、实际公钥文件、客户端私钥、密钥指纹及账户限制 |
| Too many authentication failures | 指定正确客户端密钥，避免 Agent 自动尝试大量无关密钥 |
| Match directive found | 停止自动加固，人工审查特殊 SSH 访问策略 |
| Custom SSH service command line detected | 检查 systemd unit、ExecStart、环境参数及服务实际配置 |
| Nonstandard AuthorizedKeysFile | 核对自定义密钥文件路径，避免随意覆盖既有策略 |
| Home directory is group/world writable | 先审查 Home 目录所有者及权限；不要盲目递归 chmod |
| Same key exists with authorization options | 保留已有密钥限制，人工审查是否应该新增独立密钥 |
| Configuration already up to date | 配置幂等性正常，无需创建 SSH 备份或重载 |
| The package cache file is corrupted | APT 索引损坏，修复 APT 环境后重跑 V2.2.3；V3.0 不依赖 APT |
| Failed to access socket path | 检查 Fail2ban 服务及日志；V2.2.3 已增加等待就绪逻辑 |
| allowipv6 not defined, Using default auto | 属于部分 Fail2ban 版本的默认值提示，不单独表示部署失败 |
| Fail2ban setup failed. SSH key changes remain applied | SSH 安全策略仍可能已生效；重点检查 Fail2ban 与 APT，不要直接恢复 SSH |

相关日志：

```bash
journalctl -u ssh -n 50 --no-pager
journalctl -u fail2ban -n 50 --no-pager
```

---

## 8. 版本沿革及测试边界

| 版本 | 主要变化 |
|---|---|
| V2.1 | 公钥配置、全局强制公钥认证及幂等性 |
| V2.2 | 集成 Fail2ban |
| V2.2.1 | 修复带单位的封禁时长解析 |
| V2.2.2 | 取消 DISABLE 确认 |
| V2.2.3 | 增加 Fail2ban Socket / Jail 就绪检测、重试与诊断 |
| V3.0 | 独立无 Fail2ban 版本；移除 Python 和 APT 依赖，增强前置验证、原生连接限制和回滚逻辑 |

已有会话中的实际验证：V2.2.3 在 Debian 12（Fail2ban 1.0.2）及 Debian 13（Fail2ban 1.1.0）VPS 上完成部署；另有 VPS 因 APT 索引损坏未完成 Fail2ban 部署。真实封禁、重启后的长期运行及 IPv6 封禁未全部验收。

V3.0 之前完成过 Bash 语法、Debian 13 OpenSSH 10.0 配置解析、旧管理块迁移、重复执行、权限及公钥识别、特殊配置拒绝和模拟回滚测试，但尚无本次文档所依据的真实 VPS 完整运行日志。

已知限制：

- V2.2.3 的公钥去重采用较简单的字段匹配，在注释或带限制的授权条目下不如 V3.0 严格。
- V2.2.3 不主动设置 StrictModes 或原生连接限制，仅保持既有相应策略。
- 两个版本均不管理系统安全更新、完整防火墙基线或失窃私钥的撤销流程。
- 脚本通过配置检查不能替代新 SSH 会话的真实登录和实际防护验收。

本说明依据本次上传的两个脚本源代码及既往验证记录整理，不修改脚本本身。

---

## 9. 推荐仓库结构

```text
infra-configs/
└── linux/
    └── ssh/
        ├── README.md
        ├── setup-ssh-key.sh
        └── setup-ssh-key-Fail2ban.sh
```

建议通过 Git 标签或文件头版本保留变更记录。默认脚本使用 V3.0；Fail2ban 版作为按需部署选项。Vaultwarden 私钥、真实订阅凭据、生产服务器备份及其他敏感信息不得提交到公开仓库。
