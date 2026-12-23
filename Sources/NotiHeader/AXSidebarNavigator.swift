import AppKit
import ApplicationServices
import Darwin
import Foundation
import NotiCore

/// Uses macOS Accessibility (`AXUIElement`) to detect the currently open conversation and
/// switch to a specific sidebar conversation in Electron/Chromium desktop apps (Antigravity,
/// Qianwen, DoubaoWork, etc.) that do not expose a session deep-link URL scheme.
enum AXSidebarNavigator {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var primedPIDs = Set<pid_t>()

    typealias Target = SidebarTarget
    enum PermissionStatus: String, Equatable {
        case allowedNow, unavailableNow, runtimeUnavailable, notInstalled
    }

    // Gate the settings entry on both OS availability and the runtime API.
    static var usesPerTargetPermission: Bool { targetOptionKey != nil }

    // The 27.2 build SDK does not declare the 27.3 public SDK key. Resolve its
    // exported CFString on 27.3+ and fail closed if the runtime lacks it.
    // No guessed string, wildcard/all-app key, or private TCC calls.
    private static let targetOptionKey: String? = {
        guard #available(macOS 27.3, *),
              let framework = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY | RTLD_LOCAL),
              let symbol = dlsym(framework, "kAXTrustedCheckOptionTargetBundleIdentifier"),
              let value = symbol.assumingMemoryBound(to: CFString?.self).pointee else { return nil }
        // Keep this system framework loaded for the duration of the process.
        return value as String
    }()

    /// No prompt-capable entrypoint and no global fallback. A missing runtime
    /// symbol means unknown, never trusted (even if the app has legacy global AX).
    static func allowsAccess(to target: Target) -> Bool? { allowsAccess(toBundleID: target.rawValue) }

    private static func allowsAccess(toBundleID bundleID: String) -> Bool? {
        guard let key = targetOptionKey else { return nil }
        let options: [String: Any] = [
            key: bundleID,
            kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: kCFBooleanFalse!
        ]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    static func status(for target: Target) -> PermissionStatus {
        guard target.isInstalled else { return .notInstalled }
        guard let allowed = allowsAccess(to: target) else { return .runtimeUnavailable }
        return allowed ? .allowedNow : .unavailableNow
    }

    @MainActor private static var lastReported: [Target: PermissionStatus] = [:]

    /// Evaluate inside the signed application, not a verifier or a helper.
    /// Report only the three fixed identifiers/statuses, never window titles,
    /// notification content, accounts, session IDs, or any contacted app UI.
    @MainActor static func statusSnapshot() -> [Target: PermissionStatus] {
        let statuses = Dictionary(uniqueKeysWithValues: Target.allCases.map { ($0, status(for: $0)) })
        if statuses != lastReported {
            lastReported = statuses
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev"
            let line = Target.allCases.compactMap { t in statuses[t].map { t.rawValue + "=" + $0.rawValue } }.joined(separator: " ")
            Log.info("NotiHeader per-target snapshot build=\(build) pid=\(ProcessInfo.processInfo.processIdentifier) \(line)")
        }
        return statuses
    }

    @MainActor
    static func openPermissionSettings() {
        // On the tested 27.3 system, this legacy URL resolves to System & App
        // Protection Override. It still opens Accessibility on older systems.
        for raw in [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension",
            "x-apple.systempreferences:"
        ] {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) { return }
        }
        Log.info("Accessibility settings: no settings URL accepted")
    }

    static func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    private static func permits(pid: pid_t, target: Target) -> Bool { permits(pid: pid, bundleID: target.rawValue) }

    private static func permits(pid: pid_t, bundleID: String) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundleID
            && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            && allowsAccess(toBundleID: bundleID) == true
    }

    /// Return true only for a verified app that newly enabled its Chromium AX
    /// tree. Never prime sibling or unrelated apps as a side effect of polling.
    @discardableResult
    private static func prime(pid: pid_t, bundleID: String) -> Bool {
        guard permits(pid: pid, bundleID: bundleID) else { return false }
        let appEl = AXUIElementCreateApplication(pid)
        let manual = AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let enhanced = AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        guard manual == .success || enhanced == .success else { return false }
        lock.lock()
        let inserted = primedPIDs.insert(pid).inserted
        lock.unlock()
        return inserted
    }

    private static let routeQueue = DispatchQueue(label:"io.notiheader.axroute",qos:.userInitiated)
    nonisolated(unsafe) private static var newestClick = UUID()
    static func beginClick() -> UUID {
        let token = UUID()
        lock.lock(); newestClick = token; lock.unlock()
        return token
    }
    static func current(_ token: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }; return token == newestClick
    }
    static func focusSessionWithRetry(pid: pid_t, target: Target, title: String, project: String?, sessionID: String, token: UUID) {
        guard current(token) else { return }
        routeQueue.async {
            run(pid:pid,target:target,title:title,project:project,id:sessionID.lowercased(),token:token,pass:0)
        }
    }
    private static func run(pid: pid_t, target: Target, title: String, project: String?, id: String, token: UUID, pass: Int) {
        guard current(token) else { return }
        func trace(_ text: String) {
            Log.info("SidebarRoute target=\(target.agentID) click=\(token.uuidString.prefix(8)) \(text)")
        }
        func retry(_ reason: String) {
            trace("stage=inspect pass=\(pass+1) result=\(reason)")
            if pass < 2 {
                routeQueue.asyncAfter(deadline:.now()+0.35) {
                    run(pid:pid,target:target,title:title,project:project,id:id,token:token,pass:pass+1)
                }
            }
        }
        guard permits(pid:pid,target:target) else { retry("notFrontOrNotPermitted"); return }
        let officialDoubao = target == .doubao && title.isEmpty
        // No enhancement setters or repeated retries after the OS refuses an
        // AX request for a renderer node on the officially keyed route.
        if !officialDoubao && pass == 0 && prime(pid:pid,bundleID:target.rawValue) { retry("treePrimed"); return }
        var denied = false
        guard let before = currentDocument(pid,target:target,
                  onAPIDisabled:officialDoubao ? { denied = true } : nil) else {
            if denied { trace("stage=inspect result=apiDisabled_sourceOnly") }
            else { retry("noUniqueDocument") }
            return
        }
        guard SidebarEvidence.hasExpectedProject(target,document:before.url,expected:project) else {
            trace("stage=scope result=differentOrUnknownProject"); return
        }
        if SidebarEvidence.currentID(target, document:before.url) == id {
            trace("stage=landing result=alreadyAtExactDocument"); return
        }
        let scan = exactRows(before,target:target,title:title,project:project,id:id)
        trace("stage=row role=\(target == .qianwen ? "button" : "link") nodes=\(scan.nodes) controls=\(scan.roles) matches=\(scan.matches) actionable=\(scan.row == nil ? 0 : 1) complete=\(scan.complete)")
        guard scan.complete, scan.matches == 1, let row = scan.row else {
            if scan.matches < 2 && (!scan.complete || scan.matches == 0) { retry("noUniqueRow") }
            return
        }
        guard current(token), permits(pid:pid,target:target), let still = currentDocument(pid,target:target),
              CFEqual(still.element,before.element), still.url == before.url else { trace("stage=action result=scopeChanged"); return }
        let err = AXUIElementPerformAction(row,kAXPressAction as CFString)
        trace("stage=action result=\(err.rawValue)")
        guard err == .success else { return }
        verifyLanding(pid:pid,target:target,project:project,id:id,token:token,final:false)
    }
    private static func verifyLanding(pid: pid_t, target: Target, project: String?, id: String, token: UUID, final: Bool) {
        routeQueue.asyncAfter(deadline:.now() + (final ? 0.85 : 0.30)) {
            guard current(token), permits(pid:pid,target:target) else {
                Log.info("SidebarRoute target=\(target.agentID) click=\(token.uuidString.prefix(8)) stage=landing result=scopeChanged"); return
            }
            let active = currentDocument(pid,target:target).flatMap { doc -> String? in
                guard SidebarEvidence.hasExpectedProject(target,document:doc.url,expected:project) else { return nil }
                return SidebarEvidence.currentID(target,document:doc.url)
            }
            // Only the real verified document route proves a destination, never
            // mere focus, selected ancestry or delivery of a press.
            if active != id && !final { verifyLanding(pid:pid,target:target,project:project,id:id,token:token,final:true); return }
            let result = active == id ? "exactDocument" : (active == nil ? "unknownDocument" : "differentDocument")
            Log.info("SidebarRoute target=\(target.agentID) click=\(token.uuidString.prefix(8)) stage=landing result=\(result)")
        }
    }

    // MARK: - Orca tabs

    /// Presses the tab of one chat in the Orca workspace on screen. Does nothing unless exactly one tab
    /// has that title. Retries while Orca comes forward, switches workspace and builds its AX tree.
    static func selectOrcaTab(title: String, token: UUID, pass: Int = 0, report: @escaping (String) -> Void) {
        routeQueue.asyncAfter(deadline: .now() + 0.35) {
            guard current(token) else { report("superseded"); return }
            let bundleID = ProcessTree.orcaBundleID
            guard allowsAccess(toBundleID: bundleID) == true else { report("notPermitted"); return }
            func retry(_ reason: String) {
                guard pass < 5 else { report(reason); return }
                selectOrcaTab(title: title, token: token, pass: pass + 1, report: report)
            }
            guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  permits(pid: pid, bundleID: bundleID) else { retry("notFront"); return }
            if prime(pid: pid, bundleID: bundleID) { retry("treePrimed"); return }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.35)
            guard let window = focusedOrMainWindow(of: app), let bounds = frame(of: window) else { retry("noWindow"); return }
            // Tab strips sit in the title bar row; skipping everything below keeps long chats out of the walk.
            let titleBar = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: 60)
            var tabs = 0, matches: [AXUIElement] = []
            let complete = boundedWalk(window, limit: 3000, depthLimit: 72, seconds: 2.5) { el, _, _ in
                if let f = frame(of: el), !f.isEmpty, !f.intersects(titleBar) { return .prune }
                guard stringAttr(el, kAXRoleDescriptionAttribute) == "sortable" else { return .descend }
                tabs += 1
                let names = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap { stringAttr(el, $0) }
                if names.contains(where: { OrcaRouting.isTab(named: $0, titled: title) }) { matches.append(el) }
                return .prune
            }
            guard complete, matches.count == 1 else {
                let reason = "noUniqueTab tabs=\(tabs) matches=\(matches.count) complete=\(complete)"
                if matches.count > 1 { report(reason) } else { retry(reason) }
                return
            }
            guard current(token), permits(pid: pid, bundleID: bundleID) else { report("superseded"); return }
            let error = AXUIElementPerformAction(matches[0], kAXPressAction as CFString)
            report(error == .success ? "pressed" : "pressFailed_\(error.rawValue)")
        }
    }

    // MARK: - AX helpers

    static func focusedOrMainWindow(of appEl: AXUIElement) -> AXUIElement? {
        for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(appEl, attr as CFString, &ref) == .success, let ref {
                return (ref as! AXUIElement)
            }
        }
        return nil
    }

    static func supportsPress(_ el: AXUIElement) -> Bool {
        var actionsRef: CFArray?
        guard AXUIElementCopyActionNames(el, &actionsRef) == .success,
              let actions = actionsRef as? [String] else { return false }
        return actions.contains(kAXPressAction as String)
    }

    static func stringAttr(_ el: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    static func frame(of el: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef else { return nil }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &sz) else { return nil }
        return CGRect(origin: pt, size: sz)
    }

}

extension SidebarTarget {
    var isInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: rawValue) != nil }
    func title(en: Bool) -> String {
        switch self {
        case .antigravity: return "Antigravity"
        case .qianwen: return en ? "Qianwen" : "千问"
        case .doubao: return en ? "Doubao Work" : "豆包工作"
        }
    }
}
