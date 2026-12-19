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
        let token = AXSidebarNavigator.beginClick()
        let frontApp = NSWorkspace.shared.frontmostApplication
        let frontBundleID = frontApp?.bundleIdentifier
        let frontPID = frontApp?.processIdentifier
        let frontHidden = frontApp?.isHidden ?? true

        workQueue.async {
            performFocus(
                notification, token: token,
                frontBundleID: frontBundleID,
                frontPID: frontPID,
                frontHidden: frontHidden
            )
        }
    }

    private static func performFocus(
        _ notification: NotchNotification, token: UUID,
        frontBundleID: String?,
        frontPID: pid_t?,
        frontHidden: Bool
    ) {
        guard AXSidebarNavigator.current(token) else { return }
        let ctx = notification.context

        // Prefer the actual nearest app, never an inherited terminal variable over a nonterminal host.
        let preferredHost = ctx.hostAppPaths.first { Bundle(url: URL(fileURLWithPath: $0))?.bundleIdentifier != "io.notiheader.app" }
        let hostBundle = preferredHost.flatMap { Bundle(url: URL(fileURLWithPath: $0))?.bundleIdentifier }
        let target = resolveTargetApp(preferredHost: preferredHost, ctx: ctx, bundleIDs: notification.bundleIDs)

        // 4. Check if target app is already frontmost with a visible window.
        let alreadyFrontVisible: Bool = {
            guard let frontPID, let target, let bid = target.bundleID, frontBundleID == bid,
                  NSRunningApplication(processIdentifier: frontPID)?.bundleURL?.standardizedFileURL.resolvingSymlinksInPath() ==
                    target.url.standardizedFileURL.resolvingSymlinksInPath() else { return false }
            return !frontHidden && hasVisibleOnScreenWindow(pid: frontPID)
        }()

        if let target, let bid = target.bundleID,
           let url = LaunchRouting.nativeURL(agent: notification.agentID, target: bid, id: notification.sessionID, context: ctx, hostBundle: hostBundle,
                localSession: { LaunchRouting.localSessionExists(agent: $0, id: $1, context: ctx) },
                existingPanel: { origin in
                    guard NSRunningApplication.runningApplications(withBundleIdentifier: LaunchRouting.iTerm).contains(where: { $0.bundleURL?.standardizedFileURL == target.url.standardizedFileURL }),
                          let tty = origin.tty else { return false }
                    // Require a still-living process of the captured TTY + same executable; don't
                    // select by tty or index. iTerm itself resolves the complete original GUID.
                    return origin.ancestry.contains { process in
                        guard process.pid > 1, let path = process.path else { return false }
                        return ProcessTree.path(pid: process.pid) == path && ProcessTree.tty(pid: process.pid) == tty
                    }
                }),
           LaunchRouting.canOpenSessionURL(url, declaredSchemes: target.urlSchemes) {
            guard AXSidebarNavigator.current(token) else { return }
            let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
            unhideIfNeeded(bundleID: bid)
            NSWorkspace.shared.open([url], withApplicationAt: target.url, configuration: cfg) { app, error in
                guard AXSidebarNavigator.current(token) else { return }
                if error != nil || app?.bundleIdentifier != bid {
                    Log.info("FocusJumper: native request rejected; source activation only (\(bid))")
                    activateApp(at: target.url, bundleID: bid)
                } else {
                    // A handler accepted delivery; only the visible destination can prove a hit.
                    Log.info("FocusJumper: native request delivered; destination unverified (\(bid))")
                }
            }
            return
        }

        if let target {
            var probed = false
            let sidebarTarget = SidebarTarget.eligible(
                agent: notification.agentID, target: target.bundleID, sessionID: notification.sessionID,
                context: ctx, hostBundle: hostBundle,
                knownTerminalHost: ctx.hostAppPaths.contains { knownTerminalApps.contains(($0 as NSString).lastPathComponent) },
                registeredBundles: notification.bundleIDs, probe: { probed = true; return AXSidebarNavigator.allowsAccess(to: $0) }
            )
            let identity = sidebarTarget.flatMap { t -> SidebarIdentity? in
                if t == .doubao, ctx.officialDoubaoStop == true { return SidebarIdentity(title:"") }
                return notification.sessionID.flatMap { lookupSessionTitle(agentID: t.agentID, sessionID: $0) }
            }
            if let fixed = target.bundleID.flatMap(SidebarTarget.init(rawValue:)) {
                let stage = sidebarTarget == nil ? (probed ? "permissionUnavailable" : "originRejected") : (identity == nil ? "noUniqueTitle" : (identity?.title.isEmpty == true ? "eligibleAuthoritativeID" : "eligibleTitleResolved"))
                Log.info("SidebarRoute target=\(fixed.agentID) stage=route result=\(stage)")
            }
            let label = target.bundleID ?? target.url.lastPathComponent
            if alreadyFrontVisible {
                if let sidebarTarget, let identity, let sid = notification.sessionID, let frontPID {
                    DispatchQueue.main.async {
                        AXSidebarNavigator.focusSessionWithRetry(pid: frontPID, target: sidebarTarget, title: identity.title, project: identity.project, sessionID: sid, token: token)
                    }
                } else {
                    Log.info("FocusJumper: \(label) is already frontmost, no-op")
                }
                return
            }

            // Always activate first; inability to execute AX navigation is not
            // an error for ordinary app activation and never triggers a prompt.
            guard AXSidebarNavigator.current(token) else { return }
            activateApp(at: target.url, bundleID: target.bundleID) { app in
                guard let app, let sidebarTarget, app.bundleIdentifier == sidebarTarget.rawValue,
                      app.bundleURL?.standardizedFileURL.resolvingSymlinksInPath() == target.url.standardizedFileURL.resolvingSymlinksInPath(),
                      let identity, let sid = notification.sessionID else { return }
                let pid = app.processIdentifier
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) {
                    AXSidebarNavigator.focusSessionWithRetry(pid: pid, target: sidebarTarget, title: identity.title, project: identity.project, sessionID: sid, token: token)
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

        var urlSchemes: Set<String> {
            guard let schemes = Bundle(url: url)?.infoDictionary?["CFBundleURLTypes"] as? [[String: Any]] else { return [] }
            return Set(schemes.flatMap { ($0["CFBundleURLSchemes"] as? [String]) ?? [] })
        }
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

    private static func activateApp(
        at url: URL,
        bundleID: String?,
        onOpened: ((NSRunningApplication?) -> Void)? = nil
    ) {
        unhideIfNeeded(bundleID: bundleID)
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        // Always go through LaunchServices (`openApplication`) instead of `NSRunningApplication.activate`,
        // because macOS 14+ silently ignores cooperative `activate` from background `.accessory` apps.
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { app, err in
            if let err {
                Log.info("FocusJumper openApplication failed for \(url.path): \(err)")
            }
            onOpened?(err == nil ? app : nil)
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

    private struct SidebarIdentity { let title: String; var project: String? = nil }
    private static func lookupSessionTitle(agentID: String, sessionID: String) -> SidebarIdentity? {
        switch agentID {
        case "antigravity":
            // The CLI/IDE and other hosts also have summary databases. They
            // cannot establish that a desktop sidebar owns this conversation.
            let rows = SQLiteReader.rows(db: Paths.expand("~/.gemini/antigravity/conversation_summaries.db"),
                                         sql: "SELECT title FROM conversation_summaries WHERE conversation_id = ? LIMIT 1",
                                         args: [sessionID])
            return (rows.first?.first).map { SidebarIdentity(title:$0) }
        case "qwen":
            var result: SidebarIdentity?
            let files = FileGlob.expand("~/Library/Application Support/Qianwen/qwen-agent/*/projects/*/sessions/sessions.json")
            func projectKey(_ file: String) -> String {
                URL(fileURLWithPath:file).deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
            }
            for file in files {
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: file)),
                      let json = JSONValue.parse(data),
                      case .array(let threads) = json["threads"] else { continue }
                let entries = threads.map { (id:$0.string(at:"id") ?? "", title:$0.string(at:"title") ?? "") }
                guard entries.contains(where: { $0.id == sessionID }) else { continue }
                let project = projectKey(file)
                guard result == nil, files.filter({ projectKey($0) == project }).count == 1,
                      let title = SidebarEvidence.qwenIndexTitle(entries,sessionID:sessionID) else { return nil }
                result = SidebarIdentity(title:title,project:project)
            }
            return result
        case "doubao":
            return lookupDoubaoSessionTitle(sessionID: sessionID).map { SidebarIdentity(title:$0) }
        default:
            return nil
        }
    }

    /// Reads DoubaoWork's conversation title for `sessionID` from Chromium's IndexedDB `.log`
    /// (V8 serialized object containing `conversation_id` + `name`); never substitutes a message body.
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
        return bestTitle
    }

}
