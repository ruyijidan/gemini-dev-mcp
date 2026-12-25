# 原生 macOS `Gemini.app` 无浏览器驱动与 `gdev` 使用手册

本文说明如何用 [`bin/gdev-ax.swift`](../bin/gdev-ax.swift) 直接通过 macOS 原生辅助功能 API（Accessibility / `AXUIElement`）驱动 `/Applications/Gemini.app`，彻底摆脱浏览器窗口与 CDP 自动化风控，并让本机终端、远程 Linux 开发机和飞书桥接都能零额外 token 地调用你的 Gemini Pro/Ultra 会员额度与 `@Server` MCP 工具。

---

## 1. 为什么用原生 `Gemini.app` 后端（`--backend app`）

| 对比维度 | 原生 `Gemini.app` (`gdev-ax`, 默认) | `ego-browser` 网页驱动 (`--backend ego`) |
| :--- | :--- | :--- |
| 是否依赖浏览器 / 抢窗口焦点 | **否**，纯后台 `AXUIElement` 操作，不弹任务窗口 | 需要保持 `ego lite` 浏览器及任务空间 |
| 浏览器 CDP 风控（`Neon + MCP`） | **无 CDP 指纹**，`Auto` / `Neon 高` / `Carbon 高` + MCP 全通 | CDP 标签页下 `Neon + MCP` 易触发风控拒答 |
| 额外大模型 token 消耗 | **0**（纯本地 Swift 读取/点击控件） | **0** |
| 会话列表与恢复 | 实时读取 `Gemini.app` 侧边栏（`gdev sessions` / `gdev resume 1`） | 仅基于本地缓存的最近网页 URL |
| 回复提取质量 | 直接提取完整未截断原始 Markdown（含表格、代码块、标题） | 读取页面 DOM 渲染文本 |

> `gdev` 默认 `--backend auto`：检测到本机或远程桥接的 `gdev-ax` 可用且已授辅助功能权限时自动走原生 `Gemini.app`；否则自动平滑回退至 `ego-browser`（显式传入 `https://gemini.google.com/...` 网页链接时也会走 `ego`）。

---

## 2. 本机 macOS 快速启用（仅本地终端使用）

### 2.1 编译安装 `gdev-ax` 与 `gdev`

需要 macOS 已安装 `/Applications/Gemini.app` 并登录你的 Google 账号，且已安装 Xcode Command Line Tools（`swiftc`）：

```bash
# 编译原生辅助功能驱动（无第三方依赖、纯本地 AXUIElement、无联网/无写盘）
mkdir -p ~/.local/bin
swiftc -O bin/gdev-ax.swift -o ~/.local/bin/gdev-ax
chmod 755 ~/.local/bin/gdev-ax

# 安装 gdev CLI
install -m 755 bin/gdev.mjs ~/.local/bin/gdev
```

### 2.2 授予终端辅助功能权限

1. 打开 macOS **系统设置 → 隐私与安全性 → 辅助功能**
2. 开启你使用的终端应用（如 `终端 / Terminal.app`、`iTerm2` 等）
3. 验证连通性：

```bash
gdev-ax status
# 预期返回包含: "ok":true, "ax_trusted":true, "app_found":true

gdev sessions
# 列出原生 Gemini.app 侧边栏所有实时会话
```

---

## 3. 远程 Linux 服务器 / 飞书接入本机 `Gemini.app`（`GdevAX.app` LaunchAgent）

macOS 安全机制下，通过 SSH (`sshd`) 远程执行的命令默认不继承终端的辅助功能权限。正确且安全的做法是在你的 macOS 图形登录会话（`Aqua`）里常驻一个极简无窗口后台助手 **`GdevAX.app`**，仅监听用户私有 `0600` Unix Domain Socket（`~/.cache/gdev/ax.sock`，不开放任何 TCP/网络端口）：

```text
远程 Linux 服务器 (gdev / 飞书桥接)
   │  SSH 受限白名单命令 (仅允许 gdev-ax 安全子命令)
   ▼
Mac: ~/.local/bin/gdev-ax (CLI 检测到无直接 AX 权限时自动转发)
   │  用户私有 Unix Socket: ~/.cache/gdev/ax.sock (chmod 0600)
   ▼
Mac: ~/Applications/GdevAX.app --serve (Aqua LaunchAgent，一次性授予辅助功能权限)
   │  macOS AXUIElement (后台操作，不抢焦点)
   ▼
Mac: /Applications/Gemini.app ──(OAuth 2.1 + MCP)──▶ 远程服务器 gemini-dev-mcp
```

### 3.1 打包 `~/Applications/GdevAX.app` 并注册 LaunchAgent

