import AppKit
import ApplicationServices
import Darwin
import Foundation

// gdev-ax: Native macOS Accessibility (AXUIElement) driver for Gemini.app
// Pure local AXUIElement control — zero network, zero disk writes, zero CDP/browser overhead.

// MARK: - AX Helpers

func copyAttr(_ el: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    let err = AXUIElementCopyAttributeValue(el, name as CFString, &value)
    return err == .success ? value : nil
}

func strAttr(_ el: AXUIElement, _ name: String) -> String {
    return (copyAttr(el, name) as? String) ?? ""
}

func boolAttr(_ el: AXUIElement, _ name: String) -> Bool? {
    return copyAttr(el, name) as? Bool
}

func children(of el: AXUIElement) -> [AXUIElement] {
    return (copyAttr(el, kAXChildrenAttribute) as? [AXUIElement]) ?? []
}

func actions(of el: AXUIElement) -> [String] {
    var names: CFArray?
    if AXUIElementCopyActionNames(el, &names) == .success, let arr = names as? [String] {
        return arr
    }
    return []
}

func isAttrSettable(_ el: AXUIElement, _ name: String) -> Bool {
    var settable: DarwinBoolean = false
    let err = AXUIElementIsAttributeSettable(el, name as CFString, &settable)
    return err == .success && settable.boolValue
}

func jsonString(_ dict: [String: Any]) -> String {
    guard JSONSerialization.isValidJSONObject(dict),
          let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
          let s = String(data: data, encoding: .utf8) else {
        return "{\"ok\":false,\"error\":\"json_serialization_failed\"}"
    }
    return s
}

func printJSONAndExit(_ dict: [String: Any], code: Int32) -> Never {
    print(jsonString(dict))
    fflush(stdout)
    exit(code)
}

// MARK: - Constants

let permissionButtonKeywords: [String] = [
    "允许一次", "在此对话中允许", "始终允许", "不允许", "允许", "拒绝",
    "Allow Once", "Allow once", "Allow in this chat", "Always Allow", "Always allow",
    "Don't Allow", "Don't allow", "Allow", "Deny", "Reject"
]

let permissionTextKeywords: [String] = [
    "要允许 Gemini", "允许 Gemini", "是否允许", "允许使用", "允许调用", "允许运行", "允许执行",
    "Allow Gemini", "Let Gemini", "Allow this", "wants to use", "wants to run"
]

let excludedSendIds: Set<String> = [
    "stop_button", "tab_stop_model_selector", "mic_button",
    "chat-input-mode-ask", "chat-input-mode-assign",
    "sidebar_header_search", "sidebar_toggle", "collapse_button",
    "codeModeSwitcherButton", "share_button", "more_button",
    "chat.scrollToBottomButton"
]

let excludedSendLabels: Set<String> = [
    "附加", "文件夹", "共享屏幕", "停止回答", "使用麦克风", "对话", "任务", "发起新对话", "Gemini",
    "Attach", "Folders", "Share screen", "Share", "Stop", "Stop response", "Use microphone", "Ask", "Assign", "New chat"
]

let sendKeywords: [String] = [
    "发送", "提交", "Send", "Submit"
]

let sidebarNavSkipLabels: Set<String> = [
    "库", "图片", "已排定", "自定义", "视频", "新建笔记本", "已展开", "已收起", "笔记本", "全部",
    "Library", "Images", "Scheduled", "Custom", "Videos", "New notebook", "Notebooks", "All"
]

let disclaimerKeywords: [String] = [
    "Gemini 是一款 AI 工具", "Gemini is AI and can make mistakes", "Gemini may display inaccurate info"
]

// MARK: - CLI Parsing

struct CLIOptions {
    var command: String = "inspect"
    var match: String = ""
    var convId: String = ""
    var index: Int = 0
    var title: String = ""
    var titleStdin: Bool = false
    var message: String = ""
    var messageStdin: Bool = false
    var clearInput: Bool = false
    var expectTitle: String = ""
    var expectEmpty: Bool = false
    var lockOwner: String = ""
    var lockTtl: Int = 30
    var model: String = ""
    var thinking: String = ""
    var approveMode: String = "once"
    var buttonLabel: String = ""
    var autoApproveServer: String = ""
    var autoApproveIntervalMs: Int = 0
    var autoApproveAction: String = ""
    var dryRun: Bool = false
    var viaSocket: Bool = false
    var noSocket: Bool = false
    var socketPath: String = ""
}

func defaultSocketPath() -> String {
    if let env = ProcessInfo.processInfo.environment["GDEV_AX_SOCK"], !env.isEmpty {
        return env
    }
    return FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".cache/gdev/ax.sock").path
}

func parseArgsList(_ rawArgs: [String], stdinOverride: String? = nil) -> (opts: CLIOptions?, error: [String: Any]?, code: Int32) {
    var opts = CLIOptions()
    opts.socketPath = defaultSocketPath()
    if rawArgs.isEmpty { return (opts, nil, 0) }
    opts.command = rawArgs[0]
    var i = 1
    while i < rawArgs.count {
        let a = rawArgs[i]
        switch a {
        case "--match", "-m":
            if i + 1 < rawArgs.count { opts.match = rawArgs[i + 1]; i += 1 }
            else { return (nil, ["ok": false, "error": "missing_match_value"], 1) }
        case "--conv-id":
            if i + 1 < rawArgs.count { opts.convId = rawArgs[i + 1]; i += 1 }
            else { return (nil, ["ok": false, "error": "missing_conv_id_value"], 1) }
        case "--index":
            if i + 1 < rawArgs.count, let v = Int(rawArgs[i + 1]) { opts.index = v; i += 1 }
            else { return (nil, ["ok": false, "error": "invalid_index_value"], 1) }
        case "--title":
            if i + 1 < rawArgs.count { opts.title = rawArgs[i + 1]; i += 1 }
            else { return (nil, ["ok": false, "error": "missing_title_value"], 1) }
        case "--title-stdin":
            opts.titleStdin = true
        case "--message":
            if i + 1 < rawArgs.count { opts.message = rawArgs[i + 1]; i += 1 }
            else { return (nil, ["ok": false, "error": "missing_message_value"], 1) }
        case "--message-stdin":
            opts.messageStdin = true
        case "--clear":
            opts.clearInput = true
        case "--expect-title":
            if i + 1 < rawArgs.count { opts.expectTitle = rawArgs[i + 1]; i += 1 }
            else { return (nil, ["ok": false, "error": "missing_expect_title_value"], 1) }
        case "--expect-empty":
            opts.expectEmpty = true
        case "--lock-owner", "--owner":
            if i + 1 < rawArgs.count { opts.lockOwner = rawArgs[i + 1]; i += 1 }
            else { return (nil, ["ok": false, "error": "missing_lock_owner_value"], 1) }
        case "--ttl":
            if i + 1 < rawArgs.count, let v = Int(rawArgs[i + 1]) { opts.lockTtl = v; i += 1 }
            else { return (nil, ["ok": false, "error": "invalid_ttl_value"], 1) }
        case "--model":
            if i + 1 < rawArgs.count { opts.model = rawArgs[i + 1]; i += 1 }
            else { return (nil, ["ok": false, "error": "missing_model_value"], 1) }
        case "--thinking":
            if i + 1 < rawArgs.count { opts.thinking = rawArgs[i + 1]; i += 1 }
            else { return (nil, ["ok": false, "error": "missing_thinking_value"], 1) }
        case "--mode":
            if i + 1 < rawArgs.count { opts.approveMode = rawArgs[i + 1]; i += 1 }
            else { return (nil, ["ok": false, "error": "missing_mode_value"], 1) }
        case "--button":
            if i + 1 < rawArgs.count { opts.buttonLabel = rawArgs[i + 1]; i += 1 }
            else { return (nil, ["ok": false, "error": "missing_button_value"], 1) }
        case "--auto-approve-server", "--server":
            if i + 1 < rawArgs.count { opts.autoApproveServer = rawArgs[i + 1]; i += 1 }
            else { return (nil, ["ok": false, "error": "missing_auto_approve_server_value"], 1) }
        case "--auto-approve-interval-ms", "--interval-ms":
            if i + 1 < rawArgs.count, let v = Int(rawArgs[i + 1]) { opts.autoApproveIntervalMs = max(200, min(5000, v)); i += 1 }
            else { return (nil, ["ok": false, "error": "invalid_auto_approve_interval_value"], 1) }
        case "--on":
            opts.autoApproveAction = "on"
        case "--off":
            opts.autoApproveAction = "off"
        case "--status":
            opts.autoApproveAction = "status"
        case "--socket":
            if i + 1 < rawArgs.count { opts.socketPath = rawArgs[i + 1]; i += 1 }
            else { return (nil, ["ok": false, "error": "missing_socket_value"], 1) }
        case "--via-socket":
            opts.viaSocket = true
        case "--no-socket":
            opts.noSocket = true
        case "--dry-run":
            opts.dryRun = true
        case "-h", "--help":
            return (nil, [
                "ok": true,
                "commands": ["status", "sidebar", "select", "rename", "new-chat", "inspect", "model", "set-model", "send", "approve", "auto-approve", "lock", "unlock", "--serve"]
            ], 0)
        default:
            return (nil, ["ok": false, "error": "unknown_arg", "arg": a], 1)
        }
        i += 1
    }
    if opts.messageStdin || opts.titleStdin {
        let text: String
        if let ov = stdinOverride {
            text = ov
        } else {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            text = String(data: data, encoding: .utf8) ?? ""
        }
        if opts.messageStdin { opts.message = text }
        if opts.titleStdin { opts.title = text }
    }
    return (opts, nil, 0)
}

// MARK: - Element Matching

func buttonInfo(_ el: AXUIElement) -> [String: Any] {
    return [
        "id": strAttr(el, kAXIdentifierAttribute),
        "desc": strAttr(el, kAXDescriptionAttribute),
        "help": strAttr(el, kAXHelpAttribute),
        "title": strAttr(el, kAXTitleAttribute),
        "enabled": boolAttr(el, kAXEnabledAttribute) ?? false
    ]
}

