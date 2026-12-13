import AppKit
import ApplicationServices
import Foundation
import NotiCore

/// Jumps back to the originating terminal tab (iTerm2 / Terminal.app) or desktop app/session
/// (WorkBuddy, Codex Desktop, Antigravity, Qianwen, DoubaoWork, Warp, Orca, Ghostty, VS Code, Cursor).
///
/// Smart focus behavior:
/// 1. Checks whether the user is ALREADY viewing the target app & session — if so, does nothing.
/// 2. Uses `sessionDeepLink` (e.g. `workbuddy://chat/<id>`, `codex://threads/<id>`) when available
///    to navigate directly to the exact session.
/// 3. Uses `NSWorkspace.openApplication` (LaunchServices) so background `.accessory` apps reliably
///    raise and unminimize target apps on macOS 14+.
enum FocusJumper {
    private static let workQueue = DispatchQueue(label: "notiheader.focus", qos: .userInitiated)

    /// Desktop apps whose sidebar supports AX session switching.
    private static let axSidebarBundleIDs: Set<String> = [
        "com.google.antigravity",
        "com.alibaba.tongyi",
        "com.work.pc.doubao",
        "com.bot.pc.doubao",
    ]

    private static func supportsAXSidebar(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return axSidebarBundleIDs.contains(bundleID)
    }

    private static let knownTerminalApps: Set<String> = [
        "iTerm.app", "Terminal.app", "Warp.app", "Ghostty.app",
        "Alacritty.app", "kitty.app", "WezTerm.app", "Orca.app",
        "Hyper.app", "Tabby.app", "Rio.app",
    ]

    private static let termProgramToBundleID: [String: String] = [
        "iTerm.app":      "com.googlecode.iterm2",
        "Apple_Terminal": "com.apple.Terminal",
        "WarpTerminal":   "dev.warp.Warp-Stable",
        "ghostty":        "com.mitchellh.ghostty",
        "WezTerm":        "com.github.wez.wezterm",
        "vscode":         "com.microsoft.VSCode",
        "cursor":         "com.todesktop.230313mzl4w4u92",
        "Hyper":          "co.zeit.hyper",
    ]

    static func focus(_ notification: NotchNotification) {
        let frontApp = NSWorkspace.shared.frontmostApplication
        let frontBundleID = frontApp?.bundleIdentifier
        let frontPID = frontApp?.processIdentifier
        let frontHidden = frontApp?.isHidden ?? true

        workQueue.async {
            performFocus(
                notification,
                frontBundleID: frontBundleID,
                frontPID: frontPID,
                frontHidden: frontHidden
            )
        }
    }

    private static func performFocus(
        _ notification: NotchNotification,
        frontBundleID: String?,
        frontPID: pid_t?,
        frontHidden: Bool
    ) {
        let ctx = notification.context

        // 1. Inspect host .app bundles from process ancestry, preferring terminals if present.
        let hostApps = ctx.hostAppPaths
        let terminalHost = hostApps.first(where: { knownTerminalApps.contains(($0 as NSString).lastPathComponent) })
        let preferredHost = terminalHost ?? hostApps.first

        // 2. Precise tab focus for iTerm2 and Apple Terminal (with already-focused no-op check).
        if isITerm(hostApp: preferredHost, ctx: ctx) {
            let alreadyFront = frontBundleID == "com.googlecode.iterm2"
            if focusITerm(tty: ctx.tty, sessionID: ctx.itermSessionID, alreadyFront: alreadyFront) { return }
        }
        if isAppleTerminal(hostApp: preferredHost, ctx: ctx) {
            let alreadyFront = frontBundleID == "com.apple.Terminal"
            if focusAppleTerminal(tty: ctx.tty, alreadyFront: alreadyFront) { return }
        }

        // 3. Resolve the target desktop app URL and bundle ID.
        let target = resolveTargetApp(preferredHost: preferredHost, ctx: ctx, bundleIDs: notification.bundleIDs)
        let hostedByOtherApp = target?.bundleID.map { !notification.bundleIDs.contains($0) } ?? false
        let isRunningInHostOrTerminal = terminalHost != nil || ctx.tty != nil || ctx.termProgram != nil || hostedByOtherApp

        // 4. Check if target app is already frontmost with a visible window.
        let alreadyFrontVisible: Bool = {
            guard let frontPID, let bid = target?.bundleID, frontBundleID == bid else { return false }
            return !frontHidden && hasVisibleOnScreenWindow(pid: frontPID)
        }()

        // 5. Session-level deep link (WorkBuddy, Codex Desktop — only when not running inside a terminal/host app).
        if !isRunningInHostOrTerminal,
           let linkStr = notification.sessionDeepLink,
           let deepLinkURL = URL(string: linkStr) {
            if alreadyFrontVisible, let frontPID,
               isFrontWindowAlreadyOnSession(notification: notification, pid: frontPID) {
                Log.info("FocusJumper: already on target session (\(notification.agentID)/\(notification.sessionID ?? "")), no-op")
                return
            }
            Log.info("FocusJumper: opening session deep link \(linkStr)")
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            if let appURL = target?.url {
                unhideIfNeeded(bundleID: target?.bundleID)
                NSWorkspace.shared.open([deepLinkURL], withApplicationAt: appURL, configuration: cfg) { _, err in
                    if let err { Log.info("FocusJumper open deepLink failed: \(err)") }
                }
            } else {
                NSWorkspace.shared.open(deepLinkURL)
            }
            return
        }

        // 6. Regular desktop apps (Orca, Antigravity, Qianwen, DoubaoWork, Warp, etc.):
        //    Only run AX sidebar navigation for supported desktop chat apps (not Orca/terminals).
        if let target {
            let canAXSwitch = supportsAXSidebar(bundleID: target.bundleID)
            let sessionTitle = canAXSwitch
                ? notification.sessionID.flatMap { lookupSessionTitle(agentID: notification.agentID, sessionID: $0) }
                : nil
            let label = target.bundleID ?? target.url.lastPathComponent
            if alreadyFrontVisible {
                if let title = sessionTitle, !title.isEmpty, let frontPID {
                    DispatchQueue.main.async {
                        AXSidebarNavigator.focusSessionWithRetry(pid: frontPID, title: title, label: label)
                    }
                } else {
                    Log.info("FocusJumper: \(label) is already frontmost, no-op")
                }
                return
            }

            activateApp(at: target.url, bundleID: target.bundleID)
            if let title = sessionTitle, !title.isEmpty, let bid = target.bundleID {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first {
                        AXSidebarNavigator.focusSessionWithRetry(pid: running.processIdentifier, title: title, label: label)
                    }
                }
            }
            return
        }