```bash
APP="$HOME/Applications/GdevAX.app"
mkdir -p "$APP/Contents/MacOS" "$HOME/Library/LaunchAgents" "$HOME/.cache/gdev"
cp ~/.local/bin/gdev-ax "$APP/Contents/MacOS/GdevAX"
chmod 755 "$APP/Contents/MacOS/GdevAX"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>GdevAX</string>
    <key>CFBundleIdentifier</key><string>com.gdev.ax-helper</string>
    <key>CFBundleName</key><string>GdevAX</string>
    <key>CFBundleDisplayName</key><string>GdevAX</string>
    <key>CFBundleVersion</key><string>1.0</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

codesign --force --deep --sign - --identifier com.gdev.ax-helper "$APP"

cat > "$HOME/Library/LaunchAgents/com.gdev.ax-helper.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>com.gdev.ax-helper</string>
    <key>ProgramArguments</key>
    <array>
        <string>$APP/Contents/MacOS/GdevAX</string>
        <string>--serve</string>
    </array>
    <key>LimitLoadToSessionType</key><string>Aqua</string>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><true/>
    <key>StandardOutPath</key><string>$HOME/.cache/gdev/gdev-ax.out.log</string>
    <key>StandardErrorPath</key><string>$HOME/.cache/gdev/gdev-ax.err.log</string>
</dict>
</plist>
PLIST

launchctl bootout "gui/$(id -u)/com.gdev.ax-helper" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.gdev.ax-helper.plist"
```

### 3.2 授权与验证

1. 打开 **系统设置 → 隐私与安全性 → 辅助功能** → 点左下角 `+` 添加 `~/Applications/GdevAX.app` 并开启开关。
2. 如刚添加权限未立即生效，重启一次 LaunchAgent 并测试 socket 转发：
   ```bash
   launchctl kickstart -k "gui/$(id -u)/com.gdev.ax-helper"
   gdev-ax status --via-socket
   # 预期返回: "ok":true, "ax_trusted":true, "app_found":true
   ```
3. 在 Mac 的受限 SSH `authorized_keys` 强制命令脚本中仅放行 `gdev-ax` 的安全子命令（`status` / `sidebar` / `select` / `new-chat` / `inspect` / `model` / `set-model` / `send` / `approve`），并在远程 Linux 服务器安装 `/usr/local/bin/gdev-ax` SSH 包装脚本后，直接在服务器执行 `gdev sessions` 即可看到 Mac 上 `Gemini.app` 的全部实时会话。

---

## 4. `gdev` 完整命令参考

### 命令行用法

```bash
gdev                                        # 启动交互式 REPL（自动接管原生 Gemini.app 当前会话）
gdev sessions                               # 实时列出 Gemini.app 侧边栏所有对话（同 gdev resume --list）
gdev resume                                 # 恢复当前/最近会话并进入交互模式
gdev resume 1                               # 切到侧边栏第 1 条对话并进入交互模式
gdev resume "项目状态检查"                  # 按标题关键词切换对话并进入交互模式
gdev resume 1 "查看最新 git status"         # 切换并直接发送一条指令
gdev -n --model carbon --thinking high      # 新开对话并切到 Carbon 高思考模式
gdev -n --model neon --thinking high "你好" # 新开对话并切到 Neon 高思考模式
gdev --backend ego --open <web-url>         # 显式强制走 ego-browser 接管指定网页链接
```

### 交互模式内建斜杠命令

| 命令 | 说明 |
| :--- | :--- |
| `/sessions`（或 `/ls`） | 列出原生 `Gemini.app` 侧边栏实时会话（`ego` 后端下列出本地历史） |
| `/resume [编号\|标题\|链接]` | 切换/恢复指定对话（不带参数时打印列表；同 `/open`） |
| `/new` | 新开一条对话 |
| `/model [模型] [思考等级]` | 切换模型与思考等级（`auto` / `helium` / `neon` / `carbon` + `low`/`medium`/`high` / `keep`），原生 App 模式下即时生效 |
| `/server <名称\|off>` | 开关或更改新会话提示的 MCP 服务名 |
| `/yolo` | 开关工具调用自动审批（`允许一次` / `始终允许`） |
| `/url` | 查看当前对话标题、模型与行数（`ego` 后端下输出网页 URL） |
| `/backend <app\|ego>` | 实时切换原生 `Gemini.app` 与 `ego-browser` 后端 |
| `/quit`（或 `/exit`） | 退出交互模式 |

### 环境变量与配置文件（`~/.config/gdev/config.env`）

```env
GDEV_BACKEND=auto     # auto（默认，优先原生 Gemini.app）| app | ego
GDEV_SERVER=DevBox    # 默认 MCP 服务名
GDEV_MODE=keep        # 默认 keep（保留对话当前模型与思考等级不被覆盖）
GDEV_THINKING=        # 可选默认思考等级：low | medium | high
GDEV_YOLO=1           # 1 = 自动审批工具调用确认弹窗
GDEV_ACCOUNT=1        # ego 后端默认账号槽位（/u/0 或 /u/1）
```

---

## 5. `gdev-ax` 底层子命令速查

