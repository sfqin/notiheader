import AppKit
import ApplicationServices
import Foundation
import NotiCore

/// Uses macOS Accessibility (`AXUIElement`) to detect the currently open conversation and
/// switch to a specific sidebar conversation in Electron/Chromium desktop apps (Antigravity,
/// Qianwen, DoubaoWork, etc.) that do not expose a session deep-link URL scheme.
enum AXSidebarNavigator {
    enum Outcome: String {
        case alreadyActive
        case switchedByAXPress
        case switchedByClick
        case notFound
        case notTrusted
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var primedPIDs = Set<pid_t>()

    static var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    static func requestPermission() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: kCFBooleanTrue!] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    static func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    /// Pre-enables Chromium/Electron Accessibility trees on running AI desktop apps so the
    /// DOM tree is already hydrated when the user clicks a notch notification.
    static func primeRunningApps(bundleIDs: [String]) {
        guard isTrusted else { return }
        for bid in bundleIDs {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bid) {
                _ = prime(pid: app.processIdentifier)
            }
        }
    }

    /// Returns `true` if this PID was newly primed (meaning Chromium may need ~250ms to hydrate its AXWebArea).
    @discardableResult
    static func prime(pid: pid_t) -> Bool {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        lock.lock()
        let inserted = primedPIDs.insert(pid).inserted
        lock.unlock()
        return inserted
    }

    /// Checks whether the app's focused window is already displaying `title` (never clicks).
    static func isAlreadyViewing(pid: pid_t, title: String) -> Bool {
        guard isTrusted else { return false }
        let target = normalize(title)
        guard !target.isEmpty else { return false }

        prime(pid: pid)
        let appEl = AXUIElementCreateApplication(pid)
        guard let window = focusedOrMainWindow(of: appEl) else { return false }

        if let winTitle = stringAttr(window, kAXTitleAttribute), matches(winTitle, target: target) {
            return true
        }
        let winFrame = frame(of: window)
        var foundActive = false
        traverseSidebarAndHeader(root: window, winFrame: winFrame, maxNodes: 4000, maxDepth: 50) { el, _, _ in
            let text = elementText(el)
            guard !text.isEmpty, matches(text, target: target) else { return true }
            if let wf = winFrame, let ef = frame(of: el),
               ef.minX > wf.minX + wf.width * 0.20 && ef.minY < wf.minY + 150 {
                foundActive = true
                return false
            }
            if isSelectedOrCurrent(el) {
                foundActive = true
                return false
            }
            return true
        }
        return foundActive
    }

    /// Attempts to switch to `title` in the sidebar; automatically retries once after 300ms if
    /// Chromium's `AXWebArea` was just enabled and is still hydrating.
    static func focusSessionWithRetry(pid: pid_t, title: String, label: String) {
        guard isTrusted else {
            Log.info("FocusJumper: \(label) sidebar switch for '\(title)' -> notTrusted")
            return
        }
        let newlyPrimed = prime(pid: pid)
        if newlyPrimed {
            // Give Electron/Chromium 300ms to build its AXWebArea tree on first priming.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                let r = focusSessionOnce(pid: pid, title: title, label: label)
                if r == .notFound {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        _ = focusSessionOnce(pid: pid, title: title, label: label + " (retry)")
                    }
                }
            }
        } else {
            let r = focusSessionOnce(pid: pid, title: title, label: label)
            if r == .notFound {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                    _ = focusSessionOnce(pid: pid, title: title, label: label + " (retry)")
                }
            }
        }
    }

    @discardableResult
    static func focusSessionOnce(pid: pid_t, title: String, label: String) -> Outcome {
        guard isTrusted else { return .notTrusted }
        let target = normalize(title)
        guard !target.isEmpty else { return .notFound }

        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.5)
        prime(pid: pid)
        guard let window = focusedOrMainWindow(of: appEl) else {
            Log.info("FocusJumper: \(label) '\(title)' -> notFound (no window)")
            return .notFound
        }
        AXUIElementSetMessagingTimeout(window, 0.5)
        let winFrame = frame(of: window)

        var alreadyOpen = false
        var bestSidebarCandidate: (el: AXUIElement, text: String)?
        var fallbackCandidate: (el: AXUIElement, text: String)?
        var webAreas = 0
        var visited = 0
        var pruned = 0

        traverseSidebarAndHeader(root: window, winFrame: winFrame, maxNodes: 8000, maxDepth: 55) { el, v, p in
            visited = v; pruned = p
            let role = stringAttr(el, kAXRoleAttribute) ?? ""
            if role == "AXWebArea" { webAreas += 1 }

            let text = elementText(el)
            guard !text.isEmpty, matches(text, target: target) else { return true }

            let ef = frame(of: el)
            let isInSidebar: Bool = {
                guard let wf = winFrame, let ef else { return false }
                return ef.minX < wf.minX + wf.width * 0.42 && ef.width < wf.width * 0.55
            }()
            let isInMainHeader: Bool = {
                guard let wf = winFrame, let ef else { return false }
                return ef.minX > wf.minX + wf.width * 0.22 && ef.minY < wf.minY + 140
            }()

            if isInMainHeader {
                alreadyOpen = true
                return false
            }

            if isInSidebar {
                if isSelectedOrCurrent(el) {
                    alreadyOpen = true
                    return false
                }
                if bestSidebarCandidate == nil {
                    bestSidebarCandidate = (el, text)
                }
            } else if fallbackCandidate == nil {
                fallbackCandidate = (el, text)
            }
            return true
        }

        if alreadyOpen {
            Log.info("FocusJumper: \(label) '\(title)' -> alreadyActive (visited=\(visited), pruned=\(pruned), webAreas=\(webAreas))")
            return .alreadyActive
        }

        guard let picked = bestSidebarCandidate ?? fallbackCandidate else {
            Log.info("FocusJumper: \(label) '\(title)' -> notFound (visited=\(visited), pruned=\(pruned), webAreas=\(webAreas))")
            return .notFound
        }

        // 1. Try native AXPress on nearest pressable ancestor.
        if let clickable = nearestClickable(from: picked.el) {
            if isSelectedOrCurrent(clickable) {
                Log.info("FocusJumper: \(label) '\(title)' -> alreadyActive (clickable selected)")
                return .alreadyActive
            }
            if AXUIElementPerformAction(clickable, kAXPressAction as CFString) == .success {
                Log.info("FocusJumper: \(label) '\(title)' -> switchedByAXPress (matched='\(picked.text.prefix(40))', visited=\(visited))")
                return .switchedByAXPress
            }
        }

        // 2. Fallback for React `<div onClick>` elements without AXPress: synthetic CGEvent click at element center.
        //    Only allow synthetic mouse clicks for verified sidebar candidates to avoid clicking random UI controls.
        if let sidebarPicked = bestSidebarCandidate,
           let rect = clickableFrame(from: sidebarPicked.el), rect.width > 4, rect.height > 4 {
            let center = CGPoint(x: rect.midX, y: rect.midY)
            if postClick(at: center) {
                Log.info("FocusJumper: \(label) '\(title)' -> switchedByClick at (\(Int(center.x)),\(Int(center.y))) (matched='\(sidebarPicked.text.prefix(40))', visited=\(visited))")
                return .switchedByClick
            }
        }

        Log.info("FocusJumper: \(label) '\(title)' -> notFound (matched='\(picked.text.prefix(40))' but not clickable)")
        return .notFound
    }

    // MARK: - Spatial-pruned traversal

    /// Traverses the window AX tree while skipping large subtrees located strictly inside the
    /// lower-right main chat transcript area (so thousands of chat message nodes don't drown out the sidebar).
    private static func traverseSidebarAndHeader(
        root: AXUIElement,
        winFrame: CGRect?,
        maxNodes: Int,
        maxDepth: Int,
        visit: (AXUIElement, Int, Int) -> Bool
    ) {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var idx = 0
        var visited = 0
        var pruned = 0

        while idx < queue.count && visited < maxNodes {
            let (el, depth) = queue[idx]
            idx += 1

            // Prune containers completely outside the left sidebar AND below the top header.
            if depth >= 3, let wf = winFrame, let ef = frame(of: el), ef.width > 10, ef.height > 10 {
                let strictlyRightOfSidebar = ef.minX > wf.minX + wf.width * 0.45
                let strictlyBelowHeader = ef.minY > wf.minY + 150
                if strictlyRightOfSidebar && strictlyBelowHeader {
                    pruned += 1
                    continue
                }
            }

            visited += 1
            if !visit(el, visited, pruned) { return }
            if depth >= maxDepth { continue }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children {
                    queue.append((child, depth + 1))
                }
            }
        }
    }

    // MARK: - Click & AX helpers

    private static func postClick(at point: CGPoint) -> Bool {
        let prevPos = CGEvent(source: nil)?.location
        guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) else {
            return false
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        // Restore user's cursor position so the pointer doesn't jump away from the notch.
        if let prevPos,
           let moveBack = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: prevPos, mouseButton: .left) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                moveBack.post(tap: .cghidEventTap)
            }
        }
        return true
    }

    private static func focusedOrMainWindow(of appEl: AXUIElement) -> AXUIElement? {
        for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(appEl, attr as CFString, &ref) == .success, let ref {
                return (ref as! AXUIElement)
            }
        }
        var winsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &winsRef) == .success,
           let wins = winsRef as? [AXUIElement], let first = wins.first {
            return first
        }
        return nil
    }

    private static func nearestClickable(from element: AXUIElement) -> AXUIElement? {
        var cur: AXUIElement? = element
        for _ in 0..<6 {
            guard let el = cur else { break }
            if supportsPress(el) {
                let role = stringAttr(el, kAXRoleAttribute) ?? ""
                if role != (kAXStaticTextRole as String) { return el }
                if let parent = parentOf(el), supportsPress(parent) { return parent }
                return el
            }
            cur = parentOf(el)
        }
        return supportsPress(element) ? element : nil
    }

    private static func clickableFrame(from element: AXUIElement) -> CGRect? {
        var cur: AXUIElement? = element
        for _ in 0..<4 {
            guard let el = cur else { break }
            if let r = frame(of: el), r.width > 4, r.height > 4 { return r }
            cur = parentOf(el)
        }
        return nil
    }

    private static func supportsPress(_ el: AXUIElement) -> Bool {
        var actionsRef: CFArray?
        guard AXUIElementCopyActionNames(el, &actionsRef) == .success,
              let actions = actionsRef as? [String] else { return false }
        return actions.contains(kAXPressAction as String)
    }

    private static func parentOf(_ el: AXUIElement) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &ref) == .success,
              let ref else { return nil }
        return (ref as! AXUIElement)
    }

    private static func isSelectedOrCurrent(_ el: AXUIElement) -> Bool {
        var cur: AXUIElement? = el
        for _ in 0..<4 {
            guard let node = cur else { break }
            var selRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXSelectedAttribute as CFString, &selRef) == .success,
               let b = selRef as? Bool, b {
                return true
            }
            if let ariaCurrent = stringAttr(node, "AXARIACurrent"), !ariaCurrent.isEmpty, ariaCurrent != "false" {
                return true
            }
            cur = parentOf(node)
        }
        return false
    }

    private static func elementText(_ el: AXUIElement) -> String {
        for attr in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute, kAXHelpAttribute] {
            if let s = stringAttr(el, attr), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return s
            }
        }
        return ""
    }

    private static func stringAttr(_ el: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private static func frame(of el: AXUIElement) -> CGRect? {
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

    private static func normalize(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .lowercased()
    }

    private static func matches(_ candidate: String, target: String) -> Bool {
        let c = normalize(candidate)
        if c.isEmpty || target.isEmpty { return false }
        if c == target { return true }
        if target.count >= 5 && c.contains(target) { return true }
        let stripped = c.trimmingCharacters(in: CharacterSet(charactersIn: ".… "))
        if stripped.count >= 6 && target.hasPrefix(stripped) { return true }
        return false
    }
}
