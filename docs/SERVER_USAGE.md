# 服务器部署与使用指南（`gemini-dev-mcp`）

本文说明如何在 Linux 开发服务器上部署、运维 `gemini-dev-mcp`，并通过 **Tailscale Funnel**（零域名免费固定 HTTPS）或 **Cloudflare Tunnel** 接入 `gemini.google.com`（同样适用于支持远程 MCP 的 ChatGPT / claude.ai 及本地 CLI 客户端），以及如何在终端里使用内置 **`gdev`** CLI 像 CLI Agent 一样交互。

---

## 1. 整体架构

```text
终端 gdev CLI / 飞书 ──(优先原生 Gemini.app AX，回退 ego-browser)──▶ Gemini.app / gemini.google.com
                                                       │  HTTPS + OAuth 2.1 (PKCE + 隐蔽随机路径前缀)
                                                       ▼
                                       Tailscale Funnel (https://<host>.<tailnet>.ts.net) 或 Cloudflare Tunnel
                                                       │  HTTP 127.0.0.1:<PORT>
                                                       ▼
                                       gemini-dev-mcp (systemd / PM2 常驻服务)
                                         ├─ 文件与搜索: list_projects / list_dir / read_files / search_text / edit_files / create_file / delete_file
                                         ├─ 受控 Git & 检查: git_read / git_write / git_push / project_check
                                         ├─ 异步任务: job_start / job_status / job_log / job_list / job_stop
                                         └─ 可选工作站扩展: shell_exec / read_image / ego_browser
```

- **服务定位**：`gemini-dev-mcp` 是运行在开发机/服务器上的 **MCP 服务端**，由云端网页版 AI 通过公网 HTTPS 回调触发；所有请求均落在 `data/audit.log` 审计日志中。
- **安全边界**：裸路径一律返回 `404`；启用 `REQUIRE_DEPLOYER_AUTH=1` 后，任何 OAuth 授权都必须由服务器本机签发一次性批准码（`approve-code`）或 TOTP 验证码；输出经 `StreamRedactor` 自动脱敏。

---

## 2. Linux 服务器从零部署步骤

### 2.1 环境准备与构建

要求 Node.js `>= 20`、Git。

```bash
git clone https://github.com/ruyijidan/gemini-dev-mcp.git /opt/gemini-dev-mcp
cd /opt/gemini-dev-mcp
npm install
npm test && npm run build
```

### 2.2 配置公网 HTTPS 入口（推荐：Tailscale Funnel，免买域名）

在共享或生产开发机上务必加上 `--accept-dns=false --accept-routes=false`，避免 Tailscale 改动服务器原有的 `/etc/resolv.conf` 或路由表：

```bash
# 1. 安装并启动 tailscaled
curl -fsSL https://tailscale.com/install.sh | sh
systemctl enable --now tailscaled

# 2. 登录授权（按终端输出的链接在浏览器确认）
tailscale up --accept-dns=false --accept-routes=false --hostname=devbox

# 3. 开启 Funnel（首次开启会提示访问 Tailscale 控制台一键启用 Funnel）
tailscale funnel --bg 8789
tailscale funnel status
```

完成后会得到固定公网地址：`https://devbox.<your-tailnet>.ts.net/`，自动签发并续期 Let's Encrypt TLS 证书。

> 如果已有托管在 Cloudflare 的域名，也可以继续按根目录 [README.md](../README.md) 使用 `cloudflared` Named Tunnel。

### 2.3 编写 `.env` 配置

```bash
cd /opt/gemini-dev-mcp
cp .env.example .env
chmod 600 .env
```

按需填入（示例）：

```env
# 必填：主工作区与额外工作区（避免父子目录嵌套）
WORKSPACE_ROOT=/path/to/main-repo
WORKSPACE_ROOTS=repo2=/path/to/repo2,tmp=/tmp/work

# 必填：公网 HTTPS 基址与监听端口（端口避免与现有服务冲突）
PUBLIC_BASE_URL=https://devbox.<your-tailnet>.ts.net
HOST=127.0.0.1
PORT=8789

# 必填：32+ 位随机路径前缀（用 openssl rand -hex 20 生成，切勿泄露）
MCP_PATH_SECRET=<your-random-secret>

# 强烈建议：开启 shell_exec 时强制部署者本机确认（approve-code / TOTP）
REQUIRE_DEPLOYER_AUTH=1

# 可选：自定义 Gemini 里显示的应用名称（如 @DevBox，默认 Airlock）
MCP_SERVER_NAME=DevBox

# 可选工作站扩展（默认均关闭，按需开启）
ENABLE_SHELL_EXEC=1
ENABLE_READ_IMAGE=1
ENABLE_EGO_BROWSER=0

# 扩展安全参数
ALLOWED_ABS_IMAGE_DIRS=/tmp
SHELL_EXTRA_PATH=
SHELL_BLOCKED_PATHS=/opt/gemini-dev-mcp/.env
# EGO_BROWSER_BIN=/usr/local/bin/ego-browser
# EGO_BROWSER_FILE_BIN=/usr/local/bin/ego-browser-file
# EGO_LOCAL_STAGE_DIRS=/tmp
```

