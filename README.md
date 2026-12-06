# cloady-linux-in-docker

轻量 **Linux-in-Docker**：一个容器 = 一台可远程访问的迷你 VPS。容器内预装 **OpenSSH**、**sing-box**、**Caddy**、**cloudflared**，通过 **Cloudflare Tunnel** 上配置的域名对外提供 SSH 登录和 sing-box 代理服务。代理协议与伪装方式与 [singbox-cf-node](../singbox-cf-node-111) 保持一致；所有服务参数在容器创建时通过环境变量注入。

## 架构

```
                Cloudflare 边缘（你在控制台配置的两条 Public Hostname 路由）
                        │
             cloudflared tunnel（容器内，仅出站连接）
                        │
        ┌───────────────┴─────────────────┐
        │ ssh://127.0.0.1:22              │ http://127.0.0.1:3000
        ▼                                 ▼
   sshd (OpenSSH)                  Caddy 伪装网关 :3000
                                     ├─ /           → 暖爪救助伪装站
                                     ├─ /<UUID>     → 订阅页（浏览器生成 vless 链接）
                                     └─ <WS_PATH>   → sing-box 127.0.0.1:10000 (VLESS+WS)
```

- 容器**不需要任何入站端口映射**：cloudflared 主动连向 Cloudflare 边缘，外部流量经隧道回流。
- `https://proxy.你的域名/` 是一个流浪狗救助站伪装页；`https://proxy.你的域名/<SINGBOX_UUID>` 是订阅页，打开即生成可复制的 `vless://` 导入链接；只有命中 `WS_PATH` 的 WebSocket 才是代理入口。
- sing-box 以 **VLESS + WebSocket** 监听 `127.0.0.1:10000`，与参考项目同款（`early_data_header_name: Sec-WebSocket-Protocol`、`tcp_fast_open`、direct 出站）。
- 任一子进程退出，容器整体退出并交由平台/Docker 重启（参考项目的守护语义）。

## 快速开始（Token 模式）

1. **Cloudflare 侧创建 Tunnel**：Zero Trust 控制台 → Networks → Tunnels → **Create a tunnel**（选 Cloudflared），复制 **Tunnel token**（`eyJ...` 一整串）。
2. **配置 Public Hostname 两条路由**（在该 Tunnel 的 Public Hostname 页面；无需预先建 DNS 记录，橙云自动生效）：

   | 子域名 | 服务类型 | URL |
   |---|---|---|
   | `ssh.你的域名` | SSH | `ssh://localhost:22` |
   | `proxy.你的域名` | HTTP | `http://localhost:3000` |

   > `localhost` 指容器自身。`PORT` 改过的话，HTTP 路由端口要跟着改。

3. **准备环境变量**：

   ```bash
   cp env.example .env
   # 编辑 .env，填入三个必填项：TUNNEL_TOKEN、SINGBOX_UUID、SSH_PASSWORD/SSH_PUBKEY（至少其一）
   ```

4. **启动**：

   ```bash
   docker compose up -d --build
   docker compose logs -f
   ```

5. **验证**：浏览器打开 `https://proxy.你的域名/` 应看到伪装站；打开 `https://proxy.你的域名/<SINGBOX_UUID>` 复制订阅链接；按「客户端连接」登录 SSH。

## 环境变量（完整清单）

### 必填（缺一启动即 FATAL）

| 变量 | 作用 | 如何设置 |
|---|---|---|
| `TUNNEL_TOKEN` | cloudflared 接入 Cloudflare Tunnel 的凭据；哪个域名转到哪个端口由控制台 Public Hostname 路由决定 | 控制台创建 Tunnel 后，在安装/详情页复制 token **整串**粘贴 |
| `SINGBOX_UUID` | VLESS 用户 UUID；写入 sing-box 配置与订阅页，客户端凭它连接 | 任意 UUID 生成方式：Linux `cat /proc/sys/kernel/random/uuid`、PowerShell `[guid]::NewGuid().ToString()`、uuidgenerator.net；生成后妥善保存 |
| `SSH_PASSWORD` 或 `SSH_PUBKEY` | SSH 登录凭据，**至少提供其一** | `SSH_PUBKEY`（推荐）：本机 `ssh-keygen -t ed25519`，把 `~/.ssh/id_ed25519.pub` **整行**粘贴；`SSH_PASSWORD`：设强口令，建议仅作备用 |

### 可选（有默认值，一般不用改）

| 变量 | 默认 | 作用 |
|---|---|---|
| `SSH_PORT` | `22` | 容器内 sshd 监听端口；控制台 SSH 路由的 URL 端口要与其一致 |
| `SSH_USER` | `root` | SSH 登录用户；填非 root 时容器自动创建该用户 |
| `SSH_SUDO` | `yes` | 非 root 用户是否获得免密 sudo |
| `PORT` | `3000` | Caddy 网关监听端口（伪装站 + 订阅页 + WS 分流）；控制台 proxy 路由的 URL 端口要与其一致 |
| `WS_PATH` | `/ray` | WebSocket 秘密路径；客户端节点 path 必须与此一致，泄露后可换成随机串重建 |

> 启动时强校验：`SINGBOX_UUID` 必须是合法 UUID、SSH 凭据至少一种、`TUNNEL_TOKEN` 非空，否则立即报错退出，避免“半可用”状态。

## 客户端连接

### SSH（经 Cloudflare 域名）

**方式一：本地起 access 隧道（推荐，稳定）**

