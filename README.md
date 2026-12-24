# gemini-dev-mcp

将 `gemini.google.com`（以及支持远程 MCP 的 ChatGPT、claude.ai 与本地 CLI 客户端）安全连接到远程 Linux/macOS 开发机的自托管 MCP 服务（StreamableHTTP + OAuth 2.1 + 工作站扩展工具 + 运行时安全门禁），并附带终端 CLI 工具 **`gdev`**，让你在服务器或本机终端里像 CLI Agent 一样直接使用网页版 Gemini 会员额度。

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

> **提示**：在 `gemini.google.com` 中 `自动`、`Neon` 等模式均可正常调用自定义 MCP；若某一账号下特定档位临时触发限流或返回兜底拒答，可用 `/model auto` 或切换账号槽位（`/u0` / `/u1`）继续。

## 终端交互 CLI（`gdev`）

仓库内置了 [`bin/gdev.mjs`](bin/gdev.mjs)，配合已登录 `gemini.google.com` 的 `ego-browser`（本机或经 SSH 桥接），可在终端里以 **交互式 REPL** 或 **单次命令** 直接调用网页版 Gemini + `@<MCP_SERVER_NAME>`：

```bash
# 安装到 PATH（或直接执行 npm link）
ln -sf "$(pwd)/bin/gdev.mjs" /usr/local/bin/gdev

# 若在另一台终端机器独立安装，可写入 ~/.config/gdev/config.env：
# GDEV_SERVER=DevBox
# GDEV_ACCOUNT=1

# 1. 启动交互式 REPL（默认复用当前账号最近一条会话，支持 /model、/new、/u0、/u1、/server、/yolo、/url、/quit）
gdev

# 交互模式内支持直接用 /model 切换模型与思考等级：
#   /model auto               自动模式（调用 @MCP 工具必需）
#   /model carbon high        切到 Carbon + 高思考等级（低: low / 中: medium / 高: high）
#   /model neon medium        切到 Neon + 中思考等级
#   /model high               仅改思考等级

# 2. 单次命令行执行（支持 --model 与 --thinking；-y 自动放行工具确认）
gdev -y "列出当前工作区项目，并检查 GPU 与磁盘使用情况"
gdev --no-mention --model Carbon --thinking high "结合上文代码做深度架构评审"

# 3. 接着继续多轮追问（默认复用同一会话；纯文本追问可加 --no-mention）
gdev -y "针对刚才的输出给出排查建议"

# 4. 强制新开一条独立对话（-n / --new）或切换不同 Google 账号槽位（如 /u/0/ 与 /u/1/）
gdev -n --u0 -y "用账号 0 检查主分支最新提交"

# 5. 关闭后台浏览器任务空间
gdev --close
```

`gdev` 会按账号槽位分别记住最近一次会话 URL（默认复用，不会刷屏侧边栏历史记录），自动处理 `@<server>` 胶囊选中、自动切回支持 MCP 的「自动 / Auto」模式，并兼容 `允许一次 / 始终允许 / 不允许` 与 `允许 / 拒绝` 两种工具确认卡片。

## 日常管理命令

```bash
npm run airlock -- grants list          # 查看已授权客户端与有效期
npm run airlock -- grants revoke <id>   # 立即撤销授权并断开活跃会话
npm run airlock -- clients list         # 查看已注册客户端
npm run airlock -- approve-code         # 签发一次性部署者批准码
npm run airlock -- audit                # 查看最近审计记录
```

## 更多文档

- **[服务器部署、多账号接入、终端 `gdev` 与运维手册](docs/SERVER_USAGE.md)**
- **[系统架构、OAuth 2.1 与安全机制详解](docs/README.md)**