        Log.info("FocusJumper: could not locate target app for \(notification.agentID)")
    }

    // MARK: - Target resolution & reliable macOS 14+ activation

    private struct TargetApp {
        let url: URL
        let bundleID: String?
    }

    /// Only allow launching apps from standard Applications directories (or already-running apps / known agent bundles)
    /// so an untrusted path cannot trick FocusJumper into executing an arbitrary bundle.
    private static func isSafeAppBundle(at url: URL, bundleID: String?, allowedBundleIDs: [String]) -> Bool {
        let std = url.standardizedFileURL.path
        let userApps = Paths.home.appendingPathComponent("Applications").path + "/"
        let inStandardDir = std.hasPrefix("/Applications/")
            || std.hasPrefix("/System/Applications/")
            || std.hasPrefix("/System/Library/CoreServices/")
            || std.hasPrefix(userApps)
        guard inStandardDir else { return false }
        if let bid = bundleID {
            if allowedBundleIDs.contains(bid) { return true }
            if !NSRunningApplication.runningApplications(withBundleIdentifier: bid).isEmpty { return true }
            if knownTerminalApps.contains(url.lastPathComponent) { return true }
        }
        return false
    }

    private static func resolveTargetApp(preferredHost: String?, ctx: LaunchContext, bundleIDs: [String]) -> TargetApp? {
        if let appPath = preferredHost, FileManager.default.fileExists(atPath: appPath) {
            let url = URL(fileURLWithPath: appPath)
            let bid = Bundle(url: url)?.bundleIdentifier
            if isSafeAppBundle(at: url, bundleID: bid, allowedBundleIDs: bundleIDs) {
                return TargetApp(url: url, bundleID: bid)
            }
        }
        if let bid = ctx.bundleID, !bid.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid),
           isSafeAppBundle(at: url, bundleID: bid, allowedBundleIDs: bundleIDs) {
            return TargetApp(url: url, bundleID: bid)
        }
        if let tp = ctx.termProgram, let bid = termProgramToBundleID[tp],
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
            return TargetApp(url: url, bundleID: bid)
        }
        for bid in bundleIDs {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                return TargetApp(url: url, bundleID: bid)
            }
        }
        return nil
    }

    private static func unhideIfNeeded(bundleID: String?) {
        guard let bundleID else { return }
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) where app.isHidden {
            app.unhide()
        }
    }

    private static func activateApp(at url: URL, bundleID: String?) {
        unhideIfNeeded(bundleID: bundleID)
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        // Always go through LaunchServices (`openApplication`) instead of `NSRunningApplication.activate`,
        // because macOS 14+ silently ignores cooperative `activate` from background `.accessory` apps.
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, err in
            if let err {
                Log.info("FocusJumper openApplication failed for \(url.path): \(err)")
            }
        }
    }

    // MARK: - Already-focused & session-match checks

    /// Checks whether the app currently has at least one standard (layer 0) on-screen window.
    /// Does not require Screen Recording or Accessibility permissions.
    private static func hasVisibleOnScreenWindow(pid: pid_t) -> Bool {
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else {
            return true
        }
        for w in list {
            guard let ownerPID = w[kCGWindowOwnerPID as String] as? pid_t, ownerPID == pid else { continue }
            let layer = (w[kCGWindowLayer as String] as? Int) ?? 0
            if layer == 0 { return true }
        }
        return false
    }

    private static func isFrontWindowAlreadyOnSession(notification: NotchNotification, pid: pid_t) -> Bool {
        guard AXSidebarNavigator.isTrusted, let sid = notification.sessionID, !sid.isEmpty else { return false }
        if let sessionTitle = lookupSessionTitle(agentID: notification.agentID, sessionID: sid),
           !sessionTitle.isEmpty {
            return AXSidebarNavigator.isAlreadyViewing(pid: pid, title: sessionTitle)
        }
        return AXSidebarNavigator.isAlreadyViewing(pid: pid, title: sid)
    }

    private static func lookupSessionTitle(agentID: String, sessionID: String) -> String? {
        switch agentID {
        case "workbuddy":
            let rows = SQLiteReader.rows(
                db: Paths.expand("~/.workbuddy/workbuddy.db"),
                sql: "SELECT COALESCE(NULLIF(custom_title,''), title) FROM sessions WHERE id = ? LIMIT 1",
                args: [sessionID]
            )
            return rows.first?.first
        case "codex":
            let rows = SQLiteReader.rows(
                db: Paths.expand("~/.codex/state_5.sqlite"),
                sql: "SELECT title FROM threads WHERE id = ? LIMIT 1",
                args: [sessionID]
            )
            return rows.first?.first
        case "antigravity":
            var dbPaths = [
                Paths.expand("~/.gemini/antigravity/conversation_summaries.db"),
                Paths.expand("~/.gemini/antigravity-cli/conversation_summaries.db"),
                Paths.expand("~/.gemini/antigravity-ide/conversation_summaries.db"),
            ]
            dbPaths.append(contentsOf: FileGlob.expand("~/Library/Application Support/orca/agy-sessions/*/conversation_summaries.db"))
            for db in dbPaths where FileManager.default.fileExists(atPath: db) {
                let rows = SQLiteReader.rows(
                    db: db,
                    sql: "SELECT title FROM conversation_summaries WHERE conversation_id = ? LIMIT 1",
                    args: [sessionID]
                )
                if let t = rows.first?.first, !t.isEmpty { return t }
            }
            return nil
        case "qwen":
            for file in FileGlob.expand("~/Library/Application Support/Qianwen/qwen-agent/*/projects/*/sessions/sessions.json") {
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: file)),
                      let json = JSONValue.parse(data),
                      case .array(let threads) = json["threads"] else { continue }
                for t in threads where t.string(at: "id") == sessionID {
                    if let title = t.string(at: "title"), !title.isEmpty { return title }
                }
            }
            return nil
        case "doubao":
            return lookupDoubaoSessionTitle(sessionID: sessionID)
        default:
            return nil
        }
    }

    /// Reads DoubaoWork's conversation title for `sessionID` from Chromium's IndexedDB `.log`
    /// (V8 serialized object containing `conversation_id` + `name`), falling back to `assignment.md`.
    private static func lookupDoubaoSessionTitle(sessionID: String) -> String? {
        let logFiles = FileGlob.expand("~/Library/Application Support/DoubaoWork/Default/IndexedDB/chrome_doubaowork-chat_0.indexeddb.leveldb/*.log")
        let sidBytes = Data(sessionID.utf8)
        let convKey = Data("conversation_id".utf8)
        let nameKey = Data([0x22, 0x04, 0x6E, 0x61, 0x6D, 0x65]) // V8 OneByteString "name"

        var bestTitle: String?
        for file in logFiles.sorted() {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: file)) else { continue }
            var searchStart = data.startIndex
            while let r = data.range(of: sidBytes, in: searchStart..<data.endIndex) {
                searchStart = r.upperBound
                let lookbackStart = max(data.startIndex, r.lowerBound - 28)
                guard data.range(of: convKey, in: lookbackStart..<r.lowerBound) != nil else { continue }

                var chunkEnd = min(data.endIndex, r.upperBound + 240)
                if let nextConv = data.range(of: convKey, in: r.upperBound..<chunkEnd) {
                    chunkEnd = nextConv.lowerBound
                }
                guard let nameRange = data.range(of: nameKey, in: r.upperBound..<chunkEnd) else { continue }
                var off = nameRange.upperBound
                if off < chunkEnd && data[off] == 0x00 { off += 1 } // V8 kPadding
                guard off < chunkEnd else { continue }
                let tag = data[off]; off += 1
                guard tag == 0x63 || tag == 0x22 else { continue }

                // Decode V8 unsigned varint byte length.
                var byteLen = 0
                var shift = 0
                while off < chunkEnd {
                    let b = data[off]; off += 1
                    byteLen |= Int(b & 0x7F) << shift
                    shift += 7
                    if b < 0x80 { break }
                    if shift > 28 { byteLen = 0; break }
                }
                guard byteLen > 0, off + byteLen <= chunkEnd else { continue }
                let raw = data[off..<(off + byteLen)]
                let decoded: String? = (tag == 0x63)
                    ? String(data: raw, encoding: .utf16LittleEndian)
                    : String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1)
                if let t = decoded?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                    bestTitle = t
                }
            }
        }
        if let bestTitle { return bestTitle }

        // Fallback: first user prompt in assignment.md
        let assignPattern = "~/Library/Application Support/DoubaoWork/Default/.doubaowork/agent_mode/workspace/.sessions/\(sessionID)/agents/*/system/assignment.md"
        if let path = FileGlob.expand(assignPattern).first,
           let content = try? String(contentsOfFile: path, encoding: .utf8) {
            let lines = content.components(separatedBy: .newlines)
            for i in 0..<lines.count where lines[i].hasPrefix("## [") {
                if i + 1 < lines.count {
                    let prompt = lines[i + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !prompt.isEmpty { return prompt }
                }
            }
        }
        return nil
    }

    // MARK: - Terminal tab focus (with already-on-tab no-op check)

    private static func isITerm(hostApp: String?, ctx: LaunchContext) -> Bool {
        if hostApp?.hasSuffix("/iTerm.app") == true { return true }
        if ctx.bundleID == "com.googlecode.iterm2" { return true }
        if ctx.termProgram == "iTerm.app" || ctx.itermSessionID != nil { return true }
        return false
    }

    private static func isAppleTerminal(hostApp: String?, ctx: LaunchContext) -> Bool {
        if hostApp?.hasSuffix("/Terminal.app") == true { return true }
        if ctx.bundleID == "com.apple.Terminal" { return true }
        if ctx.termProgram == "Apple_Terminal" { return true }
        return false
    }

    private static func focusITerm(tty: String?, sessionID: String?, alreadyFront: Bool) -> Bool {
        let escapedTTY = appleScriptEscape(tty ?? "")
        let uid = sessionID?.split(separator: ":").last.map(String.init) ?? ""
        let escapedUID = appleScriptEscape(uid)
        guard !escapedTTY.isEmpty || !escapedUID.isEmpty else {
            if alreadyFront { return true }
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.googlecode.iterm2") {
                activateApp(at: url, bundleID: "com.googlecode.iterm2")
                return true
            }
            return false
        }
        let checkAlready = alreadyFront ? """
            try
                set curS to current session of current tab of front window
                if ("\(escapedUID)" is not "" and unique id of curS is "\(escapedUID)") or ("\(escapedTTY)" is not "" and tty of curS is "\(escapedTTY)") then
                    return "already"
                end if
            end try
        """ : ""
        let script = """
        tell application "iTerm2"
            \(checkAlready)
            repeat with w in windows
                repeat with t in tabs of w
                    repeat with s in sessions of t
                        if ("\(escapedUID)" is not "" and unique id of s is "\(escapedUID)") or ("\(escapedTTY)" is not "" and tty of s is "\(escapedTTY)") then
                            select w
                            select t
                            select s
                            activate
                            return "ok"
                        end if
                    end repeat
                end repeat
            end repeat
        end tell
        """
        let res = runAppleScript(script)
        return res == "ok" || res == "already"
    }

    private static func focusAppleTerminal(tty: String?, alreadyFront: Bool) -> Bool {
        let escapedTTY = appleScriptEscape(tty ?? "")
        guard !escapedTTY.isEmpty else {
            if alreadyFront { return true }
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
                activateApp(at: url, bundleID: "com.apple.Terminal")
                return true
            }
            return false
        }
        let checkAlready = alreadyFront ? """
            try
                if tty of selected tab of front window is "\(escapedTTY)" then
                    return "already"
                end if
            end try
        """ : ""
        let script = """
        tell application "Terminal"
            \(checkAlready)
            repeat with w in windows
                repeat with t in tabs of w
                    if tty of t is "\(escapedTTY)" then
                        set selected of t to true
                        set index of w to 1
                        activate
                        return "ok"
                    end if
                end repeat
            end repeat
        end tell
        """
        let res = runAppleScript(script)
        return res == "ok" || res == "already"
    }

    private static func runAppleScript(_ source: String) -> String? {
        var error: NSDictionary?
        let script = NSAppleScript(source: source)
        let result = script?.executeAndReturnError(&error)
        if let error {
            Log.info("FocusJumper AppleScript error: \(error)")
            return nil
        }
        return result?.stringValue
    }

    private static func appleScriptEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