```bash
cloudflared access tcp --hostname ssh.你的域名 --url 127.0.0.1:2222
ssh -p 2222 root@127.0.0.1
```

**方式二：一行 ProxyCommand**

```bash
ssh -o ProxyCommand="cloudflared access ssh --hostname ssh.你的域名" root@ssh.你的域名
```

**方式三：浏览器 SSH**——在 Zero Trust 给该域名套一个 Access 应用后，可用控制台的 Browser SSH 直接在浏览器里登录。

### sing-box（VLESS + WS）

最简单：浏览器打开 `https://proxy.你的域名/<SINGBOX_UUID>`，点 **Copy link**，在 v2rayN / v2rayNG / Shadowrocket / FlClash 里选「从剪贴板导入」。

手动填参：

| 字段 | 值 |
|---|---|
| 地址 | `proxy.你的域名` |
| 端口 | `443` |
| UUID | `SINGBOX_UUID` 的值 |
| 加密 | `none`（VLESS） |
| 传输 | `ws`，path = `WS_PATH` 的值（默认 `/ray`） |
| TLS | `tls`，SNI/Host = `proxy.你的域名` |

等价 `vless://` 链接模板（`/ray` 需 URL 编码为 `%2Fray`）：

```
vless://<SINGBOX_UUID>@proxy.你的域名:443?encryption=none&security=tls&sni=proxy.你的域名&type=ws&host=proxy.你的域名&path=%2Fray#cloady-linux
```

## 构建与本地验证

```bash
docker compose build                 # 构建镜像
docker compose up -d                 # 启动
docker compose ps                    # 健康状态（HEALTHCHECK：sshd/Caddy/sing-box 端口 + cloudflared 进程）
docker compose logs -f linux         # 观察启动日志
docker compose exec linux ssh -V     # 确认容器内 OpenSSH 版本
curl -s https://proxy.你的域名/       # 应返回伪装站 HTML
curl -s https://proxy.你的域名/<UUID> # 应返回订阅页（含 vless 链接）
# 调试时可临时直连 SSH（绕过隧道）：
#   在 docker-compose.yml 的 linux 服务下临时加 ports: ["2222:22"]
```

## 目录结构

```
cloady-linux-in-docker/
├── .github/workflows/docker-image.yml   # GitHub Actions：构建镜像推送 GHCR
├── .gitignore                            # 忽略 .env
├── Caddyfile                             # Caddy 伪装网关配置（{$PORT}/{$WS_PATH}/{$UUID} 占位符）
├── Dockerfile                            # Alpine 多阶段构建（openssh + sing-box + cloudflared + caddy）
├── docker-compose.yml                    # 本地编排（变量注入 + ssh host key 持久化卷）
├── entrypoint.sh                         # 校验变量、建用户/密钥、渲染配置与订阅页
├── env.example                           # 环境变量样例（复制为 .env 使用）
├── healthcheck.sh                        # Docker HEALTHCHECK 探针
├── site/
│   └── index.html                        # 暖爪救助伪装站页面
├── sub-template.html                     # 订阅页模板（__UUID__/__WS_PATH__ 占位符）
├── supervisor.sh                         # POSIX sh 四进程守护（/proc 轮询判活）
├── templates/
│   └── sshd_config.template              # sshd 配置模板（sed 渲染）
└── README.md
```

## 故障排查

| 现象 | 排查 |
|---|---|
| 容器启动即退出，日志有 `FATAL:` | 环境变量校验失败：检查 `TUNNEL_TOKEN`、`SINGBOX_UUID` 格式、SSH 凭据是否齐全 |
| cloudflared 报 `Invalid tunnel token` | token 复制不完整（首尾空格/换行已自动清理）或 token 与 tunnel 不匹配 |
| 域名打不开 / 530 或 1033 错误 | Tunnel 未连接：看 `docker compose logs linux` 中 cloudflared 段；确认 Public Hostname 两条路由已保存、端口与 `SSH_PORT`/`PORT` 一致 |
| `proxy.域名` 打不开但容器健康 | 检查 proxy 路由的 Service 是否为 `http://localhost:3000`；容器内 `curl -s 127.0.0.1:3000/` 应返回伪装站 |
| SSH 认证失败 | 密码模式确认 `SSH_PASSWORD` 已注入；公钥模式确认 `SSH_PUBKEY` 是完整一行 `ssh-ed25519 AAAA... comment` |
| vless 客户端 404/握手失败 | path 是否与 `WS_PATH` 一致、SNI/Host 是否为 proxy 域名、UUID 是否匹配 |
| SSH 主机指纹变化 | host keys 持久化在 `ssh-keys` 卷里；若删卷重建，客户端需清除旧 known_hosts 条目 |

## 安全与使用边界

- Token、密码、私钥只存在于运行时环境变量 / 容器内受保护文件（cloudflared token 位于 `/run/cloudflared-token`，权限 600），不写入镜像层；`.env` 已被 `.gitignore` 排除。
- SSH 端口没有公网映射，外部只能经 Cloudflare Tunnel 到达；sshd 仍按最小化配置（禁空密码、限登录用户、关 X11 转发）。
- 伪装面：`proxy.域名/` 返回正常静态站点，Caddy 已去除 `Server` 头；订阅页路径含 UUID 且带 `noindex`，建议不要把完整订阅链接发给不可信的人。
- 在 Cloady 等免费容器平台部署时注意平台条款：此类常驻代理/隧道服务可能超出免费工作区允许范围，存在被限流、休眠或封禁的风险；请仅用于自有基础设施的远程访问与合规网络需求。
