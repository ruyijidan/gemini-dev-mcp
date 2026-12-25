# gemini-dev-mcp

将 `gemini.google.com` 与原生 macOS `Gemini.app`（以及支持远程 MCP 的 ChatGPT、claude.ai 与本地 CLI 客户端）安全连接到远程 Linux/macOS 开发机的自托管 MCP 服务（StreamableHTTP + OAuth 2.1 + 工作站扩展工具 + 运行时安全门禁），并附带终端 CLI **`gdev`** 与 macOS 原生辅助功能驱动 **`gdev-ax`**，让你在终端或飞书里零额外 token 直接使用 Gemini Pro/Ultra 会员额度。

> 本项目基于开源项目 [iazrael/airlock-mcp](https://github.com/iazrael/airlock-mcp) 二次开发与增强，保留其 OAuth 2.1、隐蔽路径前缀、部署者验证、流式脱敏与审计日志底座，新增可选 `shell_exec`、`read_image`、`ego_browser`、自定义显示名（`MCP_SERVER_NAME`）、Tailscale Funnel 零域名 HTTPS 部署方案以及终端交互工具 `gdev`，内置 77 条 Vitest 自动化测试。

## 核心能力（19 个工具）

### 1. 默认安全工具（16 个）

| 分组 | 工具 | 权限标注 | 说明 |
| :--- | :--- | :--- | :--- |
| 项目发现 | `list_projects` | 只读 (`RO`) | 列出挂载的命名工作区及可选 Git worktree |
| 文件浏览与搜索 | `list_dir`、`read_files`、`search_text` | 只读 (`RO`) | 按 cwd 浏览、单/批量读行范围、遵循 `.gitignore` 的安全检索 |
| 文件编辑与删除 | `edit_files`、`create_file`、`delete_file` | 可逆写 / 破坏性 | 精确替换、`dry_run` 预览、先备份再写入/删除、支持 SHA-256 校验 |
| 受控 Git | `git_read`、`git_write`、`git_push` | 只读 / 破坏性 | 状态/日志查询、受控 add/commit/worktree/安全删分支、白名单前缀推送 |
| 检查与净室任务 | `project_check`、`job_start`、`job_status`、`job_log`、`job_list`、`job_stop` | 只读 / 破坏性 | 无 shell 受控执行、异步任务追踪、日志正则搜索与进程组清理 |

### 2. 可选工作站扩展（3 个，默认关闭，通过 `.env` 按需开启）

| 工具 | 环境变量开关 | 权限标注 | 说明 |
| :--- | :--- | :--- | :--- |
| **`shell_exec`** | `ENABLE_SHELL_EXEC=1` | 破坏性 | 通过 `/bin/bash -lc` 在开发机执行命令（支持管道、编译链、容器、已配免密 SSH 等），复用 `JobManager` 异步日志与终止能力，输出经 `StreamRedactor` 自动脱敏，内置灾难命令与受保护路径（`SHELL_BLOCKED_PATHS`）拦截 |
| **`read_image`** | `ENABLE_READ_IMAGE=1` | 只读 (`RO`) | 校验扩展名与文件魔数（PNG/JPEG/WebP/GIF，≤ 10 MiB），以 MCP 原生 `ImageContent` 返回图片供多模态模型直接看图；支持工作区相对路径或 `ALLOWED_ABS_IMAGE_DIRS` 目录 |
| **`ego_browser`** | `ENABLE_EGO_BROWSER=1` | 破坏性 | 封装本机或远程桥接的 `ego-browser` / `ego-browser-file`（`shell: false`、路径与文件名白名单校验），复用已登录浏览器会话读写云文档/网页并中转截图 |

## 安全门禁机制

- **隐蔽前缀 + OAuth 2.1**：所有端点挂在 `32+` 位随机前缀 `/<MCP_PATH_SECRET>/` 下，裸路径统一返回空 body `404`；实现 PKCE S256、动态客户端注册与 120 秒 `refresh_token` 重放宽限窗。
- **严格部署者准入（强烈建议）**：开启 `REQUIRE_DEPLOYER_AUTH=1`（尤其在开启 `ENABLE_SHELL_EXEC=1` 时），任何 OAuth 授权都必须输入服务器本机 CLI 签发的一次性批准码（`npm run airlock -- approve-code`）或 TOTP 验证码；支持随时免重启撤销任意授权（`grants revoke`）。
- **路径与日志防护**：双重路径防逃逸（词法 + `realpathSync.native`）、禁读 `.env`/`.ssh`/`*.pem`/`*.key`、任务日志与配置流式打码（`[已打码]`）、全量 JSONL 审计日志（`data/audit.log`）。

## 快速开始

### 1. 安装与构建（需要 Node.js >= 20）

```bash
git clone https://github.com/ruyijidan/gemini-dev-mcp.git
cd gemini-dev-mcp
npm install
npm test && npm run build
```

### 2. 配置公网 HTTPS 入口（二选一）

- **方案 A：Tailscale Funnel（推荐，免费且免买域名）**
  ```bash
  tailscale up --accept-dns=false --accept-routes=false --hostname=devbox
  tailscale funnel --bg 8789
  ```
  自动获得固定域名 `https://devbox.<your-tailnet>.ts.net` 与 Let's Encrypt 证书。
- **方案 B：Cloudflare Named Tunnel**
  参考 [cloudflared/config.example.yml](cloudflared/config.example.yml) 将自有域名反代至 `http://127.0.0.1:8789`。

### 3. 配置 `.env`

```bash
cp .env.example .env && chmod 600 .env
openssl rand -hex 20   # 生成 MCP_PATH_SECRET
```

核心配置项（完整说明见 [.env.example](.env.example)）：

```env
WORKSPACE_ROOT=/absolute/path/to/main-project
WORKSPACE_ROOTS=proj2=/absolute/path/to/proj2,tmp=/tmp/work
PUBLIC_BASE_URL=https://devbox.<your-tailnet>.ts.net
HOST=127.0.0.1
PORT=8789
MCP_PATH_SECRET=<your-32+-char-secret>
MCP_SERVER_NAME=DevBox          # 自定义在 Gemini 中显示的 @ 名称（默认 Airlock）
REQUIRE_DEPLOYER_AUTH=1

# 按需开启工作站扩展
ENABLE_SHELL_EXEC=1
ENABLE_READ_IMAGE=1
ENABLE_EGO_BROWSER=0
ALLOWED_ABS_IMAGE_DIRS=/tmp
SHELL_BLOCKED_PATHS=/path/to/gemini-dev-mcp/.env
```

### 4. 启动服务并接入 `gemini.google.com`

```bash
# systemd 或 PM2 常驻运行
npm run pm2:start && pm2 save
# 生成各客户端接入链接（切勿将含路径密钥的链接发到公开渠道）
npm run makelink
```

打开 `https://gemini.google.com/apps` → **自定义（创建自定义应用）** → 填入 `https://<domain>/<MCP_PATH_SECRET>/mcp` → 按引导完成 OAuth 授权（在服务器执行 `npm run airlock -- approve-code` 获取一次性验证码）→ 即可在对话中输入 `@DevBox`（从下拉列表点选）直接操作服务器。

> **提示**：在原生 `Gemini.app` 或人工打开的浏览器页面中，`自动`、`Neon`、`Carbon`（含低/中/高思考等级）均可正常调用自定义 MCP；首轮挂载 `@DevBox` 后，同对话后续追问无需重复输入 `@`。若走 `ego-browser` CDP 自动化，`Neon + MCP` 可能触发风控拦截，推荐直接使用下方的原生 `Gemini.app`（`gdev-ax`）后端。

## 终端交互 CLI（`gdev`）与原生 `Gemini.app` 驱动（`gdev-ax`）

仓库内置 [`bin/gdev.mjs`](bin/gdev.mjs) 与纯本地 macOS 辅助功能驱动 [`bin/gdev-ax.swift`](bin/gdev-ax.swift)，支持 **双后端自动切换（`--backend auto | app | ego`）**：

- **原生 `Gemini.app` 后端（默认优先，推荐）**：通过 macOS `AXUIElement` 后台静默操作 `/Applications/Gemini.app`——**不启动浏览器、不抢焦点、无 CDP 风控（`Neon 高` / `Carbon 高` + MCP 直通）、零额外大模型 token 消耗**，并直接提取完整未截断原始 Markdown 回复；支持编译为 `GdevAX.app` LaunchAgent（仅监听用户私有 `0600` Unix Socket `~/.cache/gdev/ax.sock`）供远程 Linux 服务器和飞书安全调用。
- **`ego-browser` 后端（自动回退 / `--backend ego`）**：当本机无原生 `Gemini.app` 权限或显式接管 `https://gemini.google.com/...` 网页链接时自动启用。

```bash
# 1. 安装 gdev（Linux / macOS）
ln -sf "$(pwd)/bin/gdev.mjs" /usr/local/bin/gdev

# 2. macOS 可选编译原生 Gemini.app 驱动（推荐，需在「系统设置 → 隐私与安全性 → 辅助功能」授权终端或 GdevAX.app）
swiftc -O bin/gdev-ax.swift -o ~/.local/bin/gdev-ax && chmod 755 ~/.local/bin/gdev-ax

# 3. 像 codex / agy 一样使用 gdev（默认 mode=keep 原样保留对话思考模式，不会改回「自动」）
gdev                                        # 进入交互式 REPL（自动接管原生 Gemini.app 当前会话）
gdev sessions                               # 实时列出原生 Gemini.app 侧边栏所有对话（同 gdev resume --list）
gdev resume                                 # 恢复当前/最近对话并进入交互模式
gdev resume 1                               # 按侧边栏编号切换对话（或传标题关键词：gdev resume "工作区检查"）
gdev -n --model carbon --thinking high -y "检查当前工作区 git 状态与 GPU 占用"
gdev -n --model neon --thinking high -y "用 DevBox 的 list_projects 列出所有项目"

# 交互模式内建命令：
#   /sessions                 实时查看会话列表
#   /resume [编号|标题|链接]   切换/恢复指定对话（同 /open）
#   /new                      新开一条对话
#   /model carbon high        切换模型与思考等级（auto / helium / neon / carbon + low/medium/high / keep）
#   /backend app | ego        在原生 Gemini.app 与 ego-browser 间实时切换
#   /server <名称|off>         开关 MCP 服务名提示
#   /yolo                     开关工具调用自动确认
#   /url                      查看当前对话状态/链接
#   /quit                     退出交互模式
```

完整配置（含 **`GdevAX.app` LaunchAgent 打包、SSH 受限白名单转发与飞书接入**）见 **[原生 macOS `Gemini.app` 无浏览器驱动手册](docs/GDEV_NATIVE_APP.md)**。

## 日常管理命令

```bash
npm run airlock -- grants list          # 查看已授权客户端与有效期
npm run airlock -- grants revoke <id>   # 立即撤销授权并断开活跃会话
npm run airlock -- clients list         # 查看已注册客户端
npm run airlock -- approve-code         # 签发一次性部署者批准码
npm run airlock -- audit                # 查看最近审计记录
```

## 更多文档

- **[原生 macOS `Gemini.app` 无浏览器驱动（`gdev-ax` / `GdevAX.app`）与 `gdev` 手册](docs/GDEV_NATIVE_APP.md)**
- **[服务器部署、多账号接入与运维手册](docs/SERVER_USAGE.md)**
- **[系统架构、OAuth 2.1 与安全机制详解](docs/README.md)**
- **[Clash Verge / mihomo 自动测速切节点守护脚本](extras/clash-watchdog/README.md)**（macOS / Linux 防节点断连与高频跳 IP 配套工具）
