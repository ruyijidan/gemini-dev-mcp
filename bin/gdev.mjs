#!/usr/bin/env node
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import readline from "node:readline";

const STATE_DIR = path.join(os.homedir(), ".cache", "gdev");
const STATE_FILE = path.join(STATE_DIR, "state.json");
const USER_CONFIG_FILE = path.join(os.homedir(), ".config", "gdev", "config.env");
const SPACE_NAME = process.env.GDEV_SPACE || "gdev-cli";
const EGO_BIN = process.env.GDEV_EGO_BIN || "ego-browser";

function parseEnvFile(filePath) {
  const out = {};
  try {
    if (!fs.existsSync(filePath)) return out;
    for (const raw of fs.readFileSync(filePath, "utf8").split("\n")) {
      const line = raw.trim();
      if (!line || line.startsWith("#")) continue;
      const m = /^([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$/.exec(line);
      if (!m) continue;
      out[m[1]] = m[2].trim().replace(/^["']|["']$/g, "");
    }
  } catch {}
  return out;
}

function loadDefaults() {
  const userCfg = parseEnvFile(USER_CONFIG_FILE);
  let repoEnv = {};
  try {
    const repoEnvPath = path.resolve(path.dirname(fs.realpathSync(process.argv[1])), "..", ".env");
    repoEnv = parseEnvFile(repoEnvPath);
  } catch {}
  return {
    server: process.env.GDEV_SERVER ?? userCfg.GDEV_SERVER ?? repoEnv.MCP_SERVER_NAME ?? "Airlock",
    account: process.env.GDEV_ACCOUNT ?? userCfg.GDEV_ACCOUNT ?? "1",
    mode: process.env.GDEV_MODE ?? userCfg.GDEV_MODE ?? "keep",
    thinking: process.env.GDEV_THINKING ?? userCfg.GDEV_THINKING ?? "",
    yolo: (process.env.GDEV_YOLO ?? userCfg.GDEV_YOLO ?? "0") === "1",
  };
}

function normalizeThinking(raw) {
  if (!raw) return "";
  const v = String(raw).trim().toLowerCase();
  if (["low", "l", "低", "fast"].includes(v)) return "low";
  if (["medium", "med", "m", "中"].includes(v)) return "medium";
  if (["high", "h", "高", "max"].includes(v)) return "high";
  if (["default", "auto", "off", "none", "默认", "自动"].includes(v)) return "";
  return null;
}

function normalizeModel(raw) {
  if (!raw) return "";
  const v = String(raw).trim().toLowerCase();
  if (["auto", "自动"].includes(v)) return "auto";
  if (["keep", "保持"].includes(v)) return "keep";
  if (v === "helium") return "Helium";
  if (v === "neon") return "Neon";
  if (v === "carbon") return "Carbon";
  return String(raw).trim();
}

function parseModelCommand(argText, currentMode, currentThinking) {
  const tokens = argText.trim().split(/\s+/).filter(Boolean);
  if (tokens.length === 0) return { showOnly: true };
  if (tokens.length === 1) {
    const maybeThink = normalizeThinking(tokens[0]);
    if (maybeThink !== null && !["auto", "自动"].includes(tokens[0].toLowerCase())) {
      return { mode: currentMode, thinking: maybeThink, thinkingOnly: true };
    }
    const nextMode = normalizeModel(tokens[0]);
    const nextThinking = nextMode === "auto" || nextMode === "keep" ? "" : currentThinking;
    return { mode: nextMode, thinking: nextThinking };
  }
  const nextMode = normalizeModel(tokens[0]);
  const maybeThink = normalizeThinking(tokens[1]);
  if (maybeThink === null) {
    return { error: `不支持的思考等级 "${tokens[1]}"，可选：low(低) / medium(中) / high(高) / default` };
  }
  return { mode: nextMode, thinking: nextMode === "auto" ? "" : maybeThink };
}

function loadState() {
  try {
    const raw = JSON.parse(fs.readFileSync(STATE_FILE, "utf8"));
    const urls = { ...(raw.urls || {}) };
    if (raw.url && raw.account && !urls[raw.account]) {
      urls[raw.account] = raw.url;
    }
    return { ...raw, urls };
  } catch {
    return { urls: {} };
  }
}

function getSavedUrl(state, account) {
  return (state.urls && state.urls[account]) || (state.account === account ? state.url : null) || null;
}

function setSavedUrl(state, account, url) {
  if (!state.urls) state.urls = {};
  if (url) state.urls[account] = url;
  else delete state.urls[account];
  state.account = account;
  state.url = url || null;
  if (url) {
    const parsed = parseGeminiChatUrl(url, account);
    if (parsed) {
      const recent = Array.isArray(state.recent) ? state.recent : [];
      const filtered = recent.filter((r) => r && r.url !== parsed.url);
      filtered.unshift({
        account: parsed.account,
        chatId: parsed.chatId,
        url: parsed.url,
        updatedAt: new Date().toISOString(),
      });
      state.recent = filtered.slice(0, 20);
    }
  }
  saveState(state);
}

function saveState(st) {
  fs.mkdirSync(STATE_DIR, { recursive: true, mode: 0o700 });
  fs.writeFileSync(STATE_FILE, JSON.stringify(st, null, 2) + "\n", { mode: 0o600 });
}

function parseGeminiChatUrl(raw, fallbackAccount = "1") {
  const s = String(raw || "").trim().replace(/^<|>$/g, "");
  const m = /^https?:\/\/gemini\.google\.com\/(?:u\/(\d+)\/)?app\/([a-z0-9]+)/i.exec(s);
  if (m) {
    const account = m[1] ?? "0";
    const chatId = m[2];
    return { account, chatId, url: `https://gemini.google.com/u/${account}/app/${chatId}` };
  }
  if (/^[a-f0-9]{12,32}$/i.test(s)) {
    const account = String(fallbackAccount || "1");
    return { account, chatId: s, url: `https://gemini.google.com/u/${account}/app/${s}` };
  }
  return null;
}

function formatRecentList(state) {
  const recent = Array.isArray(state.recent) ? state.recent : [];
  const entries = [...recent];
  for (const [acc, u] of Object.entries(state.urls || {})) {
    if (u && !entries.some((e) => e.url === u)) {
      const p = parseGeminiChatUrl(u, acc);
      if (p) entries.push({ account: p.account, chatId: p.chatId, url: p.url, updatedAt: "" });
    }
  }
  if (!entries.length) return "No saved Gemini conversations yet.";
  return entries
    .map((e, i) => {
      const current = state.urls?.[e.account] === e.url ? " [current]" : "";
      const ts = e.updatedAt ? `  (${e.updatedAt.slice(0, 19).replace("T", " ")}Z)` : "";
      return `  [${i + 1}] /u/${e.account}  ${e.chatId}${current}  ${e.url}${ts}`;
    })
    .join("\n");
}

function printHelp() {
  console.log(`gdev - Terminal CLI for gemini.google.com + remote MCP (@Server)

Usage:
  gdev                          Start interactive REPL (resumes last chat for this account unless -n)
  gdev resume [url|id] [prompt] Resume last chat or a specific Gemini chat URL/ID (like codex/agy resume)
  gdev resume --list            List recently used / attached Gemini conversations
  gdev "your prompt"            One-shot prompt (reuses last chat for this account unless -n)
  gdev -n "your prompt"         Force a brand-new Gemini conversation

Options:
  -p, --prompt <text>           One-shot prompt text
  -r, --resume [url|id]         Resume last chat or attach to a Gemini chat URL/ID and enter REPL
  -c, --continue                Explicitly continue last saved conversation (default)
  -n, --new                     Force a brand-new conversation (do not reuse last URL)
  --open <url|id>               Bind an existing Gemini chat URL or ID (non-interactive unless prompt given)
  --list                        List saved recent Gemini conversations (with resume / sessions)
  -u, --account <0|1|...>       Google account slot (/u/0/, /u/1/; default: GDEV_ACCOUNT or 1)
  --u0 / --u1                   Shortcut for -u 0 / -u 1
  -s, --server <name>           MCP connector @name to attach (default: GDEV_SERVER / MCP_SERVER_NAME / Airlock)
  --no-mention                  Send prompt without @<server> prefix
  -m, --model, --mode <name>    Gemini model/mode: keep | auto | Helium | Neon | Carbon (default: keep)
  --thinking <low|medium|high>  Thinking level for Neon/Carbon (低 / 中 / 高)
  -y, --yolo                    Auto-approve tool confirmation prompts ("允许一次" / "允许" / "Allow once")
  --always-allow                Auto-click "始终允许" / "Always allow" on tool prompts
  -t, --timeout <sec>           Max wait seconds per turn (default: 240)
  --close                       Close the background ego-browser gdev task space and exit
  -h, --help                    Show this help

Interactive REPL commands:
  /resume [url|id|#]            Resume a Gemini chat by URL, chat ID, or recent index (no arg lists recent)
  /sessions                     List recently used Gemini conversations
  /new                          Start a new conversation
  /open <url|id>                Alias of /resume <url|id>
  /u0, /u1, /u <n>              Switch Google account slot (e.g. Pro <-> Ultra)
  /server <name|off>            Change or disable @<server> mention
  /model [model] [thinking]     Switch model & thinking (e.g. /model auto, /model carbon high, /model neon high, /model high)
  /yolo                         Toggle auto-approve tool prompts
  /url                          Show current Gemini conversation URL
  /quit, /exit                  Close browser task space and exit

Environment / ~/.config/gdev/config.env:
  GDEV_SERVER   Default MCP server name (default: MCP_SERVER_NAME from .env or Airlock)
  GDEV_ACCOUNT  Default Google account index (default: 1)
  GDEV_MODE     Default Gemini model/mode (default: keep — preserves web chat's current model/thinking; or auto / Helium / Neon / Carbon)
  GDEV_THINKING Default thinking level for Neon/Carbon (low | medium | high)
  GDEV_YOLO     Set to 1 to auto-approve tool prompts by default
`);
}

function parseArgs(argv) {
  const defaults = loadDefaults();
  const opts = {
    prompt: "",
    cont: false,
    forceNew: false,
    resumeMode: false,
    resumeTarget: "",
    listSessions: false,
    account: defaults.account,
    server: defaults.server,
    mode: normalizeModel(defaults.mode || "keep"),
    thinking: normalizeThinking(defaults.thinking) || "",
    noMention: false,
    yolo: defaults.yolo,
    alwaysAllow: false,
    timeoutSec: 240,
    openUrl: "",
    closeOnly: false,
    help: false,
  };
  let startIdx = 0;
  if (argv[0] === "resume") {
    opts.resumeMode = true;
    startIdx = 1;
  } else if (argv[0] === "sessions" || argv[0] === "ls") {
    opts.listSessions = true;
    startIdx = 1;
  }
  const rest = [];
  for (let i = startIdx; i < argv.length; i++) {
    const a = argv[i];
    if (a === "-h" || a === "--help") opts.help = true;
    else if (a === "-c" || a === "--continue") opts.cont = true;
    else if (a === "-n" || a === "--new") opts.forceNew = true;
    else if (a === "--list" || a === "-l") opts.listSessions = true;
    else if (a === "-r" || a === "--resume") {
      opts.resumeMode = true;
      if (i + 1 < argv.length && !argv[i + 1].startsWith("-") && parseGeminiChatUrl(argv[i + 1], opts.account)) {
        opts.resumeTarget = argv[++i];
      }
    }
    else if (a === "-y" || a === "--yolo" || a === "--dangerously-skip-permissions") opts.yolo = true;
    else if (a === "--always-allow") { opts.yolo = true; opts.alwaysAllow = true; }
    else if (a === "--no-mention") opts.noMention = true;
    else if (a === "--close") opts.closeOnly = true;
    else if (a === "--u0") opts.account = "0";
    else if (a === "--u1") opts.account = "1";
    else if ((a === "-u" || a === "--account") && i + 1 < argv.length) opts.account = argv[++i];
    else if ((a === "-s" || a === "--server") && i + 1 < argv.length) opts.server = argv[++i];
    else if ((a === "-m" || a === "--mode" || a === "--model") && i + 1 < argv.length) opts.mode = normalizeModel(argv[++i]);
    else if ((a === "--thinking" || a === "--effort") && i + 1 < argv.length) {
      const t = normalizeThinking(argv[++i]);
      if (t === null) {
        console.error("Invalid --thinking value. Use: low | medium | high | default");
        process.exit(2);
      }
      opts.thinking = t;
    }
    else if ((a === "-t" || a === "--timeout") && i + 1 < argv.length) opts.timeoutSec = Number(argv[++i]) || 240;
    else if (a === "--open" && i + 1 < argv.length) opts.openUrl = argv[++i];
    else if ((a === "-p" || a === "--prompt") && i + 1 < argv.length) rest.push(argv[++i]);
    else if (a.startsWith("-")) {
      console.error(`Unknown option: ${a}`);
      process.exit(2);
    } else {
      rest.push(a);
    }
  }
  if (opts.resumeMode && !opts.resumeTarget && rest.length > 0) {
    if (parseGeminiChatUrl(rest[0], opts.account) || /^\d+$/.test(rest[0])) {
      opts.resumeTarget = rest.shift();
    }
  }
  opts.prompt = rest.join(" ").trim();
  return opts;
}

function runEgoScript(jsCode, timeoutMs = 300_000) {
  const res = spawnSync(EGO_BIN, ["nodejs"], {
    input: jsCode,
    encoding: "utf8",
    timeout: timeoutMs,
    maxBuffer: 16 * 1024 * 1024,
  });
  if (res.error) {
    throw new Error(`Failed to execute ${EGO_BIN}: ${res.error.message}`);
  }
  const stdout = res.stdout || "";
  const stderr = res.stderr || "";
  const combined = stdout + "\n" + stderr;
  const marker = "__GDEV_JSON__";
  const idx = combined.lastIndexOf(marker);
  if (idx === -1) {
    throw new Error(`ego-browser failed (code ${res.status}):\n${(stderr || stdout).trim().slice(-1500)}`);
  }
  const tail = combined.slice(idx + marker.length).trim();
  const firstLine = tail.split("\n")[0].trim();
  return JSON.parse(firstLine);
}

function closeSpace() {
  const js = `
const spaces = await listTaskSpaces();
const found = spaces.find(s => s.name === ${JSON.stringify(SPACE_NAME)});
if (found) {
  let task;
  try { task = await useTaskSpace(${JSON.stringify(SPACE_NAME)}); }
  catch { task = await claimTaskSpace(${JSON.stringify(SPACE_NAME)}); }
  await task.finish({ keep: [] });
}
console.log("__GDEV_JSON__" + JSON.stringify({ closed: !!found }));
`;
  return runEgoScript(js, 30_000);
}

// Serialized via .toString() and executed inside ego-browser nodejs runtime.
// Must remain self-contained (no references to outer module scope).
async function ensureGeminiMode(page, requestedMode, requestedThinking) {
  const keepMode = !requestedMode || requestedMode.toLowerCase() === "keep";
  const wantAuto = !keepMode && /^(auto|自动)$/i.test(requestedMode);

  async function realClickPoint(pt) {
    if (!pt) return false;
    await page.mouse.move(pt.x, pt.y);
    await page.waitForTimeout(100);
    await page.mouse.click(pt.x, pt.y);
    return true;
  }

  async function findModeButton() {
    return await page.evaluate(() => {
      const names = ["自动", "Auto", "Neon", "Carbon", "Helium", "Fast", "Thinking", "Pro"];
      const byAria = [...document.querySelectorAll("button")].find(
        (b) =>
          /打开模式选择器|mode selector|model selector/i.test(b.getAttribute("aria-label") || "") &&
          b.getBoundingClientRect().width > 0
      );
      const target =
        byAria ||
        [...document.querySelectorAll("button")].find((b) => {
          if (b.getBoundingClientRect().width <= 0) return false;
          const txt = (b.innerText || "").replace(/\s+/g, " ").trim();
          return names.some((n) => txt === n || txt.startsWith(n + " "));
        });
      if (!target) return null;
      const txt = (target.innerText || "").replace(/\s+/g, " ").trim();
      const hit = names.find((n) => txt === n || txt.startsWith(n + " ")) || txt;
      const r = target.getBoundingClientRect();
      return {
        text: txt,
        matched: hit,
        aria: target.getAttribute("aria-label") || "",
        x: r.x + r.width / 2,
        y: r.y + r.height / 2,
      };
    });
  }

  let currentBtn = await findModeButton();
  if (!currentBtn) return { mode: keepMode ? "keep" : null, thinking: "", isAuto: false, aria: "" };

  // In keep mode with no explicit thinking override, do NOT touch the model selector at all
  if (keepMode && !requestedThinking) {
    return {
      mode: currentBtn.matched,
      thinking: "",
      isAuto: /^(自动|Auto)$/i.test(currentBtn.matched),
      aria: currentBtn.aria,
    };
  }

  let activeMode = currentBtn.matched;
  const alreadyMatches = keepMode
    ? true
    : wantAuto
    ? /^(自动|Auto)$/i.test(currentBtn.matched)
    : currentBtn.text.toLowerCase().includes(requestedMode.toLowerCase());

  if (!alreadyMatches) {
    try {
      await realClickPoint(currentBtn);
      await page.waitForTimeout(550);
      const menuTarget = await page.evaluate(
        ({ target, isAuto }) => {
          const items = [
            ...document.querySelectorAll('[role="menuitem"], [role="menuitemradio"], [role="option"], .mat-mdc-menu-item'),
          ].filter((el) => el.getBoundingClientRect().width > 0);
          const hit = items.find((el) => {
            const t = (el.innerText || "").replace(/\s+/g, " ").trim();
            if (isAuto) return /^(自动|Auto)\b/i.test(t) || t.includes("自动 根据需求");
            return new RegExp("\\b" + target + "\\b", "i").test(t) || t.toLowerCase().includes(target.toLowerCase());
          });
          if (!hit) return null;
          const r = hit.getBoundingClientRect();
          return { x: r.x + r.width / 2, y: r.y + r.height / 2, text: (hit.innerText || "").replace(/\s+/g, " ").trim() };
        },
        { target: requestedMode, isAuto: wantAuto }
      );
      if (menuTarget) {
        await realClickPoint(menuTarget);
        activeMode = menuTarget.text;
        await page.waitForTimeout(700);
      } else {
        await page.keyboard.press("Escape");
      }
    } catch {}
  }

  let activeThinking = "";
  if (requestedThinking && !wantAuto) {
    const levelLabelMap = { low: /低|Low/i, medium: /中|Medium/i, high: /高|High/i };
    currentBtn = await findModeButton();
    const alreadyLevel = currentBtn && levelLabelMap[requestedThinking]?.test(currentBtn.aria || currentBtn.text);
    if (currentBtn && !alreadyLevel) {
      try {
        await realClickPoint(currentBtn);
        await page.waitForTimeout(550);
        const thinkPt = await page.evaluate(() => {
          const items = [
            ...document.querySelectorAll('[role="menuitem"], [role="menuitemradio"], .mat-mdc-menu-item'),
          ].filter((e) => e.getBoundingClientRect().width > 0);
          const el = items.find((e) => /思考等级|Thinking level|Thinking effort/i.test(e.innerText || ""));
          if (!el || el.disabled || el.getAttribute("aria-disabled") === "true") return null;
          const r = el.getBoundingClientRect();
          return { x: r.x + r.width / 2, y: r.y + r.height / 2 };
        });
        if (thinkPt) {
          // Hover opens the submenu; avoid clicking the submenu trigger so it doesn't close
          await page.mouse.move(thinkPt.x, thinkPt.y);
          await page.waitForTimeout(550);
          const levelPt = await page.evaluate((level) => {
            const patterns = {
              low: /(^|\s)(低|Low)(\s|$)|快速、高效/i,
              medium: /(^|\s)(中|Medium)(\s|$)|深度适中/i,
              high: /(^|\s)(高|High)(\s|$)|超级详尽/i,
            };
            const re = patterns[level];
            if (!re) return null;
            const items = [
              ...document.querySelectorAll('[role="menuitem"], [role="menuitemradio"], [role="option"], .mat-mdc-menu-item'),
            ].filter((el) => el.getBoundingClientRect().width > 0);
            const hit = items.find((el) => re.test((el.innerText || "").replace(/\s+/g, " ").trim()));
            if (!hit) return null;
            const r = hit.getBoundingClientRect();
            return { x: r.x + r.width / 2, y: r.y + r.height / 2, text: (hit.innerText || "").replace(/\s+/g, " ").trim() };
          }, requestedThinking);
          if (levelPt) {
            await realClickPoint(levelPt);
            activeThinking = levelPt.text;
            await page.waitForTimeout(500);
          } else {
            await page.keyboard.press("Escape");
          }
        } else {
          await page.keyboard.press("Escape");
        }
      } catch {
        try { await page.keyboard.press("Escape"); } catch {}
      }
    }
  }

  const finalBtn = await findModeButton();
  const isFinalAuto = finalBtn ? /^(自动|Auto)$/i.test(finalBtn.matched) : wantAuto;
  return { mode: activeMode, thinking: activeThinking, isAuto: isFinalAuto, aria: finalBtn ? finalBtn.aria : "" };
}

// Serialized via .toString() and executed inside ego-browser nodejs runtime.
// Must remain self-contained (no references to outer module scope).
async function pollForReply(page, initialState, approveMode, timeoutSec, initialApproved, initialPreClickMsg) {
  const approvedTools = [...initialApproved];
  let pendingConfirm = null;
  let lastText = "";
  let preClickMsg = initialPreClickMsg || "";
  let postClickTicks = initialApproved.length > 0 ? 1 : 0;
  let sawStopAfterClick = false;
  let sawBusy = false;
  let stableTicks = 0;
  let finalUrl = await page.url();
  let timedOut = true;
  const CONFIRM_CARD_RE = /要允许 Gemini 使用|Allow Gemini to use|Let Gemini use/i;
  const TRANSIENT_RE = /^(正在思考|正在连接|正在调用|Thinking|Connecting|Running)/i;

  async function clickButtonByText(targetText) {
    const safeText = targetText.replace(/"/g, '\\"');
    try {
      await page.click(`loc=role:button[name="${safeText}"] >> nth=-1`);
      return true;
    } catch {
      const pt = await page.evaluate((t) => {
        const matches = [...document.querySelectorAll("button")].filter(
          (el) => !el.disabled && el.getBoundingClientRect().width > 0 && el.textContent.replace(/\s+/g, " ").trim() === t
        );
        const btn = matches[matches.length - 1];
        if (!btn) return null;
        const r = btn.getBoundingClientRect();
        return { x: r.x + r.width / 2, y: r.y + r.height / 2 };
      }, targetText);
      if (!pt) return false;
      await page.mouse.move(pt.x, pt.y);
      await page.waitForTimeout(80);
      await page.mouse.click(pt.x, pt.y);
      return true;
    }
  }

  for (let sec = 1; sec <= timeoutSec; sec++) {
    await page.waitForTimeout(1000);
    const st = await page.evaluate(() => {
      const stopBtn = document.querySelector('button[aria-label*="停止"], button[aria-label*="Stop"]');
      const copies = document.querySelectorAll('button[aria-label="复制"], button[aria-label="Copy"]').length;
      const resps = [...document.querySelectorAll("model-response")];
      const lastResp = resps.length > 0 ? resps[resps.length - 1] : null;
      const lastRespHasCopy = !!(
        lastResp &&
        lastResp.querySelector('button[aria-label="复制"], button[aria-label="Copy"], button[data-test-id*="copy"]')
      );
      const msgs = [...document.querySelectorAll("message-content")].map((e) => e.innerText.trim());
      const lastMsg = msgs.length > 0 ? msgs[msgs.length - 1] : "";
      const btns = [...document.querySelectorAll("button")]
        .map((b) => ({
          text: b.textContent.replace(/\s+/g, " ").trim(),
          disabled: !!b.disabled,
        }))
        .filter(
          (b) =>
            !b.disabled &&
            /^(允许一次|始终允许|不允许|允许|拒绝|Allow once|Always allow|Don't allow|Allow|Deny|Reject|Decline)$/i.test(
              b.text
            )
        );
      let confirmPrompt = "";
      if (btns.length > 0) {
        const chatText = (document.querySelector("chat-window") || document.body).innerText;
        confirmPrompt = chatText.slice(-500);
      }
      return {
        url: location.href,
        hasStop: !!stopBtn,
        copies,
        respCount: resps.length,
        lastRespHasCopy,
        msgCount: msgs.length,
        lastMsg,
        confirmBtns: btns,
        confirmPrompt,
      };
    });

    finalUrl = st.url;
    if (st.hasStop) sawBusy = true;
    if (postClickTicks > 0) {
      postClickTicks += 1;
      if (st.hasStop) sawStopAfterClick = true;
    }

    if (st.confirmBtns.length > 0) {
      if (approveMode === "none") {
        pendingConfirm = {
          prompt: st.confirmPrompt,
          buttons: st.confirmBtns.map((b) => b.text),
        };
        timedOut = false;
        break;
      }
      const wantAlways = approveMode === "always";
      const pick =
        st.confirmBtns.find((b) =>
          wantAlways ? /^(始终允许|Always allow)$/i.test(b.text) : /^(允许一次|允许|Allow once|Allow)$/i.test(b.text)
        ) ||
        st.confirmBtns.find((b) => /^(允许一次|始终允许|允许|Allow once|Always allow|Allow)$/i.test(b.text));
      if (pick) {
        await page.waitForTimeout(500);
        preClickMsg = st.lastMsg;
        approvedTools.push({ sec, button: pick.text });
        await clickButtonByText(pick.text);
        lastText = "";
        stableTicks = 0;
        postClickTicks = 1;
        sawStopAfterClick = false;
        await page.waitForTimeout(2000);
        continue;
      }
    }

    const isConfirmCard = CONFIRM_CARD_RE.test(st.lastMsg);
    const isTransient = TRANSIENT_RE.test(st.lastMsg);
    const isStalePreClick =
      postClickTicks > 0 && !sawStopAfterClick && postClickTicks < 18 && st.lastMsg === preClickMsg;
    const hasNewCopy = st.copies > initialState.copies || st.lastRespHasCopy;
    const hasNewMsg =
      st.lastMsg.length > 0 &&
      !isConfirmCard &&
      !isTransient &&
      (st.msgCount > initialState.msgs ||
        st.respCount > (initialState.respCount || 0) ||
        st.lastMsg !== initialState.lastMsg);
    const needStable = approvedTools.length > 0 ? 2 : 1;

    if (!st.hasStop && !isStalePreClick && hasNewMsg && (hasNewCopy || (sawBusy && stableTicks >= 1))) {
      if (st.lastMsg === lastText) {
        stableTicks += 1;
      } else {
        lastText = st.lastMsg;
        stableTicks = 0;
      }
      if (stableTicks >= needStable) {
        timedOut = false;
        break;
      }
    } else if (st.lastMsg && !isConfirmCard && !isTransient) {
      lastText = st.lastMsg;
    }
  }

  return {
    ok: !timedOut && !pendingConfirm,
    timedOut,
    url: finalUrl,
    approvedTools,
    pendingConfirm,
    response: lastText,
  };
}

function sendTurn({ prompt, targetUrl, account, server, attachMention, isNewChat, mode, thinking, approveMode, timeoutSec }) {
  const userTypedAt = prompt.trim().startsWith("@");
  const cfg = {
    spaceName: SPACE_NAME,
    prompt,
    targetUrl: targetUrl || `https://gemini.google.com/u/${account}/app`,
    attachMention: Boolean(attachMention && !userTypedAt && isNewChat && server),
    serverName: server || "",
    mode: mode || "keep",
    thinking: thinking || "",
    approveMode, // "none" | "once" | "always"
    timeoutSec: Math.max(15, Math.min(timeoutSec || 240, 600)),
  };

  const js = `
const CFG = ${JSON.stringify(cfg)};

${ensureGeminiMode.toString()}

${pollForReply.toString()}

async function getSpace() {
  const spaces = await listTaskSpaces();
  const existing = spaces.find(s => s.name === CFG.spaceName);
  if (!existing) return await createTaskSpace(CFG.spaceName);
  if (existing.ownership === "user" || existing.state === "finished") {
    return await claimTaskSpace(CFG.spaceName);
  }
  if (existing.state === "user_control") {
    return await takeOverTaskSpace(CFG.spaceName);
  }
  try {
    return await useTaskSpace(CFG.spaceName);
  } catch (e) {
    const msg = String((e && e.message) || e);
    if (/no longer assigned|claimTaskSpace|ended/i.test(msg)) {
      return await claimTaskSpace(CFG.spaceName);
    }
    if (/user_control|takeOverTaskSpace/i.test(msg)) {
      return await takeOverTaskSpace(CFG.spaceName);
    }
    throw e;
  }
}

const task = await getSpace();
let page = task.page("p1");
let curUrl = "";
try {
  curUrl = await page.url();
} catch {
  page = await task.newPage();
}

const normCur = (curUrl || "").split("?")[0];
const normTarget = CFG.targetUrl.split("?")[0];
if (normCur !== normTarget) {
  try {
    await page.goto(CFG.targetUrl, { waitUntil: "domcontentloaded", timeout: 20000 });
  } catch (e) {
    if (!String(e && e.message || e).includes("timed out")) throw e;
  }
  await page.waitForFunction(() => !!document.querySelector('[role="textbox"]'), undefined, { timeout: 25000 });
  // When resuming an existing chat (/app/<id>), wait briefly for history messages to hydrate before snapshotting initialState
  if (/\/app\/[a-z0-9]+/i.test(normTarget)) {
    try {
      await page.waitForFunction(() => document.querySelectorAll("message-content, model-response").length > 0, undefined, { timeout: 6000 });
    } catch {}
  }
  await page.waitForTimeout(1000);
}

const activeMode = await ensureGeminiMode(page, CFG.mode, CFG.thinking);

const initialState = await page.evaluate(() => {
  const msgs = [...document.querySelectorAll("message-content")].map((e) => e.innerText.trim());
  return {
    copies: document.querySelectorAll('button[aria-label="复制"], button[aria-label="Copy"]').length,
    respCount: document.querySelectorAll("model-response").length,
    msgs: msgs.length,
    lastMsg: msgs.length > 0 ? msgs[msgs.length - 1] : "",
  };
});

async function clearTextbox() {
  await page.evaluate(() => {
    const tb = document.querySelector('[role="textbox"]');
    if (!tb) return;
    tb.focus();
    document.execCommand("selectAll", false, null);
    document.execCommand("delete", false, null);
  });
  await page.waitForTimeout(120);
}

// Clear any stale draft text in the textbox before typing (using real mouse click for BotGuard attestation)
const tbPt = await page.evaluate(() => {
  const tb = document.querySelector('[role="textbox"]');
  if (!tb) return null;
  const r = tb.getBoundingClientRect();
  return { x: r.x + Math.min(60, r.width / 2), y: r.y + r.height / 2 };
});
if (tbPt) {
  await page.mouse.move(tbPt.x, tbPt.y);
  await page.waitForTimeout(80);
  await page.mouse.click(tbPt.x, tbPt.y);
} else {
  await page.click('[role="textbox"]');
}
await page.waitForTimeout(150);
const hadDraft = await page.evaluate(() => {
  const tb = document.querySelector('[role="textbox"]');
  return tb ? tb.innerText.trim().length > 0 : false;
});
if (hadDraft) await clearTextbox();

let mentionAttached = false;
const shouldUseAtChip = Boolean(CFG.attachMention && CFG.serverName && activeMode && activeMode.isAuto);
if (shouldUseAtChip) {
  await page.keyboard.type("@" + CFG.serverName, { delay: 25 });
  try {
    await page.waitForSelector("css=.at-mentions-v2-item", { timeout: 4500 });
    await page.waitForTimeout(550);
    const chipPt = await page.evaluate((srv) => {
      const items = [...document.querySelectorAll(".at-mentions-v2-item")].filter((el) => el.getBoundingClientRect().width > 0);
      const hit = items.find((el) => el.textContent && el.textContent.toLowerCase().includes(srv.toLowerCase()));
      if (!hit) return null;
      const r = hit.getBoundingClientRect();
      return { x: r.x + r.width / 2, y: r.y + r.height / 2 };
    }, CFG.serverName);
    if (chipPt) {
      await page.mouse.move(chipPt.x, chipPt.y);
      await page.waitForTimeout(80);
      await page.mouse.click(chipPt.x, chipPt.y);
      await page.waitForTimeout(350);
      mentionAttached = await page.evaluate(() => !!document.querySelector('[data-at-mention-chip="true"]'));
    } else {
      // Never click unrelated idx=0 (e.g. Google Keep); dismiss dropdown & clear typed @server
      await page.keyboard.press("Escape");
      await page.waitForTimeout(120);
      await clearTextbox();
    }
  } catch {
    await page.keyboard.press("Escape");
    await page.waitForTimeout(100);
    await clearTextbox();
  }
}

const finalInsert =
  CFG.attachMention && !mentionAttached && CFG.serverName && !CFG.prompt.toLowerCase().includes(CFG.serverName.toLowerCase())
    ? "用 " + CFG.serverName + " 完成以下任务：" + CFG.prompt
    : (mentionAttached ? " " : "") + CFG.prompt;
await page.keyboard.insertText(finalInsert);
await page.waitForTimeout(350);

// Submit via trusted keyboard Enter (avoids synthetic el.click() failing BotGuard waa-pa attestation)
await page.keyboard.press("Enter");
await page.waitForTimeout(400);
const stillHasSend = await page.evaluate(() => {
  const tb = document.querySelector('[role="textbox"]');
  if (!tb || tb.innerText.trim().length === 0) return null;
  const btns = [...document.querySelectorAll('button[aria-label*="发送"], button[aria-label*="Send"]')].filter(
    (b) => b.getBoundingClientRect().width > 0 && !b.disabled
  );
  const b = btns[btns.length - 1];
  if (!b) return null;
  const r = b.getBoundingClientRect();
  return { x: r.x + r.width / 2, y: r.y + r.height / 2 };
});
if (stillHasSend) {
  await page.mouse.move(stillHasSend.x, stillHasSend.y);
  await page.waitForTimeout(80);
  await page.mouse.click(stillHasSend.x, stillHasSend.y);
}

const out = await pollForReply(page, initialState, CFG.approveMode, CFG.timeoutSec, [], "");
console.log("__GDEV_JSON__" + JSON.stringify({ ...out, activeMode, mentionAttached, initialState }));
`;
  return runEgoScript(js, (cfg.timeoutSec + 45) * 1000);
}

function clickConfirmAndWait({ buttonText, initialState, approveMode, timeoutSec }) {
  const cfg = {
    spaceName: SPACE_NAME,
    buttonText,
    initialState: initialState || { copies: 0, msgs: 0, lastMsg: "" },
    approveMode,
    timeoutSec: Math.max(15, Math.min(timeoutSec || 240, 600)),
  };

  const js = `
const CFG = ${JSON.stringify(cfg)};

${pollForReply.toString()}

const task = await useTaskSpace(CFG.spaceName);
const page = task.page("p1");

const preClickMsg = await page.evaluate(() => {
  const msgs = [...document.querySelectorAll("message-content")].map((e) => e.innerText.trim());
  return msgs.length > 0 ? msgs[msgs.length - 1] : "";
});

const safeText = CFG.buttonText.replace(/"/g, '\\\\"');
try {
  await page.click('loc=role:button[name="' + safeText + '"] >> nth=-1');
} catch {
  const ok = await page.evaluate((targetText) => {
    const matches = [...document.querySelectorAll("button")].filter(
      (el) => !el.disabled && el.textContent.replace(/\\s+/g, " ").trim() === targetText
    );
    const btn = matches[matches.length - 1];
    if (!btn) return false;
    btn.click();
    return true;
  }, CFG.buttonText);
  if (!ok) throw new Error("Confirm button not found: " + CFG.buttonText);
}

await page.waitForTimeout(2000);
const out = await pollForReply(
  page,
  CFG.initialState,
  CFG.approveMode,
  CFG.timeoutSec,
  [{ sec: 0, button: CFG.buttonText }],
  preClickMsg
);
console.log("__GDEV_JSON__" + JSON.stringify(out));
`;
  return runEgoScript(js, (cfg.timeoutSec + 45) * 1000);
}

async function askConfirmInteractive(rl, pending) {
  const lines = pending.prompt.split("\n").map((s) => s.trim()).filter(Boolean).slice(-6).join("\n");
  console.error(`\n[工具授权请求]\n${lines}`);
  const hasAlways = pending.buttons.some((b) => /始终允许|Always allow/i.test(b));
  const promptText = hasAlways
    ? "选择: [1] 允许一次  [2] 始终允许  [n] 不允许 > "
    : "选择: [1] 允许  [n] 拒绝 > ";
  return new Promise((resolve) => {
    rl.question(promptText, (ans) => {
      const a = ans.trim().toLowerCase();
      if (a === "2" && hasAlways) {
        resolve(pending.buttons.find((b) => /始终允许|Always allow/i.test(b)) || pending.buttons[0]);
      } else if (a === "n" || a === "no") {
        resolve(pending.buttons.find((b) => /不允许|拒绝|Don't allow|Deny|Reject|Decline/i.test(b)) || pending.buttons[pending.buttons.length - 1]);
      } else {
        resolve(pending.buttons.find((b) => /^(允许一次|允许|Allow once|Allow)$/i.test(b)) || pending.buttons[0]);
      }
    });
  });
}

async function executePrompt(opts, state, rl) {
  const savedUrl = getSavedUrl(state, opts.account);
  const isNewChat = opts.forceNew || !savedUrl;
  const targetUrl = !isNewChat ? savedUrl : `https://gemini.google.com/u/${opts.account}/app`;
  const approveMode = opts.alwaysAllow ? "always" : opts.yolo ? "once" : "none";
  const attachMention = !opts.noMention && Boolean(opts.server);

  const modelTag = opts.thinking && opts.mode !== "auto" ? `${opts.mode}/${opts.thinking}` : opts.mode;
  process.stderr.write(
    `[gdev u${opts.account}${attachMention ? ` ${opts.server}` : ""} ${modelTag}${isNewChat ? " new" : ""}] 正在调用 Gemini...\n`
  );
  let res = sendTurn({
    prompt: opts.prompt,
    targetUrl,
    account: opts.account,
    server: opts.server,
    attachMention,
    isNewChat,
    mode: opts.mode,
    thinking: opts.thinking,
    approveMode,
    timeoutSec: opts.timeoutSec,
  });
  const initialState = res.initialState;
  const totalApproved = [...(res.approvedTools || [])];

  while (res.pendingConfirm) {
    if (!rl) {
      console.error(
        "[gdev] Gemini 请求工具授权，但当前非交互模式；请加 -y / --yolo 重试，或在 Gemini 应用设置中将工具设为「始终允许」。"
      );
      console.error(res.pendingConfirm.prompt);
      process.exit(3);
    }
    const chosen = await askConfirmInteractive(rl, res.pendingConfirm);
    res = clickConfirmAndWait({
      buttonText: chosen,
      initialState,
      approveMode,
      timeoutSec: opts.timeoutSec,
    });
    if (res.approvedTools?.length) totalApproved.push(...res.approvedTools);
  }

  if (res.url && /\/app\/[a-z0-9]+/i.test(res.url)) {
    setSavedUrl(state, opts.account, res.url);
  }

  if (totalApproved.length) {
    process.stderr.write(`[gdev] 已确认工具调用 ${totalApproved.length} 次\n`);
  }
  if (res.timedOut) {
    console.error(`[gdev] 等待超时（>${opts.timeoutSec}s），当前对话链接: ${res.url}`);
    if (res.response) console.log(res.response);
    return false;
  }
  console.log("\n" + res.response + "\n");
  return true;
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  if (opts.help) {
    printHelp();
    return;
  }
  if (opts.closeOnly) {
    const r = closeSpace();
    console.log(r.closed ? "Closed gdev browser session." : "No active gdev browser session.");
    return;
  }

  const state = loadState();

  if (opts.listSessions) {
    console.log(formatRecentList(state));
    return;
  }

  function resolveResumeTarget(raw, fallbackAcc) {
    if (/^\d+$/.test(raw)) {
      const idx = Number(raw) - 1;
      const recent = Array.isArray(state.recent) ? state.recent : [];
      if (recent[idx]) return { account: recent[idx].account, chatId: recent[idx].chatId, url: recent[idx].url };
      return null;
    }
    return parseGeminiChatUrl(raw, fallbackAcc);
  }

  if (opts.resumeTarget) {
    const parsed = resolveResumeTarget(opts.resumeTarget, opts.account);
    if (!parsed) {
      console.error("Invalid Gemini chat URL, chat ID, or recent index. Run `gdev resume --list` to view saved sessions.");
      process.exit(2);
    }
    opts.account = parsed.account;
    opts.forceNew = false;
    setSavedUrl(state, parsed.account, parsed.url);
  }

  if (opts.openUrl) {
    const parsed = resolveResumeTarget(opts.openUrl, opts.account);
    if (!parsed) {
      console.error("Invalid Gemini chat URL or ID. Expected: https://gemini.google.com/u/<n>/app/<id> or <chat-id>");
      process.exit(2);
    }
    opts.account = parsed.account;
    opts.forceNew = false;
    setSavedUrl(state, parsed.account, parsed.url);
    if (!opts.prompt && !opts.resumeMode) {
      console.log(`Attached to Gemini chat (/u/${parsed.account}): ${parsed.url}`);
      return;
    }
  }

  // One-shot mode: reuse last conversation for this account by default unless -n / --new is passed
  if (opts.prompt) {
    const ok = await executePrompt(opts, state, null);
    process.exit(ok ? 0 : 1);
  }

  // Interactive REPL mode (like agy / codex): reuse last conversation for this account unless -n / --new
  const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
  let curState = state;
  if (opts.forceNew) {
    setSavedUrl(curState, opts.account, null);
  }

  const activeUrl = getSavedUrl(curState, opts.account);
  const modelDesc = opts.thinking && opts.mode !== "auto" ? `${opts.mode}/${opts.thinking}` : opts.mode;
  console.log(
    `gdev interactive mode (account: /u/${opts.account}, server: ${opts.noMention || !opts.server ? "off" : "@" + opts.server}, model: ${modelDesc}, yolo: ${opts.yolo ? "on" : "off"}, chat: ${activeUrl ? "resumed" : "new"})`
  );
  if (activeUrl) {
    console.log(`Resumed: ${activeUrl}`);
  }
  console.log(`Commands: /resume [url|id|#]  /sessions  /new  /u0  /u1  /server <name|off>  /model [model] [thinking]  /yolo  /url  /quit\n`);

  const askNext = () => {
    const mTag =
      opts.mode !== "keep"
        ? `:${opts.mode}${opts.thinking ? "/" + opts.thinking : ""}`
        : opts.thinking
        ? `:${opts.thinking}`
        : "";
    const label = `gdev [u${opts.account}${!opts.noMention && opts.server ? ":@" + opts.server : ""}${mTag}${opts.yolo ? ":yolo" : ""}] > `;
    rl.question(label, async (line) => {
      const text = line.trim();
      if (!text) return askNext();
      if (text === "/quit" || text === "/exit") {
        try { closeSpace(); } catch {}
        rl.close();
        return;
      }
      if (text === "/new") {
        setSavedUrl(curState, opts.account, null);
        console.log("Started fresh conversation.");
        return askNext();
      }
      if (text === "/sessions" || text === "/ls") {
        console.log(formatRecentList(curState));
        return askNext();
      }
      if (text === "/resume" || text.startsWith("/resume ") || text === "/open" || text.startsWith("/open ")) {
        const raw = text.replace(/^\/(resume|open)/, "").trim();
        if (!raw) {
          console.log(formatRecentList(curState));
          console.log("Usage: /resume <url|chat-id|#>  (e.g. /resume 3671dbfc2f7075bd or /resume 1)");
          return askNext();
        }
        const parsed = resolveResumeTarget(raw, opts.account);
        if (!parsed) {
          console.log("Usage: /resume https://gemini.google.com/u/1/app/<chat-id>  或  /resume <chat-id>  或  /resume <#>");
          return askNext();
        }
        opts.account = parsed.account;
        setSavedUrl(curState, parsed.account, parsed.url);
        console.log(`Resumed (/u/${parsed.account}): ${parsed.url}`);
        return askNext();
      }
      if (text === "/u0" || text === "/u1" || text.startsWith("/u ")) {
        const nextAcc = text === "/u0" ? "0" : text === "/u1" ? "1" : text.slice(3).trim();
        opts.account = nextAcc;
        const reused = getSavedUrl(curState, opts.account);
        console.log(`Switched to Google account /u/${opts.account} (${reused ? "resumed last chat" : "new chat"}).`);
        return askNext();
      }
      if (text.startsWith("/server")) {
        const val = text.slice("/server".length).trim();
        if (!val || val === "off") {
          opts.noMention = true;
          console.log("Disabled @server mention.");
        } else {
          opts.server = val;
          opts.noMention = false;
          console.log(`Using @${opts.server}.`);
        }
        return askNext();
      }
      if (text === "/model" || text.startsWith("/model ") || text === "/mode" || text.startsWith("/mode ")) {
        const arg = text.replace(/^\/model|^\/mode/, "").trim();
        const parsed = parseModelCommand(arg, opts.mode, opts.thinking);
        if (parsed.showOnly) {
          console.log(
            `Current model: ${opts.mode}, thinking: ${opts.thinking || "default"}, server: ${opts.noMention || !opts.server ? "off" : "@" + opts.server}\n` +
              `Usage: /model auto | /model helium | /model neon [low|medium|high] | /model carbon [low|medium|high] | /model low|medium|high | /model keep`
          );
          return askNext();
        }
        if (parsed.error) {
          console.log(parsed.error);
          return askNext();
        }
        opts.mode = parsed.mode;
        opts.thinking = parsed.thinking;
        console.log(`Model: ${opts.mode}, thinking: ${opts.thinking || "default"}`);
        if (parsed.thinkingOnly && opts.mode === "auto") {
          console.log("Note: 'auto' mode hides manual thinking level in Gemini UI; e.g. use '/model neon high' or '/model carbon high'.");
        }
        return askNext();
      }
      if (text === "/yolo") {
        opts.yolo = !opts.yolo;
        console.log(`Auto-approve tool calls: ${opts.yolo ? "ON" : "OFF"}`);
        return askNext();
      }
      if (text === "/url") {
        console.log(getSavedUrl(curState, opts.account) || `https://gemini.google.com/u/${opts.account}/app (new)`);
        return askNext();
      }

      try {
        opts.prompt = text;
        opts.forceNew = !getSavedUrl(curState, opts.account);
        await executePrompt(opts, curState, rl);
      } catch (e) {
        console.error("[gdev error]", e instanceof Error ? e.message : String(e));
      }
      askNext();
    });
  };
  askNext();
}

main().catch((e) => {
  console.error("[gdev fatal]", e instanceof Error ? e.message : String(e));
  process.exit(1);
});
