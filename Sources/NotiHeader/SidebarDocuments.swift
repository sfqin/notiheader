import AppKit
import ApplicationServices
import NotiCore

extension AXSidebarNavigator {
    struct RouteDocument { let element: AXUIElement; let url: String; let bounds: CGRect }
    enum WalkStep { case descend, prune, stop }
    /// Read structures only. Static text / message, editor contents and iframe URLs
    /// are never traversed as candidates. If discovery was incomplete, fail closed.
    static func boundedWalk(_ root: AXUIElement, limit: Int, depthLimit: Int, seconds: TimeInterval,
                            failure: ((String) -> Void)? = nil,
                            _ visit: (AXUIElement, String, Int) -> WalkStep) -> Bool {
        let leaves: Set<String> = ["AXStaticText","AXImage","AXTextArea","AXTextField","AXLink","AXButton","AXCheckBox","AXRadioButton","AXMenuButton","AXPopUpButton","AXSlider","AXMenuBar"]
        var queue: [(AXUIElement, Int)] = [(root,0)], seen = Set<AXUIElement>(), i = 0
        let until = ProcessInfo.processInfo.systemUptime + seconds
        while i < queue.count {
            guard i < limit else { failure?("nodeLimit"); return false }
            guard ProcessInfo.processInfo.systemUptime < until else { failure?("timeout"); return false }
            let (el, depth) = queue[i]; i += 1
            if !seen.insert(el).inserted { continue }
            var roleRef: CFTypeRef?
            let roleError = AXUIElementCopyAttributeValue(el,kAXRoleAttribute as CFString,&roleRef)
            guard roleError == .success, let role = roleRef as? String else {
                failure?("role_\(roleError.rawValue)_depth\(depth)")
                return false
            }
            switch visit(el,role,depth) {
            case .stop: failure?("visitorStop"); return false
            case .prune: continue
            case .descend: break
            }
            if leaves.contains(role) { continue }
            var n = 0
            let e = AXUIElementGetAttributeValueCount(el, kAXChildrenAttribute as CFString, &n)
            if e == .attributeUnsupported || e == .noValue { continue }
            guard e == .success else { failure?("childCount_\(e.rawValue)_depth\(depth)"); return false }
            if n == 0 { continue }
            guard depth < depthLimit else { failure?("depthLimit"); return false }
            guard n <= limit - queue.count else { failure?("childrenLimit_depth\(depth)"); return false }
            var array: CFArray?
            let childrenError = AXUIElementCopyAttributeValues(el,kAXChildrenAttribute as CFString,0,n,&array)
            guard childrenError == .success, let children = array as? [AXUIElement] else {
                failure?("children_\(childrenError.rawValue)_depth\(depth)_count\(n)")
                return false
            }
            for child in children { queue.append((child,depth+1)) }
        }
        return true
    }
    static func observedURL(_ el: AXUIElement, document: Bool) -> String? {
        for name in document ? ["AXURL","AXDocument"] : ["AXURL","AXValue"] {
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el,name as CFString,&v) == .success else { continue }
            if let u = v as? URL { return u.absoluteString }
            if let s = v as? String, !s.isEmpty { return s }
        }
        return nil
    }
    static func currentDocument(_ pid: pid_t, target: Target,
                                onAPIDisabled: (() -> Void)? = nil) -> RouteDocument? {
        let app = AXUIElementCreateApplication(pid); AXUIElementSetMessagingTimeout(app,0.35)
        guard let w = focusedOrMainWindow(of:app),
              let wf = frame(of:w), wf.width > 1 else { return nil }
        var docs: [RouteDocument] = []
        var walkFailure = "none"
        let complete = boundedWalk(w,limit:900,depthLimit:40,seconds:1.5,
                                   failure: onAPIDisabled == nil ? nil : { walkFailure = $0 }) { el, role, _ in
            guard role == "AXWebArea" else { return .descend }
            if let u = observedURL(el,document:true), SidebarEvidence.acceptsDocument(target,document:u),
               let f = frame(of:el), !f.isEmpty, f.intersects(wf) {
                docs.append(RouteDocument(element:el,url:u,bounds:wf))
                if docs.count > 1 { return .stop }
            }
            return .prune
        }
        if !complete, walkFailure.contains("_\(AXError.apiDisabled.rawValue)_") { onAPIDisabled?() }
        return complete && docs.count == 1 ? docs[0] : nil
    }
}
