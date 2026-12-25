# Clash Verge / mihomo 自动测速切节点守护脚本

在 macOS 上跑 `Gemini.app` / `gdev`（或在 Linux 上跑 `mihomo`）时，如果代理节点偶发断流或延迟飙升，会导致对话超时或 MCP 断开；而直接用订阅自带的 `url-test` 往往又会频繁换出口 IP 触发风控。

本目录提供一个 **零第三方依赖**（纯 Python 3 标准库 + `curl`）的轻量级守护脚本：
- **稳态不乱跳 IP**：只要当前节点在候选池内且延迟 `< 1200ms`，什么都不做；
- **异常秒级故障转移**：一旦超时、延迟 ≥ `1200ms`（或偏离候选池），并发测速所有候选节点并自动切换到延迟最低的可用节点；
- **开箱即用**：macOS 自动按当前用户 UID 定位 Clash Verge Unix Socket；Linux 亦支持通过 HTTP `external-controller` 控制 `mihomo`。

## 文件说明

- [`clash_watchdog.py`](clash_watchdog.py)：主脚本（支持 `--list`、`--dry-run`、`-v`、`--config`）
- [`config.example.json`](config.example.json)：配置模板
- [`install-macos.sh`](install-macos.sh)：macOS LaunchAgent 一键安装 / 卸载脚本（默认每 30 秒检查一次）

## macOS（Clash Verge）一键安装

```bash
cd extras/clash-watchdog
./install-macos.sh
```

安装完成后，先确认识别到的策略组与候选节点是否正确：

```bash
~/.local/bin/clash_watchdog.py --list       # 查看控制端、策略组与命中的候选节点
~/.local/bin/clash_watchdog.py --dry-run    # 实测延迟并演练切换决策（不真正切换）
```

查看切换日志：

```bash
tail -f ~/.local/state/clash-watchdog/watchdog.log
```

卸载：

```bash
./install-macos.sh --uninstall
```

## 自定义配置（`~/.config/clash-watchdog/config.json`）

| 字段 | 默认值 | 说明 |
| --- | --- | --- |
| `group` | `"节点选择"` | Clash / mihomo 中的 `Selector` 策略组名称 |
| `nodes` | `[]` | 显式指定候选节点名列表（非空时优先于 `node_regex`，例如 `["🇺🇸United States 01", "🇺🇸United States 02"]`） |
| `node_regex` | `"(?i)(united\\s*states\|美国\|\\bUS\\b)"` | 当 `nodes` 为空时，按正则从 `group` 成员中自动筛选候选节点 |
| `max_delay_ms` | `1200` | 当前节点延迟低于此值（毫秒）时保持不动，避免频繁换 IP |
| `probe_timeout_ms` | `3500` | 单次测速超时（毫秒） |
| `stay_in_pool` | `true` | `true`：若当前节点不在候选池内也切回候选池；`false`：若手动切到其他地区节点则不干预 |
| `test_url` | `"https://www.gstatic.com/generate_204"` | 测速探针 URL |
| `secret` | `"set-your-secret"` | Clash Verge / mihomo 控制接口 Bearer Secret（无密码时设 `""`） |
| `socket` | 自动检测 | 留空时 macOS 自动使用 `/var/run/clash-verge-service/users/<uid>/verge-mihomo.sock` |
| `api_url` | `""` | 使用 HTTP 控制端口时填写（如 `"http://127.0.0.1:9090"`），填写后会忽略 `socket` |

所有字段同样支持通过环境变量覆盖：`CLASH_GROUP`、`CLASH_NODES`（逗号分隔）、`CLASH_NODE_REGEX`、`CLASH_MAX_DELAY_MS`、`CLASH_TIMEOUT_MS`、`CLASH_STAY_IN_POOL`、`CLASH_TEST_URL`、`CLASH_SECRET`、`CLASH_SOCK`、`CLASH_API_URL`、`CLASH_LOG`、`CLASH_WATCHDOG_CONFIG`。

## Linux（mihomo / Clash HTTP 控制端）用法

若 Linux 上的 `mihomo` 开启了 `external-controller: 127.0.0.1:9090`：

1. 在 `~/.config/clash-watchdog/config.json` 中设置 `"api_url": "http://127.0.0.1:9090"` 与对应的 `"secret"`、`group`、`nodes`/`node_regex`；
2. 先运行 `python3 clash_watchdog.py --list` 和 `--dry-run` 验证；
3. 用 `cron`（每分钟）或 `systemd timer`（每 30 秒）定时触发：

```cron
* * * * * /usr/bin/python3 /path/to/clash_watchdog.py >/dev/null 2>&1
```

## 常见问题

- **`--list` 提示 `control socket/endpoint not available`**：确认 Clash Verge 已启动并开启服务模式；在 macOS 可执行 `ls /var/run/clash-verge-service/users/$(id -u)/` 检查 socket 路径。
- **`--list` 提示 401 / failed to query `/proxies`**：在 Clash Verge 设置里核对外部控制 `secret`，同步填进 `~/.config/clash-watchdog/config.json`。
- **想保留手动切换到日/港/新节点的能力**：将 `config.json` 中 `"stay_in_pool"` 改为 `false`，之后脚本只在你当前处于候选池节点且发生卡顿/超时时才会自动切换。