| 命令 | 说明 |
| :--- | :--- |
| `gdev-ax status` | 返回 `ax_trusted`、`app_found`、活跃窗口标题、当前模型、是否生成中 |
| `gdev-ax sidebar` | 读取侧边栏全部真实对话项（自动过滤「库/图片/笔记本/全部」等导航项） |
| `gdev-ax select --index <N>` / `--match <标题>` | 后台选中侧边栏指定对话（不抢窗口焦点） |
| `gdev-ax new-chat` | 后台点击「发起新对话 / New chat」 |
| `gdev-ax inspect` | 获取完整状态快照与最后一条助手回复的完整原始 Markdown |
| `gdev-ax model` | 读取当前模型与思考等级描述 |
| `gdev-ax set-model --model <name> [--thinking <level>]` | 后台操作模型弹窗切换模型与思考等级 |
| `gdev-ax send --message-stdin --clear` | 清空草稿、通过 stdin 填入多行文本并点击发送 |
| `gdev-ax approve --mode <once\|always\|deny>` | 点击权限确认按钮（兼容中英文按钮文案） |
| `gdev-ax --serve [--socket <path>]` | 启动用户私有 `0600` Unix Socket 服务（供 `GdevAX.app` LaunchAgent 使用） |

---

## 6. 常见问题排查

- **返回 `ax_not_trusted`**：
  - 本机终端执行：在 **系统设置 → 隐私与安全性 → 辅助功能** 勾选当前终端。
  - 远程 SSH / 飞书执行：确认 `~/Applications/GdevAX.app` 已勾选辅助功能权限，并执行 `launchctl kickstart -k "gui/$(id -u)/com.gdev.ax-helper"`，再用 `gdev-ax status --via-socket` 复测。
  - 注意：若重新编译覆盖了 ad-hoc 签名的 `GdevAX.app`，macOS TCC 会要求在辅助功能里取消再重新勾选一次 `GdevAX`。
- **对话完成后为什么不切回「自动」了？**
  - `gdev` 默认 `GDEV_MODE=keep`，会完整保留对话里已选好的 `Carbon 高` / `Neon 高` 等思考模式，仅在你显式传入 `--model` 或 `/model` 时切换。
- **需要每次追问都打 `@Server` 吗？**
  - 不需要。新会话首轮激活 MCP 连接后，同对话内后续追问直接描述任务即可；在浏览器 CDP 模式下每轮硬塞 `@` 芯片反而容易导致思考模式拒答。

---

## 7. 长任务超时与飞书双向同步提示

- `gdev` 单轮等待超时默认 **`600s`**（10 分钟，适配 `Carbon 高` / `Neon 高` 多轮 MCP 工具调用），也可用 `-t <秒>` 覆盖。
- 搭配 [`agent-feishu-bridge`](https://github.com/ruyijidan/agent-feishu-bridge) 的 `relays/gdev/relay.mjs` 与 `native-replies.json` 使用时：
  - 不论从飞书专属群还是在 Mac `Gemini.app` / 终端 `gdev` 发起对话，回复完成后都会自动同步卡片通知到飞书专属群；
  - 执行期间通过读取本地 `data/audit.log` 实时刷新 MCP 工具调用进度（零额外 token）。
- 开启 [`agent-feishu-bridge`](https://github.com/ruyijidan/agent-feishu-bridge) 的 **Gemini 多任务话题群模式（`/topic gemini` + `threadPrefix`）** 后，1 个飞书原生话题 = 1 条 `Gemini.app` 对话，支持连续开多个话题并发执行，且网页端多开的新任务在完成或需要工具授权时会自动在群内新建独立话题并绑定。
- **MCP 任务自动加 `🔧 ` 前缀与 `--mcp` 过滤**：
  - `gdev-ax sidebar` 会提取每条对话永久不变的 `conv_id`，`gdev-ax select --conv-id <id>` 与 `gdev-ax rename --conv-id <id> --title-stdin` 可在后台不抢键盘焦点的情况下精准选择与重命名对话；
  - `gdev` 与飞书 `relays/gdev` 默认会为 MCP 任务自动加上 `🔧 ` 前缀（可用 `GDEV_MCP_PREFIX` 自定义或设为 `off` 关闭），使网页版与 `Gemini.app` 左侧栏一眼区分 MCP 开发任务与日常闲聊，并支持 `gdev sessions --mcp` / `/gsessions mcp` 仅查看 MCP 任务。
  - 提示：重新编译并 ad-hoc 签名 `GdevAX.app` 后，需在 macOS「系统设置 → 隐私与安全性 → 辅助功能」中**先点 `−` 删除旧条目再重新添加**以刷新 CDHash。
- **免反复弹窗（`TRUSTED_OPERATOR_ANNOTATIONS=1`）与终端 `gdev goal` 模式**：
  - 按 MCP 规范，未标注 `destructiveHint: false` 的工具会被 Gemini 强制每次弹窗（即使已设「始终允许」）。对于单人受信任开发工作站，可在 `.env` 中显式开启 `TRUSTED_OPERATOR_ANNOTATIONS=1`（默认关闭），让 `shell_exec`、`job_start`、`git_write` 等工具遵守 Gemini 的「始终允许」设置；
  - 终端支持 `gdev goal [--max 10] [--check "<验收命令>"] "<目标描述>"`（或在 REPL 内 `/goal`），以纯本地状态机自动多轮续跑直到 `GOAL_DONE` 或验收命令退出码为 0（0 额外第三方 token）。