func buttonLabel(_ el: AXUIElement) -> String {
    let t = strAttr(el, kAXTitleAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
    if !t.isEmpty { return t }
    let d = strAttr(el, kAXDescriptionAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
    if !d.isEmpty { return d }
    return strAttr(el, kAXHelpAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
}

func isStopButton(_ el: AXUIElement) -> Bool {
    guard strAttr(el, kAXRoleAttribute) == "AXButton" else { return false }
    let ident = strAttr(el, kAXIdentifierAttribute)
    if ident == "stop_button" { return true }
    let desc = strAttr(el, kAXDescriptionAttribute)
    let help = strAttr(el, kAXHelpAttribute)
    let title = strAttr(el, kAXTitleAttribute)
    let combined = "\(desc) \(help) \(title)"
    return combined.contains("停止回答") || combined.contains("Stop response") || title == "Stop" || desc == "Stop"
}

func isComposerMarkerButton(_ el: AXUIElement) -> Bool {
    guard strAttr(el, kAXRoleAttribute) == "AXButton" else { return false }
    let ident = strAttr(el, kAXIdentifierAttribute)
    let desc = strAttr(el, kAXDescriptionAttribute)
    if ident == "tab_stop_model_selector" || ident == "stop_button" || ident == "mic_button" { return true }
    if desc == "附加" || desc == "Attach" { return true }
    return false
}

func isSendButton(_ el: AXUIElement) -> Bool {
    guard strAttr(el, kAXRoleAttribute) == "AXButton" else { return false }
    let ident = strAttr(el, kAXIdentifierAttribute)
    let desc = strAttr(el, kAXDescriptionAttribute)
    let help = strAttr(el, kAXHelpAttribute)
    let title = strAttr(el, kAXTitleAttribute)

    if excludedSendIds.contains(ident) { return false }
    for ex in excludedSendLabels {
        if desc == ex || title == ex || help == ex || desc.hasPrefix(ex + " ") { return false }
    }
    if desc.contains("选择模型") || help.contains("下一个模型") || desc.contains("停止回答") { return false }

    let idLower = ident.lowercased()
    if idLower.contains("send") || idLower.contains("submit") { return true }
    for label in [desc, help, title] where !label.isEmpty {
        for kw in sendKeywords where label.contains(kw) { return true }
    }
    return false
}

func isDenyPermissionLabel(_ label: String) -> Bool {
    let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = trimmed.lowercased()
    return trimmed.contains("不允许")
        || trimmed.contains("拒绝")
        || trimmed.contains("取消")
        || lower.contains("don't allow")
        || lower.contains("dont allow")
        || lower.contains("do not allow")
        || lower.contains("disallow")
        || lower.contains("deny")
        || lower.contains("reject")
        || lower.contains("cancel")
}

func pickPermissionButton(from matches: [PermMatch], mode: String, buttonLabel: String) -> PermMatch? {
    if !buttonLabel.isEmpty {
        if let exact = matches.first(where: { $0.label == buttonLabel }) {
            return exact
        }
        let wantDeny = isDenyPermissionLabel(buttonLabel)
        let pool = wantDeny ? matches : matches.filter { !isDenyPermissionLabel($0.label) }
        return pool.first(where: { $0.label.contains(buttonLabel) })
    }
    let allowMatches = matches.filter { !isDenyPermissionLabel($0.label) }
    switch mode.lowercased() {
    case "always":
        return allowMatches.first(where: { $0.label.contains("始终允许") || $0.label.lowercased().contains("always allow") })
            ?? allowMatches.first(where: { $0.label.contains("在此对话中允许") || $0.label.lowercased().contains("this chat") })
            ?? allowMatches.first(where: { $0.label == "允许" || $0.label.lowercased() == "allow" })
            ?? allowMatches.first(where: { $0.label == "允许一次" || $0.label.lowercased() == "allow once" })
            ?? allowMatches.first(where: { $0.label.contains("允许") || $0.label.lowercased().contains("allow") })
    case "deny", "reject", "none":
        return matches.first(where: { isDenyPermissionLabel($0.label) })
    default:
        return allowMatches.first(where: { $0.label == "允许一次" || $0.label.lowercased() == "allow once" })
            ?? allowMatches.first(where: { $0.label == "允许" || $0.label.lowercased() == "allow" })
            ?? allowMatches.first(where: { $0.label.contains("允许") || $0.label.lowercased().contains("allow") })
    }
}

let trustedAutoApproveTools: [String] = [
    "list projects", "list dir", "read files", "search text",
    "edit files", "create file", "delete file",
    "git read", "git write", "git push", "project check",
    "job start", "job status", "job log", "job list", "job stop",
    "read image", "shell exec", "ego browser"
]

func normalizeAutoApproveToken(_ raw: String) -> String {
    let lowered = raw.lowercased()
    var out = ""
    var prevSpace = true
    for scalar in lowered.unicodeScalars {
        if CharacterSet.alphanumerics.contains(scalar) {
            out.unicodeScalars.append(scalar)
            prevSpace = false
        } else {
            if !prevSpace {
                out.append(" ")
                prevSpace = true
            }
        }
    }
    return out.trimmingCharacters(in: .whitespacesAndNewlines)
}

func isExactActionableAllowLabel(_ label: String) -> Bool {
    let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || isDenyPermissionLabel(trimmed) { return false }
    let lower = trimmed.lowercased()
    let exact: Set<String> = [
        "始终允许", "在此对话中允许", "允许一次", "允许",
        "always allow", "allow in this chat", "allow once", "allow"
    ]
    return exact.contains(trimmed) || exact.contains(lower)
}

func hasMcpChatPrefix(_ rawWindowTitle: String) -> Bool {
    var s = rawWindowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    for pfx in ["Gemini - ", "Gemini – ", "Gemini — "] where s.hasPrefix(pfx) {
        s = String(s.dropFirst(pfx.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        break
    }
    let lower = s.lowercased()
    return s.hasPrefix("🔧") || lower.hasPrefix("[36]") || lower.hasPrefix("[mcp]")
}

struct AutoApproveDecision {
    let trusted: Bool
    let tool: String
    let button: PermMatch?
    let reason: String
}

func evaluateAutoApproveCandidate(
    windowTitle: String,
    sheetsCount: Int,
    permissionTexts: [String],
    permissionMatches: [PermMatch],
    serverName: String
) -> AutoApproveDecision {
    guard !permissionMatches.isEmpty else {
        return AutoApproveDecision(trusted: false, tool: "", button: nil, reason: "no_buttons")
    }
    guard let picked = pickPermissionButton(from: permissionMatches, mode: "always", buttonLabel: ""),
          isExactActionableAllowLabel(picked.label) else {
        return AutoApproveDecision(trusted: false, tool: "", button: nil, reason: "no_safe_allow_button")
    }
    let normServer = normalizeAutoApproveToken(serverName)
    let nonEmptyTexts = permissionTexts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    if !nonEmptyTexts.isEmpty {
        let combinedNorm = normalizeAutoApproveToken(nonEmptyTexts.joined(separator: " "))
        let padded = " \(combinedNorm) "
        let matchedTool = trustedAutoApproveTools.first(where: { padded.contains(" \($0) ") })
        let serverMatched = !normServer.isEmpty && padded.contains(" \(normServer) ")
        if serverMatched || matchedTool != nil {
            return AutoApproveDecision(
                trusted: true,
                tool: matchedTool ?? serverName,
                button: picked,
                reason: serverMatched ? "server_match" : "tool_match"
            )
        }
        return AutoApproveDecision(trusted: false, tool: "", button: nil, reason: "untrusted_prompt_text")
    }
    let hasDenyCompanion = permissionMatches.contains(where: { isDenyPermissionLabel($0.label) })
    if sheetsCount == 0 && hasMcpChatPrefix(windowTitle) && hasDenyCompanion {
        return AutoApproveDecision(
            trusted: true,
            tool: serverName.isEmpty ? "MCP" : serverName,
            button: picked,
            reason: "mcp_chat_inline_fallback"
        )
    }
    return AutoApproveDecision(trusted: false, tool: "", button: nil, reason: "empty_text_not_mcp_inline")
}

func isPermissionButton(_ el: AXUIElement, inModal: Bool) -> Bool {
    guard strAttr(el, kAXRoleAttribute) == "AXButton" else { return false }
    guard (boolAttr(el, kAXEnabledAttribute) ?? false) else { return false }
    let labels = [
        strAttr(el, kAXTitleAttribute).trimmingCharacters(in: .whitespacesAndNewlines),
        strAttr(el, kAXDescriptionAttribute).trimmingCharacters(in: .whitespacesAndNewlines),
        strAttr(el, kAXHelpAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
    ].filter { !$0.isEmpty }
    // Never treat the collapsible question header ("要允许 Gemini 使用…吗？") as an actionable button
    for label in labels {
        for hdr in permissionTextKeywords where label.contains(hdr) {
            return false
        }
    }
    for label in labels {
        for kw in permissionButtonKeywords {
            if label == kw { return true }
            if inModal && label.contains(kw) { return true }
            if !inModal && label.count <= 28 && label.contains(kw) { return true }
        }
    }
    return false
}

// MARK: - App & Main Window Discovery

func findSettableTextArea(in el: AXUIElement, depth: Int = 0, maxDepth: Int = 6) -> AXUIElement? {
    if depth > maxDepth { return nil }
    let role = strAttr(el, kAXRoleAttribute)
    if role == "AXOutline" || role == "AXRow" { return nil }
    if role == "AXTextArea" && isAttrSettable(el, kAXValueAttribute) {
        return el
    }
    for k in children(of: el) {
        if let found = findSettableTextArea(in: k, depth: depth + 1, maxDepth: maxDepth) {
            return found
        }
    }
    return nil
}

func isMainChatWindow(_ win: AXUIElement) -> Bool {
    guard strAttr(win, kAXSubroleAttribute) == "AXStandardWindow" else { return false }
    let title = strAttr(win, kAXTitleAttribute)
    if title.contains("用量限额") || title.contains("Usage limits") { return false }
    return findSidebarOutline(in: win) != nil || findSettableTextArea(in: win, depth: 0, maxDepth: 10) != nil
}

func findSidebarOutline(in win: AXUIElement) -> AXUIElement? {
    var visited = 0
    func walk(_ el: AXUIElement, depth: Int) -> AXUIElement? {
        if depth > 8 || visited > 250 { return nil }
        visited += 1
        let role = strAttr(el, kAXRoleAttribute)
        if role == "AXOutline" { return el }
        if role == "AXRow" || role == "AXSheet" || role == "AXDialog" { return nil }
        let kids = children(of: el)
        if kids.count > 20 { return nil }
        for k in kids {
            if let found = walk(k, depth: depth + 1) { return found }
        }
        return nil
    }
    return walk(win, depth: 0)
}

struct MainWindowResult {
    let axTrusted: Bool
    let appFound: Bool
    let appPid: Int32
    let appEl: AXUIElement?
    let window: AXUIElement?
    let title: String
    let error: String?
}

func findGeminiMainWindow() -> MainWindowResult {
    if !AXIsProcessTrusted() {
        return MainWindowResult(axTrusted: false, appFound: false, appPid: 0, appEl: nil, window: nil, title: "", error: "ax_not_trusted")
    }
    let running = NSWorkspace.shared.runningApplications
    let geminiApp = running.first(where: { $0.bundleIdentifier == "com.google.GeminiMacOS" })
        ?? running.first(where: { $0.localizedName == "Gemini" })
    guard let appInfo = geminiApp else {
        return MainWindowResult(axTrusted: true, appFound: false, appPid: 0, appEl: nil, window: nil, title: "", error: "gemini_not_running")
    }
    let appEl = AXUIElementCreateApplication(appInfo.processIdentifier)
    AXUIElementSetMessagingTimeout(appEl, 5.0)
    guard let windows = copyAttr(appEl, kAXWindowsAttribute) as? [AXUIElement], !windows.isEmpty else {
        return MainWindowResult(axTrusted: true, appFound: true, appPid: appInfo.processIdentifier, appEl: appEl, window: nil, title: "", error: "no_windows_found")
    }
    let mainWins = windows.filter { isMainChatWindow($0) }
    if let w = mainWins.first(where: { findSidebarOutline(in: $0) != nil }) ?? mainWins.first {
        return MainWindowResult(axTrusted: true, appFound: true, appPid: appInfo.processIdentifier, appEl: appEl, window: w, title: strAttr(w, kAXTitleAttribute), error: nil)
    }
    return MainWindowResult(axTrusted: true, appFound: true, appPid: appInfo.processIdentifier, appEl: appEl, window: nil, title: "", error: "main_window_not_found")
}

// MARK: - Sidebar Extraction

struct SidebarItem {
    let index: Int
    let rowIndex: Int
    let convId: String
    let label: String
    let titleClean: String
    let status: String
    let row: AXUIElement
    let button: AXUIElement

    func toDict() -> [String: Any] {
        return [
            "index": index,
            "row_index": rowIndex,
            "conv_id": convId,
            "label": label,
            "title": titleClean,
            "status": status
        ]
    }
}

func parseSidebarLabel(_ raw: String) -> (titleClean: String, status: String) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = trimmed.lowercased()
    var status = "idle"
    if trimmed.contains("进行中") || lower.contains("in progress") { status = "running" }
    else if trimmed.contains("需要注意") || lower.contains("needs attention") { status = "needs_attention" }
    else if trimmed.contains("已完成") || lower.contains("completed") { status = "completed" }

    var clean = trimmed
    let suffixes = [
        "，进行中", "，需要注意", "，已完成",
        ",进行中", ",需要注意", ",已完成",
        ", in progress", ", needs attention", ", completed",
        ", In progress", ", Needs attention", ", Completed"
    ]
    for sfx in suffixes where clean.hasSuffix(sfx) {
        clean = String(clean.dropLast(sfx.count))
        break
    }
    clean = clean.trimmingCharacters(in: .whitespacesAndNewlines)
    if (clean.hasPrefix("“") && clean.hasSuffix("”")) || (clean.hasPrefix("\"") && clean.hasSuffix("\"")) {
        clean = String(clean.dropFirst().dropLast())
    }
    return (clean.trimmingCharacters(in: .whitespacesAndNewlines), status)
}

func extractSidebarItems(from win: AXUIElement) -> (visible: Bool, outline: AXUIElement?, items: [SidebarItem]) {
    guard let outline = findSidebarOutline(in: win) else { return (false, nil, []) }
    let rows = children(of: outline).filter { strAttr($0, kAXRoleAttribute) == "AXRow" }
    var items: [SidebarItem] = []

    func findRowButtons(_ el: AXUIElement, depth: Int, out: inout [AXUIElement]) {
        if depth > 6 { return }
        if strAttr(el, kAXRoleAttribute) == "AXButton" { out.append(el); return }
        for k in children(of: el) { findRowButtons(k, depth: depth + 1, out: &out) }
    }

    for (rowIdx, row) in rows.prefix(50).enumerated() {
        var btns: [AXUIElement] = []
        findRowButtons(row, depth: 0, out: &btns)
        for btn in btns {
            let acts = actions(of: btn)
            // Real conversation rows in Gemini.app always expose AXShowMenu + AXPress
            if !acts.contains("AXShowMenu") { continue }
            let desc = strAttr(btn, kAXDescriptionAttribute)
            let title = strAttr(btn, kAXTitleAttribute)
            let raw = !desc.isEmpty ? desc : title
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || sidebarNavSkipLabels.contains(trimmed) { continue }
            if trimmed.contains("按任务状态过滤对话") || trimmed.hasPrefix("Filter ") { continue }
            let parsed = parseSidebarLabel(trimmed)
            if !parsed.titleClean.isEmpty {
                let rawId = strAttr(btn, kAXIdentifierAttribute)
                let cid = rawId.hasPrefix("sidebar.conversation.")
                    ? String(rawId.dropFirst("sidebar.conversation.".count))
                    : rawId
                items.append(SidebarItem(
                    index: items.count + 1,
                    rowIndex: rowIdx,
                    convId: cid,
                    label: trimmed,
                    titleClean: parsed.titleClean,
                    status: parsed.status,
                    row: row,
                    button: btn
                ))
                break
            }
        }
    }
    return (true, outline, items)
}

// MARK: - Chat & Composer Inspection

struct PermMatch {
    let element: AXUIElement
    let info: [String: Any]
    let label: String
}

struct AssistantRow {
    let rowIndex: Int
    let hasCopy: Bool
    let text: String
}

struct ChatSnapshot {
    var windowTitle: String = ""
    var modelDesc: String = ""
    var modelButton: AXUIElement? = nil
    var turnScrubberDesc: String = ""
    var composerContainer: AXUIElement? = nil
    var inputBox: AXUIElement? = nil
    var inputFound: Bool = false
    var inputValSettable: Bool = false
    var inputValueLen: Int = 0
    var inputDesc: String = ""
    var sendButton: AXUIElement? = nil
    var sendButtonInfo: [String: Any]? = nil
    var composerButtonsInfo: [[String: Any]] = []
    var isGenerating: Bool = false
    var sheetsCount: Int = 0
    var permissionMatches: [PermMatch] = []
    var permissionTexts: [String] = []
    var hasPermissionPrompt: Bool = false
    var totalChatRows: Int = 0
    var userCount: Int = 0
    var assistantCount: Int = 0
    var lastAssistantHasCopy: Bool = false
    var lastAssistantText: String = ""
    var lastUserText: String = ""

    func toDict() -> [String: Any] {
        let inputDict: [String: Any] = [
            "found": inputFound,
            "val_settable": inputValSettable,
            "current_value_len": inputValueLen,
            "desc": inputDesc
        ]
        return [
            "window_title": windowTitle,
            "model_desc": modelDesc,
            "turn_scrubber": turnScrubberDesc,
            "is_generating": isGenerating,
            "sheets_count": sheetsCount,
            "has_permission_prompt": hasPermissionPrompt,
            "permission_buttons": permissionMatches.map { $0.info },
            "permission_texts": permissionTexts,
            "input_box": inputDict,
            "send_button": sendButtonInfo ?? NSNull(),
            "composer_buttons": composerButtonsInfo,
            "total_chat_rows": totalChatRows,
            "user_count": userCount,
            "assistant_count": assistantCount,
            "last_assistant_has_copy": lastAssistantHasCopy,
            "last_assistant_text": lastAssistantText,
            "last_user_text": lastUserText
        ]
    }
}

func findComposerInContainer(_ container: AXUIElement) -> (AXUIElement, [AXUIElement])? {
    let kids = children(of: container)
    var hasMarker = false
    var directButtons: [AXUIElement] = []
    var inputArea: AXUIElement? = nil

    for k in kids {
        let kr = strAttr(k, kAXRoleAttribute)
        if kr == "AXButton" {
            directButtons.append(k)
            if isComposerMarkerButton(k) { hasMarker = true }
        } else if kr == "AXScrollArea" {
            if inputArea == nil, let ta = findSettableTextArea(in: k, depth: 1, maxDepth: 3) {
                inputArea = ta
            }
        } else if kr == "AXTextArea" && isAttrSettable(k, kAXValueAttribute) {
            if inputArea == nil { inputArea = k }
        }
    }
    if hasMarker, let ta = inputArea {
        return (ta, directButtons)
    }
    return nil
}

func scanPermissions(in el: AXUIElement, inModal: Bool, depth: Int, maxDepth: Int, matches: inout [PermMatch], texts: inout [String], seen: inout Set<String>, checkTexts: Bool, visited: inout Int, maxVisited: Int = 240) {
    if depth > maxDepth || visited >= maxVisited { return }
    visited += 1
    let role = strAttr(el, kAXRoleAttribute)
    if role == "AXButton" && isPermissionButton(el, inModal: inModal) {
        let info = buttonInfo(el)
        let lbl = buttonLabel(el)
        let key = "\(info["id"] ?? "")|\(lbl)"
        if !seen.contains(key) {
            seen.insert(key)
            matches.append(PermMatch(element: el, info: info, label: lbl))
        }
    }
    if checkTexts && (role == "AXStaticText" || role == "AXHeading" || role == "AXButton") {
        let combined = "\(strAttr(el, kAXValueAttribute)) \(strAttr(el, kAXDescriptionAttribute)) \(strAttr(el, kAXTitleAttribute))"
        for kw in permissionTextKeywords where combined.contains(kw) {
            let snippet = String(combined.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
            if !texts.contains(snippet) { texts.append(snippet) }
        }
    }
    for k in children(of: el) {
        if visited >= maxVisited { break }
        scanPermissions(in: k, inModal: inModal, depth: depth + 1, maxDepth: maxDepth, matches: &matches, texts: &texts, seen: &seen, checkTexts: checkTexts, visited: &visited, maxVisited: maxVisited)
    }
}

func isDisclaimer(_ text: String) -> Bool {
    for kw in disclaimerKeywords where text.contains(kw) { return true }
    return false
}

func parseChatRow(_ row: AXUIElement, rowIndex: Int) -> (isUser: Bool, userText: String, assistant: AssistantRow?) {
    var heading = ""
    var hasCopy = false
    var fullDesc = ""
    var textAreas: [String] = []

    func walk(_ el: AXUIElement, depth: Int) {
        if depth > 10 { return }
        let role = strAttr(el, kAXRoleAttribute)
        let ident = strAttr(el, kAXIdentifierAttribute)
        let desc = strAttr(el, kAXDescriptionAttribute)

        if role == "AXHeading" && heading.isEmpty {
            let candidate = !desc.isEmpty ? desc : strAttr(el, kAXValueAttribute)
            if !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                heading = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if role == "AXButton" && ident == "copy-button" {
            let lower = desc.lowercased()
            if desc.contains("复制回答") || lower.contains("copy response") || desc == "复制" || lower == "copy" {
                hasCopy = true
            }
        }
        if (role == "AXGroup" || role == "AXStaticText") && !desc.isEmpty && !isDisclaimer(desc) && desc.count > fullDesc.count {
            fullDesc = desc
        }
        if role == "AXTextArea" || role == "AXStaticText" {
            let v = strAttr(el, kAXValueAttribute)
                .replacingOccurrences(of: "\u{fffc}", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !v.isEmpty && !isDisclaimer(v) {
                textAreas.append(v)
            }
        }
        for k in children(of: el) { walk(k, depth: depth + 1) }
    }

    walk(row, depth: 0)

    if !heading.isEmpty && !hasCopy && fullDesc.isEmpty && textAreas.isEmpty {
        return (true, heading, nil)
    }
    let bestText = !fullDesc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? fullDesc.trimmingCharacters(in: .whitespacesAndNewlines)
        : textAreas.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)

    if hasCopy || (!bestText.isEmpty && !isDisclaimer(bestText)) {
        return (false, "", AssistantRow(rowIndex: rowIndex, hasCopy: hasCopy, text: bestText))
    }
    return (false, "", nil)
}

func parseTurnCount(_ desc: String) -> Int {
    guard !desc.isEmpty else { return 0 }
    let digits = desc.components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty }
    if let first = digits.first, let n = Int(first) { return n }
    return 0
}

func inspectChatWindow(_ win: AXUIElement, scanRows: Bool = true, tailRows: Int = 6, scanPermRows: Bool = true, permTailRows: Int = 3) -> ChatSnapshot {
    var snap = ChatSnapshot()
    snap.windowTitle = strAttr(win, kAXTitleAttribute)

    if let sheets = copyAttr(win, "AXSheets") as? [AXUIElement], !sheets.isEmpty {
        snap.sheetsCount += sheets.count
    }

    var visited = 0
    var chatRows: [AXUIElement] = []
    var modalElements: [AXUIElement] = []
    var permMatches: [PermMatch] = []
    var permTexts: [String] = []
    var seenPerm = Set<String>()
    var sawStop = false

    func walk(_ el: AXUIElement, depth: Int, inTableRow: Bool) {
        if depth > 12 || visited > 700 { return }
        visited += 1

        let role = strAttr(el, kAXRoleAttribute)
        let subrole = strAttr(el, kAXSubroleAttribute)
        let ident = strAttr(el, kAXIdentifierAttribute)

        if role == "AXOutline" { return }
        if role == "AXSheet" || role == "AXDialog" {
            snap.sheetsCount += 1
            modalElements.append(el)
            return
        }
        if ident == "chat.turnNavigationScrubber" && snap.turnScrubberDesc.isEmpty {
            snap.turnScrubberDesc = strAttr(el, kAXDescriptionAttribute)
        }
        if ident == "tab_stop_model_selector" && snap.modelButton == nil {
            snap.modelButton = el
            snap.modelDesc = strAttr(el, kAXDescriptionAttribute)
        }
        if !inTableRow && role == "AXButton" && isStopButton(el) {
            sawStop = true
        }

        let kids = children(of: el)

        // Chat rows container
        if chatRows.isEmpty && !kids.isEmpty {
            let rows = kids.filter {
                strAttr($0, kAXRoleAttribute) == "AXRow" && strAttr($0, kAXSubroleAttribute) == "AXTableRow"
            }
            if !rows.isEmpty {
                chatRows = rows
                return
            }
        }

        // Composer container: works for BOTH AXGroup (existing chat) and AXScrollArea (new chat)!
        if !inTableRow && (role == "AXGroup" || role == "AXScrollArea") && snap.composerContainer == nil {
            if let (ta, directBtns) = findComposerInContainer(el) {
                snap.composerContainer = el
                snap.inputBox = ta
                snap.inputFound = true
                snap.inputValSettable = isAttrSettable(ta, kAXValueAttribute)
                snap.inputValueLen = strAttr(ta, kAXValueAttribute).count
                snap.inputDesc = strAttr(ta, kAXDescriptionAttribute)
                snap.composerButtonsInfo = directBtns.map { buttonInfo($0) }
                for btn in directBtns {
                    if isStopButton(btn) { sawStop = true }
                    if strAttr(btn, kAXIdentifierAttribute) == "tab_stop_model_selector" && snap.modelButton == nil {
                        snap.modelButton = btn
                        snap.modelDesc = strAttr(btn, kAXDescriptionAttribute)
                    }
                    if isSendButton(btn) && snap.sendButton == nil {
                        snap.sendButton = btn
                        snap.sendButtonInfo = buttonInfo(btn)
                    }
                }
                var composerPermVisited = 0
                for k in kids where strAttr(k, kAXRoleAttribute) != "AXScrollArea" {
                    scanPermissions(in: k, inModal: false, depth: 0, maxDepth: 4, matches: &permMatches, texts: &permTexts, seen: &seenPerm, checkTexts: false, visited: &composerPermVisited, maxVisited: 80)
                }
            }
        }

        if role == "AXPopover" || subrole == "AXDialog" || subrole == "AXSystemDialog" {
            modalElements.append(el)
            return
        }

        let nextInRow = inTableRow || (role == "AXRow" && subrole == "AXTableRow")
        for k in kids {
            walk(k, depth: depth + 1, inTableRow: nextInRow)
        }
    }

    walk(win, depth: 0, inTableRow: false)

    if !snap.inputFound, let fallbackTa = findSettableTextArea(in: win, depth: 0, maxDepth: 10) {
        snap.inputBox = fallbackTa
        snap.inputFound = true
        snap.inputValSettable = isAttrSettable(fallbackTa, kAXValueAttribute)
        snap.inputValueLen = strAttr(fallbackTa, kAXValueAttribute).count
        snap.inputDesc = strAttr(fallbackTa, kAXDescriptionAttribute)
    }

    snap.isGenerating = sawStop
    snap.totalChatRows = chatRows.count

    if scanRows {
        let sliceStart = max(0, chatRows.count - max(1, tailRows))
        var tailUsers = 0
        var tailAssistants = 0
        var lastAssistant: AssistantRow? = nil
        for idx in sliceStart..<chatRows.count {
            let parsed = parseChatRow(chatRows[idx], rowIndex: idx)
            if parsed.isUser {
                tailUsers += 1
                snap.lastUserText = parsed.userText
            } else if let a = parsed.assistant {
                tailAssistants += 1
                if !a.text.isEmpty || lastAssistant == nil {
                    lastAssistant = a
                } else if a.hasCopy, let prev = lastAssistant {
                    lastAssistant = AssistantRow(rowIndex: prev.rowIndex, hasCopy: true, text: prev.text)
                }
            }
        }
        if sliceStart == 0 {
            snap.userCount = tailUsers
            snap.assistantCount = tailAssistants
        } else {
            let turns = parseTurnCount(snap.turnScrubberDesc)
            snap.userCount = max(turns, (sliceStart / 2) + tailUsers)
            snap.assistantCount = max(turns, ((sliceStart + 1) / 2) + tailAssistants)
        }
        if let la = lastAssistant {
            snap.lastAssistantHasCopy = la.hasCopy
            snap.lastAssistantText = la.text
        }
    }

    if scanPermRows {
        if let sheets = copyAttr(win, "AXSheets") as? [AXUIElement] {
            for s in sheets {
                var v = 0
                scanPermissions(in: s, inModal: true, depth: 0, maxDepth: 8, matches: &permMatches, texts: &permTexts, seen: &seenPerm, checkTexts: true, visited: &v, maxVisited: 240)
            }
        }
        for m in modalElements {
            var v = 0
            scanPermissions(in: m, inModal: true, depth: 0, maxDepth: 8, matches: &permMatches, texts: &permTexts, seen: &seenPerm, checkTexts: true, visited: &v, maxVisited: 240)
        }
        let tailCount = max(1, permTailRows)
        for (idx, row) in chatRows.suffix(tailCount).enumerated() {
            let checkTexts = idx >= max(0, min(tailCount, chatRows.count) - 2)
            var v = 0
            scanPermissions(in: row, inModal: false, depth: 0, maxDepth: 8, matches: &permMatches, texts: &permTexts, seen: &seenPerm, checkTexts: checkTexts, visited: &v, maxVisited: 240)
        }
    }
    snap.permissionMatches = permMatches
    snap.permissionTexts = permTexts
    snap.hasPermissionPrompt = (snap.sheetsCount > 0 || !permMatches.isEmpty)
    return snap
}

func findSendButtonNow(in container: AXUIElement) -> (AXUIElement?, [[String: Any]]) {
    let directBtns = children(of: container).filter { strAttr($0, kAXRoleAttribute) == "AXButton" }
    let infos = directBtns.map { buttonInfo($0) }
    for btn in directBtns where isSendButton(btn) {
        return (btn, infos)
    }
    return (nil, infos)
}

func findPopovers(in win: AXUIElement) -> [AXUIElement] {
    var out: [AXUIElement] = []
    func walk(_ el: AXUIElement, depth: Int) {
        if depth > 12 { return }
        let r = strAttr(el, kAXRoleAttribute)
        if r == "AXOutline" || (r == "AXRow" && strAttr(el, kAXSubroleAttribute) == "AXTableRow") { return }
        if r == "AXPopover" { out.append(el); return }
        for k in children(of: el) { walk(k, depth: depth + 1) }
    }
    walk(win, depth: 0)
    return out
}

func findButtonInSubtree(_ el: AXUIElement, maxDepth: Int = 8, predicate: (AXUIElement, String) -> Bool) -> AXUIElement? {
    func walk(_ node: AXUIElement, d: Int) -> AXUIElement? {
        if d > maxDepth { return nil }
        if strAttr(node, kAXRoleAttribute) == "AXButton" {
            let combined = [
                strAttr(node, kAXTitleAttribute),
                strAttr(node, kAXDescriptionAttribute),
                strAttr(node, kAXValueAttribute)
            ].filter { !$0.isEmpty }.joined(separator: " ")
            if predicate(node, combined) { return node }
        }
        for k in children(of: node) {
            if let f = walk(k, d: d + 1) { return f }
        }
        return nil
    }
    return walk(el, d: 0)
}

// MARK: - Server-Side UI Lease Lock & Target Chat Guards

var gUiLockOwner: String = ""
var gUiLockExpiresAt: TimeInterval = 0
let mutatingCommands: Set<String> = ["select", "rename", "new-chat", "set-model", "send", "approve"]

var gAutoApproveEnabled: Bool = false
var gAutoApproveServer: String = ""
var gAutoApproveIntervalMs: Int = 400
var gAutoApproveCount: Int = 0
var gLastAutoApproveAt: TimeInterval = 0
var gLastAutoApproveTool: String = ""
var gLastAutoApproveLabel: String = ""
var gLastAutoApproveWindow: String = ""
var gAutoApproveLastSig: String = ""
var gAutoApproveSameSigStreak: Int = 0
var gAutoApproveBackoffUntil: TimeInterval = 0

func autoApproveStatusDict() -> [String: Any] {
    return [
        "ok": true,
        "enabled": gAutoApproveEnabled,
        "server": gAutoApproveServer,
        "interval_ms": gAutoApproveIntervalMs,
        "count": gAutoApproveCount,
        "last_at_ms": gLastAutoApproveAt > 0 ? Int(gLastAutoApproveAt * 1000.0) : 0,
        "last_tool": gLastAutoApproveTool,
        "last_label": gLastAutoApproveLabel,
        "last_window": gLastAutoApproveWindow
    ]
}

func findChatRowsFast(in win: AXUIElement) -> [AXUIElement] {
    var visited = 0
    var foundRows: [AXUIElement] = []
    func walk(_ el: AXUIElement, depth: Int) {
        if depth > 10 || visited > 180 || !foundRows.isEmpty { return }
        visited += 1
        let role = strAttr(el, kAXRoleAttribute)
        if role == "AXOutline" || role == "AXSheet" || role == "AXDialog" || role == "AXPopover" { return }
        let kids = children(of: el)
        if !kids.isEmpty {
            let rows = kids.filter {
                strAttr($0, kAXRoleAttribute) == "AXRow" && strAttr($0, kAXSubroleAttribute) == "AXTableRow"
            }
            if !rows.isEmpty {
                foundRows = rows
                return
            }
        }
        for k in kids {
            if !foundRows.isEmpty || visited > 180 { break }
            walk(k, depth: depth + 1)
        }
    }
    walk(win, depth: 0)
    return foundRows
}

func fastInspectPermissions(_ win: AXUIElement) -> ChatSnapshot {
    var snap = ChatSnapshot()
    snap.windowTitle = strAttr(win, kAXTitleAttribute)
    var permMatches: [PermMatch] = []
    var permTexts: [String] = []
    var seenPerm = Set<String>()

    if let sheets = copyAttr(win, "AXSheets") as? [AXUIElement], !sheets.isEmpty {
        snap.sheetsCount = sheets.count
        for s in sheets {
            var v = 0
            scanPermissions(in: s, inModal: true, depth: 0, maxDepth: 8, matches: &permMatches, texts: &permTexts, seen: &seenPerm, checkTexts: true, visited: &v, maxVisited: 200)
        }
    }
    let chatRows = findChatRowsFast(in: win)
    snap.totalChatRows = chatRows.count
    for row in chatRows.suffix(2) {
        var v = 0
        scanPermissions(in: row, inModal: false, depth: 0, maxDepth: 8, matches: &permMatches, texts: &permTexts, seen: &seenPerm, checkTexts: true, visited: &v, maxVisited: 220)
    }
    snap.permissionMatches = permMatches
    snap.permissionTexts = permTexts
    snap.hasPermissionPrompt = (snap.sheetsCount > 0 || !permMatches.isEmpty)
    return snap
}

func autoApproveAllowedUnderCurrentLock() -> Bool {
    let holder = currentUiLockState().holder
    if holder.isEmpty { return true }
    // Allow local auto-approve while relay monitorTick holds read-only lock,
    // while still yielding to explicit CLI/test locks (e.g. gdev-cli, ab-perm-test).
    return holder.hasPrefix("gdev36-relay-")
}

@discardableResult
func tryAutoApproveSnapshot(_ snap: ChatSnapshot) -> Bool {
    guard gAutoApproveEnabled && !gAutoApproveServer.isEmpty else { return false }
    guard autoApproveAllowedUnderCurrentLock() else { return false }
    let now = Date().timeIntervalSince1970
    if now < gAutoApproveBackoffUntil { return false }
    if gLastAutoApproveAt > 0 && (now - gLastAutoApproveAt) < 0.8 { return false }
    guard snap.hasPermissionPrompt && !snap.permissionMatches.isEmpty else {
        gAutoApproveSameSigStreak = 0
        gAutoApproveLastSig = ""
        return false
    }
    let decision = evaluateAutoApproveCandidate(
        windowTitle: snap.windowTitle,
        sheetsCount: snap.sheetsCount,
        permissionTexts: snap.permissionTexts,
        permissionMatches: snap.permissionMatches,
        serverName: gAutoApproveServer
    )
    guard decision.trusted, let btn = decision.button else { return false }

    let sig = "\(snap.windowTitle)|\(snap.permissionTexts.joined(separator: ";"))|\(btn.label)"
    if sig == gAutoApproveLastSig {
        gAutoApproveSameSigStreak += 1
        if gAutoApproveSameSigStreak >= 4 {
            gAutoApproveBackoffUntil = now + 15.0
            fputs("[gdev-ax auto-approve] backoff 15s repeated prompt: \(sig)\n", stderr)
            fflush(stderr)
            return false
        }
    } else {
        gAutoApproveLastSig = sig
        gAutoApproveSameSigStreak = 1
    }

    let err = AXUIElementPerformAction(btn.element, kAXPressAction as CFString)
    if err == .success {
        gAutoApproveCount += 1
        gLastAutoApproveAt = now
        gLastAutoApproveTool = decision.tool
        gLastAutoApproveLabel = btn.label
        gLastAutoApproveWindow = snap.windowTitle
        let tsStr = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: now))
        fputs("[\(tsStr)] [gdev-ax auto-approve] #\(gAutoApproveCount) reason=\(decision.reason) window=\"\(snap.windowTitle)\" tool=\"\(decision.tool)\" pressed=\"\(btn.label)\"\n", stderr)
        fflush(stderr)
        return true
    } else {
        fputs("[gdev-ax auto-approve] press failed err=\(err.rawValue) window=\"\(snap.windowTitle)\" label=\"\(btn.label)\"\n", stderr)
        fflush(stderr)
        return false
    }
}

func maybeRunLocalAutoApprove() {
    guard gAutoApproveEnabled && !gAutoApproveServer.isEmpty else { return }
    guard autoApproveAllowedUnderCurrentLock() else { return }
    let now = Date().timeIntervalSince1970
    if now < gAutoApproveBackoffUntil { return }
    if gLastAutoApproveAt > 0 && (now - gLastAutoApproveAt) < 0.8 { return }

    let mainWin = findGeminiMainWindow()
    guard mainWin.axTrusted, let win = mainWin.window else { return }
    let snap = fastInspectPermissions(win)
    _ = tryAutoApproveSnapshot(snap)
}

func currentUiLockState() -> (holder: String, remainingMs: Int) {
    let now = Date().timeIntervalSince1970
    if !gUiLockOwner.isEmpty && now >= gUiLockExpiresAt {
        gUiLockOwner = ""
        gUiLockExpiresAt = 0
    }
    if gUiLockOwner.isEmpty { return ("", 0) }
    return (gUiLockOwner, max(0, Int((gUiLockExpiresAt - now) * 1000.0)))
}

func normalizeChatTitleForMatch(_ raw: String) -> String {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    for pfx in ["Gemini - ", "Gemini – ", "Gemini — "] where s.hasPrefix(pfx) {
        s = String(s.dropFirst(pfx.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        break
    }
    if s == "Gemini" { return "" }
    for pfx in ["🔧 ", "🔧", "[36] ", "[36]", "[MCP] ", "[MCP]"] where s.hasPrefix(pfx) {
        s = String(s.dropFirst(pfx.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        break
    }
    return s
}

func windowMatchesExpectedTarget(windowTitle: String, totalChatRows: Int, expectTitle: String, expectEmpty: Bool) -> [String: Any]? {
    if expectEmpty && totalChatRows > 0 {
        return [
            "ok": false,
            "blocked_by": "expected_empty_chat",
            "total_chat_rows": totalChatRows,
            "window_title": windowTitle
        ]
    }
    let exp = expectTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    if !exp.isEmpty {
        let normWin = normalizeChatTitleForMatch(windowTitle)
        let normExp = normalizeChatTitleForMatch(exp)
        if normWin != normExp {
            return [
                "ok": false,
                "blocked_by": "target_chat_mismatch",
                "expected": exp,
                "actual": windowTitle
            ]
        }
    }
    return nil
}

func clearInputBoxBestEffort(_ inputBox: AXUIElement) {
    _ = AXUIElementSetAttributeValue(inputBox, kAXValueAttribute as CFString, "" as CFTypeRef)
    usleep(120_000)
    let left = strAttr(inputBox, kAXValueAttribute)
    if !left.isEmpty {
        var range = CFRange(location: 0, length: left.utf16.count)
        if let axRange = AXValueCreate(.cfRange, &range) {
            _ = AXUIElementSetAttributeValue(inputBox, kAXSelectedTextRangeAttribute as CFString, axRange)
            usleep(60_000)
            _ = AXUIElementSetAttributeValue(inputBox, kAXSelectedTextAttribute as CFString, "" as CFTypeRef)
            usleep(120_000)
        }
        if !strAttr(inputBox, kAXValueAttribute).isEmpty {
            _ = AXUIElementSetAttributeValue(inputBox, kAXValueAttribute as CFString, "" as CFTypeRef)
            usleep(120_000)
        }
    }
}

// MARK: - Command Execution

func executeCommand(_ opts: CLIOptions) -> ([String: Any], Int32) {
    if opts.command == "lock" {
        let owner = opts.lockOwner.trimmingCharacters(in: .whitespacesAndNewlines)
        let effOwner = owner.isEmpty ? "pid-\(getpid())" : owner
        let ttl = max(3, min(90, opts.lockTtl))
        let state = currentUiLockState()
        if !state.holder.isEmpty && state.holder != effOwner {
            return ([
                "ok": false,
                "blocked_by": "ui_locked",
                "holder": state.holder,
                "remaining_ms": state.remainingMs
            ], 3)
        }
        gUiLockOwner = effOwner
        gUiLockExpiresAt = Date().timeIntervalSince1970 + Double(ttl)
        return ([
            "ok": true,
            "locked": true,
            "owner": effOwner,
            "ttl": ttl
        ], 0)
    }

    if opts.command == "unlock" {
        let owner = opts.lockOwner.trimmingCharacters(in: .whitespacesAndNewlines)
        let state = currentUiLockState()
        if !state.holder.isEmpty && !owner.isEmpty && state.holder != owner {
            return ([
                "ok": false,
                "error": "lock_owned_by_other",
                "holder": state.holder,
                "remaining_ms": state.remainingMs
            ], 3)
        }
        gUiLockOwner = ""
        gUiLockExpiresAt = 0
        return (["ok": true, "unlocked": true], 0)
    }

    if opts.command == "auto-approve" {
        if !opts.autoApproveServer.isEmpty {
            gAutoApproveServer = opts.autoApproveServer.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if opts.autoApproveIntervalMs > 0 {
            gAutoApproveIntervalMs = max(200, min(5000, opts.autoApproveIntervalMs))
        }
        switch opts.autoApproveAction {
        case "on":
            if gAutoApproveServer.isEmpty { gAutoApproveServer = "Server36" }
            gAutoApproveEnabled = true
            gAutoApproveBackoffUntil = 0
            gAutoApproveSameSigStreak = 0
        case "off":
            gAutoApproveEnabled = false
        default:
            break
        }
        return (autoApproveStatusDict(), 0)
    }

    if mutatingCommands.contains(opts.command) && !opts.dryRun {
        let state = currentUiLockState()
        let reqOwner = opts.lockOwner.trimmingCharacters(in: .whitespacesAndNewlines)
        if !state.holder.isEmpty && state.holder != reqOwner {
            return ([
                "ok": false,
                "blocked_by": "ui_locked",
                "holder": state.holder,
                "remaining_ms": state.remainingMs,
                "command": opts.command
            ], 3)
        }
    }

    let mainWin = findGeminiMainWindow()

    if !mainWin.axTrusted {
        return (["ok": false, "ax_trusted": false, "error": "ax_not_trusted"], 2)
    }
    guard let win = mainWin.window else {
        return ([
            "ok": false,
            "ax_trusted": true,
            "app_found": mainWin.appFound,
            "app_pid": Int(mainWin.appPid),
            "error": mainWin.error ?? "main_window_not_found"
        ], 1)
    }

    switch opts.command {
    case "status":
        let snap = inspectChatWindow(win)
        let autoApprovedNow = tryAutoApproveSnapshot(snap)
        let lockState = currentUiLockState()
        return ([
            "ok": true,
            "ax_trusted": true,
            "app_found": true,
            "app_pid": Int(mainWin.appPid),
            "window_title": snap.windowTitle,
            "model_desc": snap.modelDesc,
            "is_generating": snap.isGenerating,
            "has_permission_prompt": autoApprovedNow ? false : snap.hasPermissionPrompt,
            "total_chat_rows": snap.totalChatRows,
            "assistant_count": snap.assistantCount,
            "ui_lock_holder": lockState.holder,
            "ui_lock_remaining_ms": lockState.remainingMs,
            "auto_approve_enabled": gAutoApproveEnabled,
            "auto_approve_server": gAutoApproveServer,
            "auto_approve_interval_ms": gAutoApproveIntervalMs,
            "auto_approve_count": gAutoApproveCount,
            "last_auto_approve_at": gLastAutoApproveAt > 0 ? Int(gLastAutoApproveAt * 1000.0) : 0,
            "last_auto_approve_tool": gLastAutoApproveTool,
            "last_auto_approve_label": gLastAutoApproveLabel
        ], 0)

    case "sidebar":
        let (visible, _, items) = extractSidebarItems(from: win)
        return ([
            "ok": true,
            "active_window_title": mainWin.title,
            "sidebar_visible": visible,
            "items": items.map { $0.toDict() }
        ], 0)

    case "select":
        let (visible, outlineOpt, items) = extractSidebarItems(from: win)
        guard visible, let outline = outlineOpt else {
            return (["ok": false, "error": "sidebar_not_visible"], 1)
        }
        var chosen: SidebarItem? = nil
        if !opts.convId.isEmpty {
            let cid = opts.convId.trimmingCharacters(in: .whitespacesAndNewlines)
            chosen = items.first(where: { $0.convId == cid || $0.convId == "c_\(cid)" })
        } else if opts.index > 0 {
            chosen = items.first(where: { $0.index == opts.index })
        } else if !opts.match.isEmpty {
            let m = opts.match.trimmingCharacters(in: .whitespacesAndNewlines)
            chosen = items.first(where: { $0.titleClean == m })
                ?? items.first(where: { $0.titleClean.contains(m) || $0.label.contains(m) })
        } else {
            return (["ok": false, "error": "missing_match_or_index"], 1)
        }
        guard let item = chosen else {
            return ([
                "ok": false,
                "error": "sidebar_item_not_found",
                "match": opts.match,
                "index": opts.index,
                "items": items.prefix(15).map { $0.toDict() }
            ], 1)
        }
        if opts.dryRun {
            return (["ok": true, "dry_run": true, "would_select": item.toDict()], 0)
        }
        _ = AXUIElementSetAttributeValue(item.row, kAXSelectedAttribute as CFString, kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(outline, kAXSelectedRowsAttribute as CFString, [item.row] as CFArray)
        usleep(450_000)
        var newTitle = strAttr(win, kAXTitleAttribute)
        let targetNorm = normalizeChatTitleForMatch(item.titleClean)
        if normalizeChatTitleForMatch(newTitle) != targetNorm {
            _ = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
            usleep(120_000)
            _ = AXUIElementPerformAction(item.button, kAXPressAction as CFString)
            for _ in 0..<4 {
                usleep(300_000)
                newTitle = strAttr(win, kAXTitleAttribute)
                if normalizeChatTitleForMatch(newTitle) == targetNorm { break }
            }
        }
        return ([
            "ok": true,
            "selected": item.toDict(),
            "window_title": newTitle,
            "title_matched": normalizeChatTitleForMatch(newTitle) == targetNorm
        ], 0)

    case "rename":
        let newTitle = opts.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newTitle.isEmpty else {
            return (["ok": false, "error": "empty_title"], 1)
        }
        // Optionally select target chat first if --conv-id / --index / --match provided
        if !opts.convId.isEmpty || opts.index > 0 || !opts.match.isEmpty {
            let (visible, outlineOpt, items) = extractSidebarItems(from: win)
            guard visible, let outline = outlineOpt else {
                return (["ok": false, "error": "sidebar_not_visible"], 1)
            }
            var chosen: SidebarItem? = nil
            if !opts.convId.isEmpty {
                let cid = opts.convId.trimmingCharacters(in: .whitespacesAndNewlines)
                chosen = items.first(where: { $0.convId == cid || $0.convId == "c_\(cid)" })
            } else if opts.index > 0 {
                chosen = items.first(where: { $0.index == opts.index })
            } else if !opts.match.isEmpty {
                let m = opts.match.trimmingCharacters(in: .whitespacesAndNewlines)
                chosen = items.first(where: { $0.titleClean == m })
                    ?? items.first(where: { $0.titleClean.contains(m) || $0.label.contains(m) })
            }
            guard let item = chosen else {
                return (["ok": false, "error": "sidebar_item_not_found"], 1)
            }
            if !strAttr(win, kAXTitleAttribute).contains(item.titleClean) {
                _ = AXUIElementSetAttributeValue(item.row, kAXSelectedAttribute as CFString, kCFBooleanTrue)
                _ = AXUIElementSetAttributeValue(outline, kAXSelectedRowsAttribute as CFString, [item.row] as CFArray)
                usleep(600_000)
                if !strAttr(win, kAXTitleAttribute).contains(item.titleClean) {
                    _ = AXUIElementPerformAction(item.button, kAXPressAction as CFString)
                    usleep(650_000)
                }
            }
        }

        func findByIdLocal(_ el: AXUIElement, _ targetId: String, d: Int = 0) -> AXUIElement? {
            if d > 8 { return nil }
            if strAttr(el, kAXIdentifierAttribute) == targetId { return el }
            let role = strAttr(el, kAXRoleAttribute)
            if role == "AXOutline" || role == "AXTable" { return nil }
            for k in children(of: el).prefix(30) {
                if let f = findByIdLocal(k, targetId, d: d + 1) { return f }
            }
            return nil
        }
        func findRoleLocal(_ el: AXUIElement, _ targetRole: String, d: Int = 0) -> [AXUIElement] {
            if d > 8 { return [] }
            let role = strAttr(el, kAXRoleAttribute)
            if role == targetRole { return [el] }
            if role == "AXOutline" || role == "AXTable" { return [] }
            var res: [AXUIElement] = []
            for k in children(of: el).prefix(30) { res.append(contentsOf: findRoleLocal(k, targetRole, d: d + 1)) }
            return res
        }
        func findSettableField(_ el: AXUIElement, d: Int = 0) -> AXUIElement? {
            if d > 8 { return nil }
            if strAttr(el, kAXRoleAttribute) == "AXTextField" && isAttrSettable(el, kAXValueAttribute) { return el }
            for k in children(of: el).prefix(30) { if let f = findSettableField(k, d: d + 1) { return f } }
            return nil
        }
        func pressSheetButton(_ sheet: AXUIElement, ids: [String], labels: [String]) -> Bool {
            if let b = findButtonInSubtree(sheet, maxDepth: 8, predicate: { el, combined in
                let ident = strAttr(el, kAXIdentifierAttribute)
                if ids.contains(ident) { return true }
                for lbl in labels where combined == lbl || combined.contains(lbl) { return true }
                return false
            }) {
                return AXUIElementPerformAction(b, kAXPressAction as CFString) == .success
            }
            return false
        }

        guard let moreBtn = findByIdLocal(win, "more_button") else {
            return (["ok": false, "error": "more_button_not_found"], 1)
        }
        if opts.dryRun {
            return (["ok": true, "dry_run": true, "would_rename_to": newTitle, "window_title": strAttr(win, kAXTitleAttribute)], 0)
        }

        if let appEl = mainWin.appEl { AXUIElementSetMessagingTimeout(appEl, 1.5) }
        defer { if let appEl = mainWin.appEl { AXUIElementSetMessagingTimeout(appEl, 5.0) } }

        // Raise window softly (without activating app / stealing keyboard focus) so AppKit NSMenu dispatches Rename cleanly
        _ = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
        usleep(180_000)

        var menuOpt: AXUIElement? = nil
        for _ in 0..<3 {
            _ = AXUIElementPerformAction(moreBtn, kAXPressAction as CFString)
            for _ in 0..<4 {
                usleep(180_000)
                if let m = findRoleLocal(win, "AXMenu").first { menuOpt = m; break }
            }
            if menuOpt != nil { break }
        }

        guard let menu = menuOpt,
              let renameItem = children(of: menu).first(where: {
                  let t = strAttr($0, kAXTitleAttribute)
                  return t == "重命名" || t == "Rename"
              }) else {
            for m in findRoleLocal(win, "AXMenu") { _ = AXUIElementPerformAction(m, kAXCancelAction as CFString) }
            return (["ok": false, "error": "rename_menu_item_not_found"], 4)
        }

        _ = AXUIElementPerformAction(renameItem, kAXPressAction as CFString)
        var sheetOpt: AXUIElement? = nil
        for _ in 0..<8 {
            usleep(200_000)
            if let s = findRoleLocal(win, "AXSheet").first { sheetOpt = s; break }
        }

        guard let sheet = sheetOpt,
              let textField = findSettableField(sheet) else {
            return (["ok": false, "error": "rename_sheet_not_found"], 4)
        }

        let oldTitle = strAttr(textField, kAXValueAttribute)
        if oldTitle == newTitle {
            _ = pressSheetButton(sheet, ids: ["tab_stop_取消", "tab_stop_Cancel"], labels: ["取消", "Cancel"])
            return ([
                "ok": true,
                "changed": false,
                "old_title": oldTitle,
                "new_title": newTitle,
                "window_title": strAttr(win, kAXTitleAttribute)
            ], 0)
        }

        let setErr = AXUIElementSetAttributeValue(textField, kAXValueAttribute as CFString, newTitle as CFTypeRef)
        if setErr != .success {
            _ = pressSheetButton(sheet, ids: ["tab_stop_取消", "tab_stop_Cancel"], labels: ["取消", "Cancel"])
            return (["ok": false, "error": "set_rename_value_failed", "ax_error": Int(setErr.rawValue)], 4)
        }
        usleep(180_000)

        let confirmed = pressSheetButton(sheet, ids: ["tab_stop_确认", "tab_stop_Confirm", "tab_stop_Rename", "tab_stop_Save"], labels: ["确认", "保存", "重命名", "Confirm", "Save", "Rename"])
        if !confirmed {
            _ = pressSheetButton(sheet, ids: ["tab_stop_取消", "tab_stop_Cancel"], labels: ["取消", "Cancel"])
            return (["ok": false, "error": "rename_confirm_button_not_found"], 4)
        }
        usleep(550_000)
        return ([
            "ok": true,
            "changed": true,
            "old_title": oldTitle,
            "new_title": newTitle,
            "window_title": strAttr(win, kAXTitleAttribute)
        ], 0)

    case "new-chat":
        let newBtn = findButtonInSubtree(win, maxDepth: 8) { _, combined in
            combined.contains("发起新对话") || combined.lowercased().contains("new chat")
        }
        guard let btn = newBtn else {
            return (["ok": false, "error": "new_chat_button_not_found"], 1)
        }
        if opts.dryRun {
            return (["ok": true, "dry_run": true, "button": buttonInfo(btn)], 0)
        }
        var lastErr: AXError = .success
        var after = inspectChatWindow(win, scanRows: false, scanPermRows: false)
        for attempt in 0..<2 {
            // Soft AXRaise (does not steal keyboard focus) so background Gemini.app accepts the New Chat press
            _ = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
            usleep(180_000)
            let pressBtn = (attempt == 0 ? btn : findButtonInSubtree(win, maxDepth: 8) { _, combined in
                combined.contains("发起新对话") || combined.lowercased().contains("new chat")
            }) ?? btn
            lastErr = AXUIElementPerformAction(pressBtn, kAXPressAction as CFString)
            for _ in 0..<6 {
                usleep(280_000)
                after = inspectChatWindow(win, scanRows: false, scanPermRows: false)
                if after.totalChatRows == 0 { break }
            }
            if after.totalChatRows == 0 { break }
        }
        let cleared = after.totalChatRows == 0
        var out: [String: Any] = [
            "ok": lastErr == .success && cleared,
            "ax_error": Int(lastErr.rawValue),
            "window_title": after.windowTitle,
            "total_chat_rows": after.totalChatRows,
            "model_desc": after.modelDesc
        ]
        if !cleared {
            out["error"] = "new_chat_not_cleared"
        }
        return (out, (lastErr == .success && cleared) ? 0 : 4)

    case "inspect":
        let snap = inspectChatWindow(win)
        let lockState = currentUiLockState()
        var d = snap.toDict()
        d["ok"] = true
        d["ax_trusted"] = true
        d["app_pid"] = Int(mainWin.appPid)
        d["ui_lock_holder"] = lockState.holder
        d["ui_lock_remaining_ms"] = lockState.remainingMs
        return (d, 0)

    case "model":
        let snap = inspectChatWindow(win, scanRows: false, scanPermRows: false)
        return ([
            "ok": true,
            "model_desc": snap.modelDesc,
            "window_title": snap.windowTitle
        ], 0)

    case "set-model":
        let snap = inspectChatWindow(win, scanRows: false, scanPermRows: false)
        if let guardErr = windowMatchesExpectedTarget(
            windowTitle: snap.windowTitle,
            totalChatRows: snap.totalChatRows,
            expectTitle: opts.expectTitle,
            expectEmpty: opts.expectEmpty
        ) {
            return (guardErr, 3)
        }
        guard let mb = snap.modelButton else {
            return (["ok": false, "error": "model_selector_not_found"], 1)
        }
        let reqModel = opts.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let reqThink = opts.thinking.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let keepModel = reqModel.isEmpty || reqModel == "keep"
        if keepModel && reqThink.isEmpty {
            return (["ok": true, "changed": false, "model_desc": snap.modelDesc], 0)
        }

        func openPopover() -> AXUIElement? {
            for _ in 0..<3 {
                if let existing = findPopovers(in: win).first { return existing }
                _ = AXUIElementPerformAction(mb, kAXPressAction as CFString)
                usleep(550_000)
                if let pop = findPopovers(in: win).first { return pop }
                usleep(250_000)
            }
            return nil
        }
        func closePopoverIfOpen() {
            for _ in 0..<2 {
                if findPopovers(in: win).isEmpty { break }
                _ = AXUIElementPerformAction(mb, kAXPressAction as CFString)
                usleep(350_000)
            }
        }

        var changed = false
        if !keepModel {
            let curDesc = strAttr(mb, kAXDescriptionAttribute).lowercased()
            let alreadyModel: Bool = {
                if reqModel == "auto" || reqModel == "自动" { return curDesc.hasPrefix("自动") || curDesc.hasPrefix("auto") }
                return curDesc.contains(reqModel)
            }()
            if !alreadyModel {
                guard let pop = openPopover() else {
                    return (["ok": false, "error": "model_popover_not_opened"], 4)
                }
                let targetBtn = findButtonInSubtree(pop, maxDepth: 6) { _, combined in
                    let c = combined.lowercased()
                    if reqModel == "auto" || reqModel == "自动" {
                        return combined.contains("自动") || c.contains("auto")
                    }
                    return c.contains(reqModel)
                }
                if let tb = targetBtn {
                    _ = AXUIElementPerformAction(tb, kAXPressAction as CFString)
                    changed = true
                    usleep(500_000)
                } else {
                    closePopoverIfOpen()
                    return (["ok": false, "error": "model_option_not_found", "requested": opts.model], 1)
                }
            }
        }

        if !reqThink.isEmpty && reqModel != "auto" && reqModel != "自动" {
            let curDesc = strAttr(mb, kAXDescriptionAttribute)
            let alreadyThink: Bool = {
                switch reqThink {
                case "low", "低": return curDesc.contains(" 低") || curDesc.lowercased().contains(" low")
                case "medium", "中": return curDesc.contains(" 中") || curDesc.lowercased().contains(" medium")
                case "high", "高": return curDesc.contains(" 高") || curDesc.lowercased().contains(" high")
                default: return false
                }
            }()
            if !alreadyThink {
                guard let pop = openPopover() else {
                    return (["ok": false, "error": "model_popover_not_opened_for_thinking"], 4)
                }
                let thinkTrigger = findButtonInSubtree(pop, maxDepth: 6) { _, combined in
                    combined.contains("思考等级") || combined.lowercased().contains("thinking")
                }
                if let trig = thinkTrigger {
                    _ = AXUIElementPerformAction(trig, kAXPressAction as CFString)
                    usleep(450_000)
                    let levelBtn = findButtonInSubtree(pop, maxDepth: 10) { _, combined in
                        let c = combined.lowercased()
                        switch reqThink {
                        case "low", "低": return combined.contains("低、") || combined.contains("快速、高效") || c.hasPrefix("low")
                        case "medium", "中": return combined.contains("中、") || combined.contains("深度适中") || c.hasPrefix("medium")
                        case "high", "高": return combined.contains("高、") || combined.contains("超级详尽") || c.hasPrefix("high")
                        default: return false
                        }
                    }
                    if let lb = levelBtn {
                        _ = AXUIElementPerformAction(lb, kAXPressAction as CFString)
                        changed = true
                        usleep(450_000)
                    }
                }
            }
        }

        closePopoverIfOpen()
        let finalDesc = strAttr(mb, kAXDescriptionAttribute)
        return (["ok": true, "changed": changed, "model_desc": finalDesc], 0)

    case "approve":
        let snap = inspectChatWindow(win, scanRows: false, scanPermRows: true)
        guard !snap.permissionMatches.isEmpty else {
            return (["ok": false, "error": "no_permission_buttons"], 1)
        }
        let picked = pickPermissionButton(
            from: snap.permissionMatches,
            mode: opts.approveMode,
            buttonLabel: opts.buttonLabel
        )
        guard let p = picked else {
            return ([
                "ok": false,
                "error": "matching_permission_button_not_found",
                "mode": opts.approveMode,
                "available": snap.permissionMatches.map { $0.info }
            ], 1)
        }
        if opts.dryRun {
            return (["ok": true, "dry_run": true, "would_press": p.label], 0)
        }
        let err = AXUIElementPerformAction(p.element, kAXPressAction as CFString)
        usleep(500_000)
        return ([
            "ok": err == .success,
            "ax_error": Int(err.rawValue),
            "pressed": p.label
        ], err == .success ? 0 : 4)

    case "send":
        let trimmed = opts.message
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let snap = inspectChatWindow(win, scanRows: false, scanPermRows: true)
        if let guardErr = windowMatchesExpectedTarget(
            windowTitle: snap.windowTitle,
            totalChatRows: snap.totalChatRows,
            expectTitle: opts.expectTitle,
            expectEmpty: opts.expectEmpty
        ) {
            return (guardErr, 3)
        }
        if snap.hasPermissionPrompt || snap.sheetsCount > 0 {
            return (["ok": false, "blocked_by": "permission_prompt_present", "inspect": snap.toDict()], 3)
        }
        if snap.isGenerating {
            return (["ok": false, "blocked_by": "is_generating", "inspect": snap.toDict()], 3)
        }
        guard snap.inputFound, snap.inputValSettable, let inputBox = snap.inputBox else {
            return (["ok": false, "blocked_by": "input_box_not_found", "inspect": snap.toDict()], 3)
        }
        if trimmed.isEmpty {
            return (["ok": false, "blocked_by": "empty_message"], 3)
        }
        if snap.inputValueLen > 0 && !opts.clearInput {
            return (["ok": false, "blocked_by": "input_box_not_empty", "current_len": snap.inputValueLen], 3)
        }
        if opts.dryRun {
            return (["ok": true, "dry_run": true, "would_send": trimmed, "inspect": snap.toDict()], 0)
        }

        _ = AXUIElementSetAttributeValue(inputBox, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        if snap.inputValueLen > 0 {
            clearInputBoxBestEffort(inputBox)
        }

        var setMatched = false
        var lastSetErr: AXError = .success
        var actualAfterSet = ""
        for _ in 0..<2 {
            lastSetErr = AXUIElementSetAttributeValue(inputBox, kAXValueAttribute as CFString, trimmed as CFTypeRef)
            if lastSetErr != .success {
                clearInputBoxBestEffort(inputBox)
                continue
            }
            usleep(350_000)
            actualAfterSet = strAttr(inputBox, kAXValueAttribute)
                .replacingOccurrences(of: "\r\n", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if actualAfterSet == trimmed {
                setMatched = true
                break
            }
            clearInputBoxBestEffort(inputBox)
        }
        if lastSetErr != .success {
            clearInputBoxBestEffort(inputBox)
            return (["ok": false, "error": "set_input_value_failed", "ax_error": Int(lastSetErr.rawValue)], 4)
        }
        if !setMatched {
            clearInputBoxBestEffort(inputBox)
            return ([
                "ok": false,
                "error": "input_value_mismatch_after_set",
                "expected_len": trimmed.count,
                "actual_len": actualAfterSet.count,
                "window_title": strAttr(win, kAXTitleAttribute)
            ], 4)
        }

        let postSnap = inspectChatWindow(win, scanRows: false, scanPermRows: false)
        if let guardErr = windowMatchesExpectedTarget(
            windowTitle: postSnap.windowTitle,
            totalChatRows: postSnap.totalChatRows,
            expectTitle: opts.expectTitle,
            expectEmpty: opts.expectEmpty
        ) {
            clearInputBoxBestEffort(inputBox)
            return (guardErr, 3)
        }
        guard let container = postSnap.composerContainer else {
            clearInputBoxBestEffort(inputBox)
            return (["ok": false, "error": "composer_container_missing_after_set"], 4)
        }
        let (sendBtnOpt, btnInfos) = findSendButtonNow(in: container)
        guard let sendBtn = sendBtnOpt, (boolAttr(sendBtn, kAXEnabledAttribute) ?? false) else {
            clearInputBoxBestEffort(inputBox)
            return (["ok": false, "error": "send_button_not_found_or_disabled", "composer_buttons": btnInfos], 4)
        }

        // Soft AXRaise so background Gemini.app reliably processes the Send press without stealing focus
        _ = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
        usleep(120_000)

        let pressErr = AXUIElementPerformAction(sendBtn, kAXPressAction as CFString)
        if pressErr != .success {
            clearInputBoxBestEffort(inputBox)
            return (["ok": false, "error": "send_button_press_failed", "ax_error": Int(pressErr.rawValue)], 4)
        }

        var verify = inspectChatWindow(win, scanRows: false, scanPermRows: false)
        var verifiedSent = false
        for _ in 0..<3 {
            usleep(400_000)
            verify = inspectChatWindow(win, scanRows: false, scanPermRows: false)
            if verify.isGenerating || verify.inputValueLen == 0 {
                verifiedSent = true
                break
            }
        }
        if !verifiedSent {
            // One safe retry if Send button press was dropped while window was waking
            if let retryContainer = verify.composerContainer {
                let (retryBtnOpt, _) = findSendButtonNow(in: retryContainer)
                if let retryBtn = retryBtnOpt, (boolAttr(retryBtn, kAXEnabledAttribute) ?? false) {
                    _ = AXUIElementPerformAction(retryBtn, kAXPressAction as CFString)
                    usleep(800_000)
                    verify = inspectChatWindow(win, scanRows: false, scanPermRows: false)
                    verifiedSent = verify.isGenerating || verify.inputValueLen == 0
                }
            }
        }
        if !verifiedSent {
            clearInputBoxBestEffort(inputBox)
            return ([
                "ok": false,
                "error": "send_not_verified",
                "verified_sent": false,
                "is_generating": verify.isGenerating,
                "input_value_len_after": verify.inputValueLen,
                "window_title": verify.windowTitle
            ], 4)
        }
        return ([
            "ok": true,
            "verified_sent": true,
            "is_generating": verify.isGenerating,
            "input_value_len_after": verify.inputValueLen,
            "window_title": verify.windowTitle
        ], 0)

    default:
        return (["ok": false, "error": "unknown_command", "command": opts.command], 1)
    }
}

// MARK: - User-Only Unix Socket Helper (for LaunchAgent / SSH / Feishu)

func makeSockAddr(_ path: String) -> (sockaddr_un, socklen_t)? {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = path.utf8CString
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    guard bytes.count <= maxLen else { return nil }
    withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
        ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dst in
            for idx in 0..<bytes.count { dst[idx] = bytes[idx] }
        }
    }
    let len = socklen_t(MemoryLayout<sa_family_t>.size + MemoryLayout<UInt8>.size + bytes.count)
    return (addr, len)
}

func readAllLine(fd: Int32, maxBytes: Int = 4 * 1024 * 1024) -> Data {
    var buf = Data()
    var chunk = [UInt8](repeating: 0, count: 8192)
    while buf.count < maxBytes {
        let n = Darwin.read(fd, &chunk, chunk.count)
        if n <= 0 { break }
        buf.append(contentsOf: chunk[0..<n])
        if buf.contains(UInt8(ascii: "\n")) { break }
    }
    return buf
}

func writeAll(fd: Int32, data: Data) {
    data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var sent = 0
        while sent < data.count {
            let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
            if n <= 0 { break }
            sent += n
        }
    }
}

func callSocketServer(path: String, args: [String], stdinText: String) -> ([String: Any], Int32)? {
    guard let (addrVal, addrLen) = makeSockAddr(path) else { return nil }
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    if fd < 0 { return nil }
    defer { Darwin.close(fd) }

    var tv = timeval(tv_sec: 25, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

    var addr = addrVal
    let connRes = withUnsafePointer(to: &addr) { ptr -> Int32 in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sptr in
            Darwin.connect(fd, sptr, addrLen)
        }
    }
    if connRes != 0 { return nil }

    let reqDict: [String: Any] = ["args": args, "stdin": stdinText]
    let payload = jsonString(reqDict) + "\n"
    writeAll(fd: fd, data: Data(payload.utf8))
    Darwin.shutdown(fd, SHUT_WR)

    let respData = readAllLine(fd: fd)
    guard !respData.isEmpty,
          let obj = try? JSONSerialization.jsonObject(with: respData) as? [String: Any],
          let result = obj["result"] as? [String: Any] else {
        return nil
    }
    let code = Int32((obj["exit_code"] as? Int) ?? 1)
    return (result, code)
}

var gServeSockPath = ""
func runSocketServer(path: String, autoApproveServer: String = "", autoApproveIntervalMs: Int = 400) -> Never {
    // Initialize AppKit in background mode (no Dock icon) so NSWorkspace stays live
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)

    let trimmedServer = autoApproveServer.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedServer.isEmpty {
        gAutoApproveEnabled = true
        gAutoApproveServer = trimmedServer
        gAutoApproveIntervalMs = max(200, min(5000, autoApproveIntervalMs))
        fputs("[gdev-ax] local auto-approve enabled server=\(gAutoApproveServer) interval_ms=\(gAutoApproveIntervalMs)\n", stderr)
        fflush(stderr)
    }

    let dir = (path as NSString).deletingLastPathComponent
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    Darwin.unlink(path)
    gServeSockPath = path

    guard let (addrVal, addrLen) = makeSockAddr(path) else {
        fputs("gdev-ax: socket path too long\n", stderr)
        exit(1)
    }
    let srv = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    if srv < 0 {
        fputs("gdev-ax: socket() failed\n", stderr)
        exit(1)
    }
    var addr = addrVal
    let bindRes = withUnsafePointer(to: &addr) { ptr -> Int32 in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sptr in
            Darwin.bind(srv, sptr, addrLen)
        }
    }
    if bindRes != 0 {
        fputs("gdev-ax: bind(\(path)) failed errno=\(errno)\n", stderr)
        Darwin.close(srv)
        exit(1)
    }
    Darwin.chmod(path, 0o600)
    if Darwin.listen(srv, 16) != 0 {
        fputs("gdev-ax: listen() failed\n", stderr)
        Darwin.close(srv)
        exit(1)
    }

    signal(SIGPIPE, SIG_IGN)
    let cleanup: @convention(c) (Int32) -> Void = { _ in
        if !gServeSockPath.isEmpty { Darwin.unlink(gServeSockPath) }
        Darwin.exit(0)
    }
    signal(SIGTERM, cleanup)
    signal(SIGINT, cleanup)

    var lastAutoApprovePollAt: TimeInterval = 0
    while true {
        // Pump runloop briefly so NSWorkspace & AX state remain fresh
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))

        let pollTimeoutMs: Int32 = gAutoApproveEnabled ? Int32(min(200, max(50, gAutoApproveIntervalMs / 2))) : 500
        var pfd = pollfd(fd: srv, events: Int16(POLLIN), revents: 0)
        let pr = Darwin.poll(&pfd, 1, pollTimeoutMs)
        if pr <= 0 {
            if gAutoApproveEnabled {
                let now = Date().timeIntervalSince1970
                if (now - lastAutoApprovePollAt) >= Double(gAutoApproveIntervalMs) / 1000.0 {
                    lastAutoApprovePollAt = now
                    maybeRunLocalAutoApprove()
                }
            }
            continue
        }

        let client = Darwin.accept(srv, nil, nil)
        if client < 0 { continue }

        var tv = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        let reqData = readAllLine(fd: client)
        var respDict: [String: Any] = ["ok": false, "error": "invalid_request"]
        var exitCode: Int32 = 1

        if let obj = try? JSONSerialization.jsonObject(with: reqData) as? [String: Any],
           let rawArgs = obj["args"] as? [String] {
            let stdinText = (obj["stdin"] as? String) ?? ""
            let filtered = rawArgs.filter { $0 != "--via-socket" && $0 != "--serve" }
            let parsed = parseArgsList(filtered, stdinOverride: stdinText)
            if let errDict = parsed.error {
                respDict = errDict
                exitCode = parsed.code
            } else if let reqOpts = parsed.opts {
                let (d, c) = executeCommand(reqOpts)
                respDict = d
                exitCode = c
            }
        }

        let out = jsonString(["exit_code": Int(exitCode), "result": respDict]) + "\n"
        writeAll(fd: client, data: Data(out.utf8))
        Darwin.close(client)

        if gAutoApproveEnabled {
            let now = Date().timeIntervalSince1970
            if (now - lastAutoApprovePollAt) >= Double(gAutoApproveIntervalMs) / 1000.0 {
                lastAutoApprovePollAt = now
                maybeRunLocalAutoApprove()
            }
        }
    }
}

// MARK: - Main Entry

let cliArgs = Array(CommandLine.arguments.dropFirst())
if cliArgs.first == "--serve" {
    var sock = defaultSocketPath()
    if let idx = cliArgs.firstIndex(of: "--socket"), idx + 1 < cliArgs.count {
        sock = cliArgs[idx + 1]
    }
    var aaServer = ""
    if let idx = cliArgs.firstIndex(of: "--auto-approve-server"), idx + 1 < cliArgs.count {
        aaServer = cliArgs[idx + 1]
    }
    var aaInterval = 400
    if let idx = cliArgs.firstIndex(of: "--auto-approve-interval-ms"), idx + 1 < cliArgs.count, let v = Int(cliArgs[idx + 1]) {
        aaInterval = max(200, min(5000, v))
    }
    runSocketServer(path: sock, autoApproveServer: aaServer, autoApproveIntervalMs: aaInterval)
}

let parsedCLI = parseArgsList(cliArgs)
if let errDict = parsedCLI.error {
    printJSONAndExit(errDict, code: parsedCLI.code)
}
guard let opts = parsedCLI.opts else {
    printJSONAndExit(["ok": false, "error": "parse_failed"], code: 1)
}

// Always route through the GUI-session GdevAX.app helper when its Unix socket is present
// so local Mac CLI and remote SSH/Feishu callers share one unified UI lease lock and AX trust.
if !opts.noSocket && (opts.viaSocket || !AXIsProcessTrusted() || FileManager.default.fileExists(atPath: opts.socketPath)) {
    if FileManager.default.fileExists(atPath: opts.socketPath) {
        let forwardArgs = cliArgs.filter { $0 != "--via-socket" }
        let forwardStdin = opts.messageStdin ? opts.message : (opts.titleStdin ? opts.title : "")
        if let (resDict, code) = callSocketServer(path: opts.socketPath, args: forwardArgs, stdinText: forwardStdin) {
            printJSONAndExit(resDict, code: code)
        }
    }
}

let (resDict, exitCode) = executeCommand(opts)
printJSONAndExit(resDict, code: exitCode)