### 2.4 配置 systemd 常驻（或 PM2）

创建 `/etc/systemd/system/gemini-dev-mcp.service`：

```ini
[Unit]
Description=gemini-dev-mcp Remote MCP Bridge
After=network-online.target tailscaled.service
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=/opt/gemini-dev-mcp
ExecStart=/usr/bin/node /opt/gemini-dev-mcp/dist/index.js
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
```

启动并验证：

```bash
systemctl daemon-reload
systemctl enable --now gemini-dev-mcp.service
systemctl is-active gemini-dev-mcp.service
```

也可用内置 PM2 脚本托管：`npm run pm2:start && pm2 save`。

---

## 3. 接入 `gemini.google.com` 与多账号复用

1. 在服务器上生成接入链接：
   ```bash
   cd /opt/gemini-dev-mcp && npm run makelink
   ```
   复制输出的公网 MCP 地址：`https://<domain>/<MCP_PATH_SECRET>/mcp`。
2. 打开 `https://gemini.google.com/apps`（多 Google 账号可分别访问 `/u/0/apps`、`/u/1/apps`，同一服务端支持多账号同时授权）：
   - 点击 **创建自定义应用（自定义）** → 填入 MCP 网址 → **下一个**；
   - 勾选风险确认 → **关联** → Google 账号关联页点 **同意并继续**；
   - 跳转到本服务的 `Authorize` 页面：勾选 **记住此连接**（最长 90 天后台续期），并在服务器终端运行：
     ```bash
     npm run airlock -- approve-code
     ```
     将生成的一次性批准码（`XXXXX-XXXXX`）填入页面点击 **Approve**；
   - 返回 Gemini 看到同步出的工具列表后点 **关联** 保存即可。
3. **优化使用体验**：在 Gemini `自定义 → 关联应用 → 自定义应用 → <你的名称>` 中，可将只读类工具（`list_projects`、`list_dir`、`read_files`、`search_text`、`git_read`、`job_status`、`job_log`、`job_list`、`read_image`）设为 **始终允许**，减少重复弹窗。

---

## 4. 使用方式（网页端 & 终端 CLI `gdev`）

### 4.1 在网页端对话中直接用

- 输入 **`@<你的名称>`** 时，务必从弹出的菜单中**点选应用胶囊**，并在同一条消息中写明任务（仅发纯文本 `@名称` 不会触发工具）。
- **模型与思考等级**：`自动` 与 `Neon` 等模式均支持自定义 MCP 调用；若某账号下特定模型档位临时触发限流返回「我只是一个语言模型」兜底文案，可切换至 `自动` 或另一 Google 账号槽位继续。
- 常用用法：
  - **浏览与改代码**：`@DevBox 列出当前项目，检查主分支状态并分析 src/app.ts`
  - **执行命令与跨机操作**：`@DevBox 用 shell_exec 跑测试，耗时久的话转后台并返回 job_id`
  - **查看渲染图/截图**：`@DevBox 用 read_image 查看 /tmp/result.png`
  - **操作已登录网页（开启 `ego_browser` 时）**：`@DevBox 先调 ego_browser(action="skill") 读指南，再打开目标文档提取正文`

### 4.2 在终端中用 `gdev`（支持原生 `Gemini.app` 与 `ego-browser` 双后端）

`gdev` 默认 `--backend auto`：**优先调用原生 macOS `Gemini.app` 辅助功能驱动（`gdev-ax`，零浏览器、零 CDP 风控、零额外 token）**，不可用时自动回退到 `ego-browser`；默认 `GDEV_MODE=keep` 保留当前对话已选的模型与思考等级，不会覆盖回「自动」。

