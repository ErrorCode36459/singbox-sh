# Sing-box 多协议一键部署脚本

![Script version](https://img.shields.io/badge/脚本版本-V2.0.1-blue)
![Platform](https://img.shields.io/badge/Platform-Linux-green)
![Core](https://img.shields.io/badge/sing--box-1.14%2B-orange)

面向 Linux VPS 的 sing-box 自动化部署与管理工具，支持八种入站协议、落地机直连、线路机中转及独立路由管理。采用单文件 Bash 启动器和内嵌 Python 3 标准库，通过 `sb` 命令进行日常管理。

本项目基于 [caigouzi121380/singbox-deploy](https://github.com/caigouzi121380/singbox-deploy) 修改而来，感谢原作者。

> 当前文档对应主分支 V2.0.1。脚本版本与 sing-box 内核版本相互独立；内核自动获取官方最新稳定版本。实际服务器部署和各协议客户端兼容性仍需实机验证。

## 一键部署

以 root 身份运行，安装前请确保能够访问 GitHub、软件包仓库及所选协议需要的网络资源。

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/ErrorCode36459/singbox-sh/main/install-singbox-sh.sh)"
```

也可以先下载源码检查，再执行（推荐用于排查安装问题）：

```bash
curl -fsSL https://raw.githubusercontent.com/ErrorCode36459/singbox-sh/main/install-singbox-sh.sh -o install-singbox-sh.sh
bash install-singbox-sh.sh
```

安装完成后，输入：

```bash
sb
```

## 系统与环境要求

| 系统 | 依赖安装 | 服务管理 |
| --- | --- | --- |
| Debian / Ubuntu | apt | Systemd |
| Alpine | apk | OpenRC |
| CentOS / RHEL / Fedora / Rocky Linux / AlmaLinux | yum / dnf | Systemd |

- 支持 x86_64（amd64）及 aarch64（arm64）。
- 需要 Bash、Python 3、curl、OpenSSL、CA 证书及 iproute2（RPM 系统为 iproute）；脚本检测关键命令并尝试安装缺失依赖。
- 内核从 sing-box 官方 GitHub Releases 下载，根据系统选择 musl 或适用的 glibc 发行文件，并检查 SHA256 和内核版本。
- 配置以 sing-box 1.14 系列为适配基准，拒绝 Alpha、Beta 等非正式版本；超出已验证版本系列时需要确认。
- 需要足够的磁盘、内存以及可正常使用的 Systemd 或 OpenRC。低内存容器请先阅读下方故障排查。
- 请自行放行对应 TCP / UDP 监听端口；不自动修改系统防火墙或云平台安全组。

## 支持协议

安装时输入协议编号，支持空格分隔多选，例如 `1 2 4 5`。

| 编号 | 协议 | 服务端监听传输 | 客户端输出 |
| --- | --- | --- | --- |
| 1 | Shadowsocks (SS) | TCP / UDP | SS 分享链接 |
| 2 | Hysteria2 (HY2) | UDP | HY2 分享链接 |
| 3 | TUIC | UDP | TUIC 分享链接 |
| 4 | VLESS Reality | TCP | VLESS 分享链接 |
| 5 | AnyTLS | TCP | AnyTLS 分享链接 |
| 6 | Snell | TCP（脚本保守检查 TCP / UDP 端口占用） | 客户端参数 |
| 7 | NaiveProxy | TCP（HTTP/2）/ UDP（QUIC） | 客户端参数及符合条件的分享链接 |
| 8 | Trojan | TCP | Trojan 分享链接 |

SS 支持 `2022-blake3-aes-128-gcm` 和 `aes-128-gcm`。Reality 支持自定义 SNI，默认 `addons.mozilla.org`。Snell 入站可选择版本 5（兼容 v4 客户端）或 6。不同客户端对分享链接和协议版本的支持存在差异，请以客户端实际支持为准。

HY2、TUIC、AnyTLS、NaiveProxy、Trojan 支持自签证书或用户提供的 PEM 证书及私钥，默认选择用户提供证书。脚本检查证书有效期、域名/IP 匹配及公私钥对应关系。自签证书仅建议用于测试；NaiveProxy 自签证书需要在客户端信任对应证书，不应关闭验证。

## 主要功能

### 落地机部署

- 多协议按需部署，自动生成密码、UUID、Reality 密钥及 ShortID。
- 自动获取公网 IP，也可自定义 IPv4、IPv6 或 DDNS 域名及节点名称。
- 手动指定监听端口，或自动选择可用随机端口，检查端口范围及占用。
- 生成新版 DNS、路由配置和客户端连接信息。
- 自动配置系统服务与开机自启；通过管理面板控制服务。

### 线路机部署

线路机可部署全部八种入站协议，目前落地机出站仅支持 Shadowsocks 链接，不支持 SS 插件参数。

```text
客户端 ── SS / HY2 / TUIC / Reality / AnyTLS / Snell / Naive / Trojan
                         │
                       线路机
                         │ SS 出站
                       落地机
                         │
                       互联网
```

部署方式：

1. 在线路机运行一键脚本，选择「线路机部署」，输入落地机 SS 链接并选择入站协议。
2. 或在落地机执行 `sb`，选择「生成线路机脚本(出口为本机 SS)」，安全传输生成的脚本至线路机，再执行 `bash 文件名.sh`。

生成的线路机脚本包含落地机凭据，请勿上传至公开仓库或分享给无关人员。落地机 SS 入站应绑定直连，避免形成路由环路。

### 独立路由管理

入站和出站独立管理，支持多个入站共用一个落地机，并可在不改变原节点凭据的情况下切换单条线路。

```text
========== 路由管理 ==========
1) 查看绑定
2) 添加 SS 出站
3) 修改 SS 出站
4) 删除出站
5) 绑定/修改单个入站
6) 批量绑定入站
7) 解除绑定（恢复直连）
8) 新增线路机入站并绑定出站
9) 单条线路更换落地机 SS 链接
0) 返回
```

- 修改共享出站会影响使用该出站的所有入站；仅修改单条线路请使用第 9 项。
- 删除出站前需选择替代出站，不会自动删除关联入站。
- 保留自定义路由规则；优先匹配的自定义规则可能覆盖脚本设置的入站绑定。
- 禁止删除直连出站；其他自定义配置仍引用待删除出站时，脚本拒绝删除。

### sb 管理面板

执行 `sb` 进入中文交互菜单。端口修改选项按照已部署的入站动态生成，编号随协议数量变化。

| 功能 | 说明 |
| --- | --- |
| 查看协议链接 | 输出分享链接或客户端参数 |
| 查看配置文件路径 | 显示当前配置位置 |
| 编辑配置文件 | 编辑临时副本，校验后应用 |
| 重置端口 | 按唯一入站标签修改对应端口 |
| 服务管理 | 启动、停止、重启、查看状态 |
| 更新 sing-box | 下载最新稳定内核，校验并尝试保留配置 |
| 路由管理 | 入站绑定、出站增删改、批量操作 |
| 生成线路机脚本 | 使用本机 SS 入站作为落地机 |
| 卸载 sing-box | 移除脚本管理的内核、服务及面板，保留配置和备份 |

## 旧版迁移与重新安装

运行安装脚本时会检测现有配置：

| 检测结果 | 处理方式 |
| --- | --- |
| 已部署 V2.0，配置、元数据及内核均存在 | 进入管理面板 |
| 已卸载但保留 V2.0 配置 | 询问是否保留节点信息恢复安装 |
| 存在旧版配置 | 询问是否保留原节点信息迁移 |
| 无现有配置 | 进入新部署 |
| 存在服务但缺少预期配置 | 拒绝自动覆盖，需人工检查 |

V2.0.1 在恢复或迁移提示中：

- 输入 `Y`：尝试保留原有端口、凭据、Reality 密钥、证书及路由。
- 输入 `N` 或直接回车：进入全新部署，不自动沿用原节点信息。
- 在全新部署模式选择 `0`：取消安装，不覆盖原配置。

配置替换前进行 sing-box 内核校验并备份；常规安装或服务启动失败时尝试恢复旧配置、内核及服务。旧格式 DNS、自定义服务文件及部分不支持的旧字段可能需要人工处理，请在迁移前额外备份配置和证书。

> 强制终止（SIGKILL / OOM）、断电等情况下无法保证自动回滚。已安装 V2.0 时重新执行安装脚本会进入管理面板；`sb` 的更新功能主要针对内核。

## 文件目录

| 路径 | 用途 |
| --- | --- |
| `/etc/sing-box/config.json` | sing-box 主配置 |
| `/etc/sing-box/.singbox-sh-v2.json` | 节点元数据 |
| `/etc/sing-box/certs-v2/` | 新生成的自签证书 |
| `/etc/sing-box/backups-v2/` | 配置、部署及卸载备份 |
| `/etc/sing-box/relay-install-*.sh` | 生成的线路机脚本 |
| `/usr/local/lib/singbox-sh/sing-box` | 脚本管理的独立内核 |
| `/usr/local/bin/sb` | 管理面板 |
| `/etc/systemd/system/sing-box.service` | Systemd 服务 |
| `/etc/init.d/sing-box` | Alpine OpenRC 服务 |

## 常用命令

### Debian / Ubuntu / RPM 系统

```bash
systemctl status sing-box
systemctl restart sing-box
journalctl -u sing-box -n 50 --no-pager
```

### Alpine

```bash
rc-service sing-box status
rc-service sing-box restart
tail -n 50 /var/log/sing-box.err
```

### 配置检查

```bash
/usr/local/lib/singbox-sh/sing-box check -c /etc/sing-box/config.json
/usr/local/lib/singbox-sh/sing-box version
```

## 常见问题

### Alpine 或低内存 VPS 安装时出现 Killed

V2.0.1 下载、解压内核时使用 Python 临时目录。如果 `/tmp` 位于 tmpfs，压缩包及解压后的内核可能占用大量内存。容器内 `free` 的显示值也不一定代表实际 Cgroup 限额。

先检查：

```bash
df -T /tmp /var/tmp /usr/local
df -h /var/tmp
cat /sys/fs/cgroup/memory.max 2>/dev/null
cat /sys/fs/cgroup/memory.current 2>/dev/null
cat /sys/fs/cgroup/memory.events 2>/dev/null
cat /sys/fs/cgroup/memory.swap.current 2>/dev/null
```

确认 `/var/tmp` 位于有足够剩余空间的磁盘文件系统，而非 tmpfs 后，可尝试将临时目录改至磁盘：

```bash
mkdir -p /var/tmp
export TMPDIR=/var/tmp
bash -c "$(curl -fsSL https://raw.githubusercontent.com/ErrorCode36459/singbox-sh/main/install-singbox-sh.sh)"
unset TMPDIR
```

这是 V2.0.1 可使用的临时解决方法，不代表保证 128 MiB VPS 安装成功。若仍失败，请检查 OOM 计数及残留临时目录，不要盲目删除整个 `/tmp` 或旧配置；必要时增加 VPS 内存。

### 配置校验或服务启动失败

查看对应系统的服务日志及脚本输出，确认端口、证书和配置是否有效。记录脚本提示的备份位置。安装被强制中断后，请先检查内核、配置及服务文件状态，不要直接覆盖原节点信息。

### 节点连接失败

检查服务器 IP / DDNS、监听端口、TCP / UDP 放行情况、Reality SNI、证书信任以及客户端协议版本。线路机还需确认落地机 SS 出站可达且密码和加密方式正确。

## 离线自测

下载脚本后可运行：

```bash
bash -n install-singbox-sh.sh
bash install-singbox-sh.sh --self-test
```

V2.0.1 审核版本记录 18 项离线自测通过，涵盖协议配置结构、迁移、路由绑定、端口检测、SS 链接解析、Y/N 安装流程及模拟回滚。这些测试不等同于真实内核配置和 VPS 连接测试。

## 更新记录

### V2.0.1

- 修复拒绝保留 V2.0 节点信息时直接退出的问题。
- 同步修复旧版迁移的 N 分支，允许进入全新部署。
- 完善 Y/N 输入检查、取消安装及遗留服务识别逻辑。
- 保留配置校验、备份和异常回滚机制。

### V2.0

- 保留 SS、HY2、TUIC、VLESS Reality，新增 AnyTLS、Snell、NaiveProxy、Trojan。
- 自动获取官方稳定内核、发行文件 SHA256 校验及新版 DNS / 路由适配。
- 支持共享出站、单线路切换、批量绑定及全部已集成协议作为线路机入站。
- 支持自签证书或用户提供证书、端口检测、配置预校验和旧版迁移。
- 保留单文件部署及中文动态管理菜单，增加 Python 3 标准库依赖。

## 相关链接

- [sing-box 官方项目](https://github.com/SagerNet/sing-box)
- [sing-box 官方文档](https://sing-box.sagernet.org/)
- [sing-box 配置迁移文档](https://sing-box.sagernet.org/migration/)
- [提交问题 / 功能建议](https://github.com/ErrorCode36459/singbox-sh/issues)

请遵守当地法律法规及服务商的使用条款。请勿公开节点密码、UUID、私钥或含敏感信息的配置及日志。
