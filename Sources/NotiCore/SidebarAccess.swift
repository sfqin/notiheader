import Foundation

/// Exact desktop targets approved for automatic *per-target* checks. This list
/// is intentionally independent of plug-in data, app preferences or global AX.
public enum SidebarTarget: String, CaseIterable, Identifiable, Sendable {
    case antigravity = "com.google.antigravity"
    case qianwen = "com.alibaba.tongyi"
    case doubao = "com.work.pc.doubao"
    public var id: String { rawValue }
    public var agentID: String {
        switch self { case .antigravity: return "antigravity"; case .qianwen: return "qwen"; case .doubao: return "doubao" }
    }

    /// Only a known, attributable desktop notification for a concrete session
    /// may cause a silent OS permission check. Never substitute a cached UI
    /// value, the legacy local preferences, or an unrelated bundle's permission.
    public static func eligible(agent: String, target: String?, sessionID: String?, context: LaunchContext,
                                hostBundle: String?, knownTerminalHost: Bool, registeredBundles: [String],
                                probe: (SidebarTarget) -> Bool?) -> SidebarTarget? {
        guard let target, let candidate = Self(rawValue: target), candidate.agentID == agent,
              registeredBundles.contains(target), !knownTerminalHost, context.remoteOrigin != true,
              context.tty == nil, context.termProgram == nil, context.tmuxPane == nil,
              context.itermSessionID == nil, context.termSessionID == nil,
              context.bundleID.map({ $0.isEmpty || $0 == target }) ?? true,
              hostBundle.map({ $0 == target }) ?? true,
              let sessionID, !sessionID.isEmpty, sessionID.utf8.count <= 128,
              sessionID.range(of: #"^[A-Za-z0-9_-]+\z"#, options: .regularExpression) != nil,
              probe(candidate) == true else { return nil }
        return candidate
    }
}