```bash
# 服务器本机安装（自动读取仓库 .env 中的 MCP_SERVER_NAME）
ln -sf /opt/gemini-dev-mcp/bin/gdev.mjs /usr/local/bin/gdev

# 独立终端机器安装（如个人 Mac）
install -m 755 bin/gdev.mjs ~/.local/bin/gdev
swiftc -O bin/gdev-ax.swift -o ~/.local/bin/gdev-ax && chmod 755 ~/.local/bin/gdev-ax
mkdir -p ~/.config/gdev
cat > ~/.config/gdev/config.env <<'EOF'
GDEV_BACKEND=auto
GDEV_SERVER=DevBox
GDEV_MODE=keep
GDEV_YOLO=1
EOF
chmod 600 ~/.config/gdev/config.env
```

常用命令：

```bash
gdev                                        # 交互式多轮会话（接管当前原生 Gemini.app 对话）
gdev sessions                               # 实时列出 Gemini.app 侧边栏所有会话
gdev resume 1                               # 按编号或标题切换会话并进入交互模式（同 codex/agy resume）
gdev -n --model carbon --thinking high -y "检查当前工作区项目和 git 分支状态"
gdev -n --model neon --thinking high -y "对刚才的改动做深度评审"
gdev --backend ego --open <web-url>         # 显式通过 ego-browser 接管指定网页对话
```

> 远程 Linux 服务器经 SSH 复用 Mac 原生 `Gemini.app`（`GdevAX.app` LaunchAgent + `0600` Unix Socket）的完整搭建步骤见 **[docs/GDEV_NATIVE_APP.md](GDEV_NATIVE_APP.md)**。

---

## 5. 服务器日常运维与安全管理

```bash
# 服务状态与日志
systemctl status gemini-dev-mcp.service --no-pager
systemctl restart gemini-dev-mcp.service
journalctl -u gemini-dev-mcp.service -n 50 --no-pager

# Funnel 隧道状态与开关
tailscale funnel status
# 临时关闭公网入口：tailscale funnel --https=443 off
# 重新打开公网入口：tailscale funnel --bg 8789

# 实时审计日志（JSONL，含 client / grantId / method / tool / project）
tail -f /opt/gemini-dev-mcp/data/audit.log

# 授权管理（免重启生效）
npm run airlock -- grants list            # 查看全部活跃授权与到期时间
npm run airlock -- grants revoke <id>     # 立即吊销授权并关闭活跃会话
npm run airlock -- clients list           # 查看已注册 OAuth 客户端
npm run airlock -- approve-code           # 签发一次性部署者批准码
npm run makelink                          # 输出公网/本机接入链接及各 CLI 接入命令
```

### 接入本地 CLI（Claude Code / Codex CLI / Cursor / VS Code）

同一台机器上的本地客户端直接连接 `npm run makelink` 输出的 **`http://127.0.0.1:<PORT>/<MCP_PATH_SECRET>/mcp`**，无需绕行公网隧道。

---

## 6. 常见问题

| 现象 | 原因与处理 |
| --- | --- |
| 发 `@DevBox` 后 Gemini 回复「我只是一个语言模型」或当纯文本回复 | 1）若通过 `ego-browser` CDP 自动化调用，Google 会在 `Neon + MCP` 上触发风控秒拒，建议改用原生 `Gemini.app` 后端（`gdev-ax`）或 `Auto`/`Carbon` 模式；2）检查出口 IP 是否误走了不支持 Gemini 的地区（如香港透明代理）；3）首轮点选 `@DevBox` 胶囊后，同对话后续追问无需重复加 `@`。 |
| 端口冲突启动失败 | 修改 `.env` 中 `PORT`（如 `8789`），同步更新 `tailscale funnel --bg <PORT>` 并重启服务。 |
| 改了 `MCP_SERVER_NAME` 但 Gemini 名称未变 | Gemini 会在绑定时缓存标识名；在 Gemini 详情页移除旧连接后用同一链接重新关联即可刷新名称，并顺手 `grants revoke` 清理旧授权。 |
| 长期未用提示授权失效 | 后台续期规则为连续闲置 30 天或最长 90 天到期；重新走一次 OAuth 授权并用 `approve-code` 确认即可。 |
| 多用户目录报 `GIT_FAILED`（`dubious ownership`） | 若工作区目录属主与运行服务用户不同，可执行 `git config --global --add safe.directory '*'` 或添加对应路径。 |
