import Foundation

/// Parse *observed* attributes only. No URL produced here can launch a browser
/// or execute a command. AG routes are bound to the port of the current app document.
public enum SidebarEvidence {
    private static func parts(_ target: SidebarTarget, _ s: String?) -> URLComponents? {
        guard var s, !s.isEmpty, s.utf8.count <= 8192 else { return nil }
        if target == .antigravity, s.hasPrefix("127.0.0.1:") { s = "http://" + s }
        if target == .qianwen, s.hasPrefix("qianwen.com/") { s = "https://" + s }
        guard let u = URLComponents(string: s), u.user == nil, u.password == nil else { return nil }
        switch target {
        case .antigravity:
            guard u.scheme == "http", u.host == "127.0.0.1", (1...65535).contains(u.port ?? 0) else { return nil }
        case .qianwen:
            // A21's signed process observed this exact HTTPS www workbench
            // document in the real desktop app. This is identity evidence only.
            guard u.scheme == "https", (u.host == "qianwen.com" || u.host == "www.qianwen.com"),
                  u.port == nil, u.percentEncodedPath == "/chat/workbench" else { return nil }
        case .doubao:
            guard u.scheme == "chrome", u.host == "doubaowork-chat", u.port == nil else { return nil }
        }
        return u
    }
    private static func uuid(_ s: String) -> String? {
        guard s.utf8.count == 36, let id = UUID(uuidString:s), id.uuidString.lowercased() == s.lowercased() else { return nil }
        return s.lowercased()
    }
    public static func acceptsDocument(_ target: SidebarTarget, document: String?) -> Bool {
        guard let u = parts(target, document) else { return false }
        switch target {
        case .qianwen: return true
        case .antigravity: return u.percentEncodedPath == "/" || currentID(target, document:document) != nil
        case .doubao: return u.percentEncodedPath == "/chat" || u.percentEncodedPath == "/chat/" || currentID(target,document:document) != nil
        }
    }
    /// Qianwen's AXButton has no session URL. Bind its exact local index
    /// to the current real project, not just a same-titled row in another project.
    public static func hasExpectedProject(_ target: SidebarTarget, document: String?, expected: String?) -> Bool {
        guard target == .qianwen else { return true }
        guard let expected, !expected.isEmpty, expected.utf8.count <= 128,
              expected.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }),
              let u = parts(.qianwen, document), u.fragment == nil else { return false }
        let ids = (u.queryItems ?? []).filter { $0.name == "projectid" }
        return ids.count == 1 && ids[0].value == expected
    }
    public static func currentID(_ target: SidebarTarget, document: String?) -> String? {
        guard let u = parts(target, document) else { return nil }
        let path = u.percentEncodedPath
        switch target {
        case .antigravity:
            guard path.hasPrefix("/c/") else { return nil }
            return uuid(String(path.dropFirst(3)))
        case .qianwen:
            let ids = (u.queryItems ?? []).filter { $0.name == "taskid" }
            guard ids.count == 1, let id = ids.first?.value else { return nil }
            return uuid(id)
        case .doubao:
            guard path.hasPrefix("/chat/") else { return nil }
            let id = String(path.dropFirst(6))
            guard !id.isEmpty, id.utf8.count <= 24, id.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return id
        }
    }
    public static func qwenIndexTitle(_ entries: [(id: String, title: String)], sessionID: String) -> String? {
        let owned = entries.filter { $0.id == sessionID }
        guard owned.count == 1, let title = owned.first?.title,
              entries.filter({ LaunchRouting.exactSidebarTitle($0.title,title) }).count == 1 else { return nil }
        return title
    }
    /// Only actionable controls are considered. Static text and selected
    /// ancestors aren't controls or proof of the current document.
    public static func row(_ target: SidebarTarget, role: String, names: [String], title: String,
                           rowURL: String?, document: String?, sessionID: String, project: String? = nil) -> Bool {
        guard acceptsDocument(target, document:document), hasExpectedProject(target, document:document, expected:project) else { return false }
        let exact = names.contains { LaunchRouting.exactSidebarTitle($0, title) }
        switch target {
        case .antigravity:
            guard role == "AXLink", exact, let doc = parts(target, document), let link = parts(target, rowURL),
                  doc.port == link.port, let id = uuid(sessionID) else { return false }
            return currentID(target, document:rowURL) == id
        case .qianwen:
            return role == "AXButton" && exact && uuid(sessionID) != nil
        case .doubao:
            // Chrome exposes a link's accessible name plus its fixed row action labels.
            guard role == "AXLink", currentID(target,document:rowURL) == sessionID else { return false }
            if title.isEmpty {
                guard let url = parts(target,rowURL), url.query == nil, url.fragment == nil else { return false }
                return true  // official Stop carries an authoritative session ID, not a title
            }
            return exact || [" 归档对话 更多", " 更多"].contains { tail in
                names.contains { $0.hasSuffix(tail) && LaunchRouting.exactSidebarTitle(String($0.dropLast(tail.count)),title) }
            }
        }
    }
}
