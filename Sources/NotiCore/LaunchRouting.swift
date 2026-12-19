import Foundation

/// Only these native actions can be sent. Never dispatch a URL supplied by an event.
public enum LaunchRouting {
    public static let codex = "com.openai.codex", workBuddy = "com.tencent.workbuddy.mac", iTerm = "com.googlecode.iterm2"
    public static func exactSidebarTitle(_ candidate: String, _ title: String) -> Bool {
        func norm(_ s: String) -> String {
            s.precomposedStringWithCanonicalMapping.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }
        let t = norm(title)
        return !t.isEmpty && !t.hasSuffix("…") && !t.hasSuffix("...") && norm(candidate) == t
    }

    private static func uuid(_ id: String) -> Bool {
        id.utf8.count == 36 && UUID(uuidString: id)?.uuidString.caseInsensitiveCompare(id) == .orderedSame
    }
    private static func panelID(_ s: String) -> Bool {
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        return s.utf8.count <= 80 && parts.count == 2 && uuid(String(parts[1])) &&
            parts[0].range(of: #"^w[0-9]+t[0-9]+p[0-9]+$"#, options: .regularExpression) != nil
    }
    public static func canOpenSessionURL(_ url: URL, declaredSchemes: Set<String>) -> Bool {
        guard let scheme = url.scheme, declaredSchemes.contains(where: { $0.caseInsensitiveCompare(scheme) == .orderedSame }),
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.user == nil, c.password == nil, c.port == nil, c.fragment == nil else { return false }
        switch scheme {
        case "codex", "workbuddy":
            let id = String(c.percentEncodedPath.dropFirst())
            return c.host == (scheme == "codex" ? "threads" : "chat") && c.query == nil &&
                c.percentEncodedPath == "/" + id && uuid(id)
        case "iterm2":
            guard c.host == nil, c.path == "reveal", let items = c.queryItems, items.count == 1,
                  items[0].name == "sessionid", let value = items[0].value else { return false }
            return panelID(value)
        default: return false
        }
    }

    public static func nativeURL(agent: String, target: String, id: String?, context c: LaunchContext,
                                 hostBundle: String?, localSession: (String, String) -> Bool,
                                 existingPanel: (LaunchContext) -> Bool) -> URL? {
        guard c.remoteOrigin != true, c.tmuxPane == nil, hostBundle.map({ $0 == target }) ?? true,
              c.bundleID.map({ $0.isEmpty || $0 == target }) ?? true else { return nil }
        if target == iTerm {
            guard hostBundle == iTerm || c.termProgram == "iTerm.app", c.termProgram == nil || c.termProgram == "iTerm.app",
                  let s = c.itermSessionID, panelID(s), let tty = c.tty,
                  tty.range(of: #"^/dev/ttys[0-9]+$"#, options: .regularExpression) != nil,
                  existingPanel(c), let encoded = s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-"))) else { return nil }
            return URL(string: "iterm2:reveal?sessionid=" + encoded)
        }
        guard c.tty == nil, c.termProgram == nil, c.itermSessionID == nil, c.termSessionID == nil,
              let id, uuid(id) else { return nil }
        let prefix: String
        switch (agent, target) {
        case ("codex", codex): prefix = "codex://threads/"
        case ("workbuddy", workBuddy): prefix = "workbuddy://chat/"
        default: return nil
        }
        guard localSession(agent, id) else { return nil }
        return URL(string: prefix + id)
    }

    /// Read only the existence of this ID, not its name, transcript, tokens, or credentials.
    /// Only local desktop-owned sessions in a non-ambiguous account/space are eligible.
    /// Missing schemas, stale/archived/deleted records and other accounts fall back to activation.
    public static func localSessionExists(agent: String, id: String, context: LaunchContext, dbPath: String? = nil) -> Bool {
        guard uuid(id) else { return false }
        let path: String, sql: String, args: [String]
        if agent == "codex" {
            path = dbPath ?? Paths.expand("~/.codex/state_5.sqlite")
            sql = """
                SELECT 1 FROM threads t WHERE t.id=? AND t.archived=0 AND t.source='vscode' AND t.originator='Codex Desktop'
                AND coalesce(t.creator_account_id,'')<>'' AND coalesce(t.creator_user_id,'')<>''
                AND (?='' OR t.creator_account_id=?) AND (?='' OR t.creator_user_id=?)
                AND NOT EXISTS (SELECT 1 FROM threads o WHERE o.source='vscode' AND o.originator='Codex Desktop'
                  AND (coalesce(o.creator_account_id,'') NOT IN ('',t.creator_account_id)
                    OR coalesce(o.creator_user_id,'') NOT IN ('',t.creator_user_id)))
                LIMIT 1
                """
            let account = context.accountScope ?? "", user = context.userScope ?? ""
            args = [id, account, account, user, user]
        } else if agent == "workbuddy" {
            path = dbPath ?? Paths.expand("~/.workbuddy/workbuddy.db")
            sql = """
                SELECT 1 FROM sessions s WHERE s.id=? AND s.deleted_at IS NULL AND s.transport='local'
                AND coalesce(s.user_id,'')<>'' AND (?='' OR s.user_id=?)
                AND coalesce(s.space_id,'')=?
                AND NOT EXISTS (SELECT 1 FROM sessions o WHERE o.user_id<>s.user_id AND coalesce(o.user_id,'')<>'')
                LIMIT 1
                """
            let user = context.userScope ?? ""
            guard context.accountScope == nil else { return false } // no separately verifiable vendor account ID column
            args = [id, user, user, context.spaceScope ?? ""]
        } else { return false }
        return SQLiteReader.rows(db: path, sql: sql, args: args) == [["1"]]
    }
}
