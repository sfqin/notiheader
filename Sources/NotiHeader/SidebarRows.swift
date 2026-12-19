import AppKit
import ApplicationServices
import NotiCore

extension AXSidebarNavigator {
    struct RowScan { var nodes=0, roles=0, matches=0; var complete=false; var row: AXUIElement? }

    static func exactRows(_ doc: RouteDocument,target:Target,title:String,project:String?,id:String) -> RowScan {
        let wf = doc.bounds, right = wf.minX + min(540,max(285,wf.width * 0.52))
        let expectedRole = target == .qianwen ? "AXButton" : "AXLink"
        var scan = RowScan()
        let complete = boundedWalk(doc.element,limit:3000,depthLimit:72,seconds:2.5) { el,role,depth in
            scan.nodes += 1
            if depth > 0 && role == "AXWebArea" { return .prune }
            let bounds = frame(of:el)
            if let f = bounds, !f.isEmpty, (!f.intersects(wf) || f.minX >= right) { return .prune }
            guard role == expectedRole, let f = bounds, f.width > 1, f.height > 1, f.height < 160,
                  f.minX >= wf.minX-2, f.midX < right, f.width <= right-wf.minX+12 else { return .descend }
            scan.roles += 1
            let names = [kAXTitleAttribute,kAXDescriptionAttribute,kAXValueAttribute].compactMap { stringAttr(el,$0) }
            let url = target == .qianwen ? nil : observedURL(el,document:false)
            guard SidebarEvidence.row(target,role:role,names:names,title:title,rowURL:url,document:doc.url,sessionID:id,project:project) else { return .prune }
            scan.matches += 1
            guard scan.matches == 1 else { return .stop }
            var enabled: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(el,kAXEnabledAttribute as CFString,&enabled)
            if (err == .noValue || err == .attributeUnsupported || (err == .success && (enabled as? Bool) == true)) && supportsPress(el) { scan.row = el }
            return .prune
        }
        scan.complete = complete
        return scan
    }
}
