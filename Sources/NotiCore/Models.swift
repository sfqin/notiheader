import Foundation

/// One process in the ancestry chain of the hook / wrapper process.
public struct ProcInfo: Codable, Sendable, Hashable {
    public var pid: Int32
    public var ppid: Int32
    public var name: String
    public var path: String?
    public init(pid: Int32, ppid: Int32, name: String, path: String?) {
        self.pid = pid; self.ppid = ppid; self.name = name; self.path = path
    }
}

/// Everything we know about *where* an agent is running, captured by `nh` at hook time.
/// Used later to jump back to the right terminal tab / desktop app.
public struct LaunchContext: Codable, Sendable {
    public var cwd: String?
    public var tty: String?
    public var termProgram: String?
    public var bundleID: String?          // __CFBundleIdentifier of the launching app
    public var itermSessionID: String?
    public var termSessionID: String?
    public var tmuxPane: String?
    public var orcaTerminalHandle: String?
    public var orcaSessionID: String?
    /// Optional, non-secret origin hints used only to refuse ambiguous native navigation.
    public var remoteOrigin: Bool?
    public var accountScope: String?
    public var userScope: String?
    public var spaceScope: String?
    public var ancestry: [ProcInfo] = []
    public var officialDoubaoStop: Bool?

    public init() {}

    /// `.app` bundles found in the ancestry, nearest process first (outermost bundle of each path), de-duplicated.
    public var hostAppPaths: [String] {
        var seen = Set<String>(); var out: [String] = []
        for p in ancestry {
            guard let path = p.path, let r = path.range(of: ".app/") else { continue }
            let app = String(path[..<r.lowerBound]) + ".app"
            if seen.insert(app).inserted { out.append(app) }
        }
        return out
    }

    /// Returns true when the `.app` bundle at `path` is NotiHeader itself or a headless
    /// background-only CLI wrapper (`LSBackgroundOnly = true`, e.g. Claude Code's `claude.app`)
    /// rather than a user-facing host application.
    public static func isNonHostAppBundle(at path: String) -> Bool {
        guard let info = Bundle(path: path)?.infoDictionary else { return false }
        if let bid = info["CFBundleIdentifier"] as? String,
           bid == "io.notiheader.app" || bid == "io.notiheader.app.dev" {
            return true
        }
        if let bg = info["LSBackgroundOnly"] as? Bool, bg {
            return true
        }
        if let bgStr = info["LSBackgroundOnly"] as? String {
            let norm = bgStr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if norm == "1" || norm == "true" || norm == "yes" { return true }
        }
        if let bgNum = info["LSBackgroundOnly"] as? NSNumber, bgNum.boolValue {
            return true
        }
        return false
    }

    /// The nearest user-facing host `.app` bundle in the process ancestry, skipping NotiHeader
    /// itself and background-only CLI wrapper bundles (`LSBackgroundOnly = true`).
    public var preferredHostAppPath: String? {
        let fm = FileManager.default
        return hostAppPaths.first { path in
            fm.fileExists(atPath: path) && !Self.isNonHostAppBundle(at: path)
        }
    }
}

/// Kinds of notch notifications.
public enum EventKind: String, Codable, Sendable {
    case working        // agent is actively processing (shows mini loading spinner + soft ding)
    case completed      // task finished (shows green dot + prominent completion sound)
    case attention      // needs user input / permission
    case error
    case info
    case cancelled      // silently clears working state
    case ignore
}

/// The message `nh` sends to the app for every hook / notify call.
public struct HookEnvelope: Codable, Sendable {
    public var agent: String
    public var event: String
    public var kind: EventKind?          // explicit override (nh notify --kind)
    public var title: String?
    public var message: String?
    public var sessionID: String?
    public var payload: JSONValue?
    public var context: LaunchContext
    public var timestamp: Date

    public init(agent: String, event: String, kind: EventKind? = nil, title: String? = nil, message: String? = nil,
                sessionID: String? = nil, payload: JSONValue? = nil, context: LaunchContext, timestamp: Date = Date()) {
        self.agent = agent; self.event = event; self.kind = kind; self.title = title
        self.message = message; self.sessionID = sessionID; self.payload = payload; self.context = context; self.timestamp = timestamp
    }
}

/// A single token usage record (one model call / one delta).
public struct UsageRecord: Codable, Sendable, Hashable {
    public var id: String
    public var agent: String
    public var model: String
    public var project: String
    public var timestamp: Date
    public var input: Int64
    public var output: Int64
    public var cacheRead: Int64
    public var cacheWrite: Int64
    public var reasoning: Int64

    public var total: Int64 { input + output + cacheRead + cacheWrite }

    public init(id: String, agent: String, model: String, project: String, timestamp: Date,
                input: Int64, output: Int64, cacheRead: Int64 = 0, cacheWrite: Int64 = 0, reasoning: Int64 = 0) {
        self.id = id; self.agent = agent; self.model = ModelName.normalize(model)
        self.project = ProjectName.normalize(project); self.timestamp = timestamp
        self.input = max(0, input); self.output = max(0, output)
        self.cacheRead = max(0, cacheRead); self.cacheWrite = max(0, cacheWrite); self.reasoning = max(0, reasoning)
    }
}

/// Normalizes project paths so only explicitly opened project directories are tracked as projects:
/// - Subagent / git worktree paths (e.g. `<projA>/.claude/worktrees/wt` or `/tmp/wt` whose `.git` points
///   to `<projA>/.git/worktrees/...`) are resolved back to the parent repository `<projA>`.
/// - Home directory, temp folders, and auto-generated timestamp workspaces collapse into `""` ("(未知项目)").
public enum ProjectName {
    private static let timestampFolderPattern = #"^\d{4}-\d{2}-\d{2}[-_T]\d{2}-\d{2}-\d{2}$"#
    private static let threadUUIDPattern = #"^thread-[0-9a-fA-F-]{8,}$"#
    private static let embeddedWorktreeMarkers = [
        "/.claude/worktrees/",
        "/.worktrees/",
        "/.codex/worktrees/",
    ]
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var worktreeCache: [String: String] = [:]

    public static func clearCache() {
        cacheLock.lock()
        worktreeCache.removeAll()
        cacheLock.unlock()
    }

    /// If `path` is inside a git worktree whose `.git` file points to `<mainRepo>/.git/worktrees/<name>`,
    /// returns `<mainRepo>`; otherwise returns `nil`.
    public static func resolveGitWorktreeMainRepo(_ path: String) -> String? {
        cacheLock.lock()
        if let hit = worktreeCache[path] {
            cacheLock.unlock()
            return hit.isEmpty ? nil : hit
        }
        cacheLock.unlock()

        let resolved = computeGitWorktreeMainRepo(path)
        cacheLock.lock()
        worktreeCache[path] = resolved ?? ""
        cacheLock.unlock()
        return resolved
    }

    private static func computeGitWorktreeMainRepo(_ path: String) -> String? {
        let fm = FileManager.default
        var current = path
        for _ in 0..<8 {
            let dotGit = (current as NSString).appendingPathComponent(".git")
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: dotGit, isDirectory: &isDir) {
                if isDir.boolValue {
                    // Normal main repository, not a linked worktree.
                    return nil
                }
                guard let content = try? String(contentsOfFile: dotGit, encoding: .utf8) else { return nil }
                for rawLine in content.components(separatedBy: .newlines) {
                    let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard line.lowercased().hasPrefix("gitdir:") else { continue }
                    var gitDir = String(line.dropFirst("gitdir:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !gitDir.hasPrefix("/") {
                        gitDir = URL(fileURLWithPath: current).appendingPathComponent(gitDir).standardizedFileURL.path
                    }
                    if let r = gitDir.range(of: "/.git/worktrees/") {
                        let mainRepo = String(gitDir[..<r.lowerBound])
                        return mainRepo.isEmpty ? nil : mainRepo
                    }
                }
                return nil
            }
            let parent = (current as NSString).deletingLastPathComponent
            if parent.isEmpty || parent == current || parent == "/" { break }
            current = parent
        }
        return nil
    }

    public static func normalize(_ raw: String, homePath: String = Paths.home.path) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        while s.count > 1 && s.hasSuffix("/") { s.removeLast() }

        // 1. Strip embedded worktree subpaths even if the temporary worktree has already been deleted.
        for marker in embeddedWorktreeMarkers {
            if let r = s.range(of: marker) {
                s = String(s[..<r.lowerBound])
                while s.count > 1 && s.hasSuffix("/") { s.removeLast() }
                break
            }
        }

        // 2. Resolve linked git worktrees (including ones mounted in /tmp or app caches) back to the main repo.
        if let mainRepo = resolveGitWorktreeMainRepo(s) {
            s = mainRepo
            while s.count > 1 && s.hasSuffix("/") { s.removeLast() }
        }

        // 3. Filter non-project directories into "" ("(未知项目)").
        if s.isEmpty || s == "/" || s == "~" || s == "." || s == homePath { return "" }
        if s.hasPrefix("/tmp/") || s == "/tmp"
            || s.hasPrefix("/private/tmp/") || s == "/private/tmp"
            || s.hasPrefix("/var/folders/") {
            return ""
        }
        let last = (s as NSString).lastPathComponent
        if last.range(of: timestampFolderPattern, options: .regularExpression) != nil {
            return ""
        }
        if last.range(of: threadUUIDPattern, options: .regularExpression) != nil {
            return ""
        }
        // WorkBuddy default scratch workspaces without a user-selected directory.
        let wbDefault = homePath + "/WorkBuddy"
        if s == wbDefault || s.hasPrefix(wbDefault + "/") {
            return ""
        }
        return s
    }
}

/// Normalizes raw model names by stripping reasoning/thinking-depth suffixes
/// such as `-low`, `-medium`, `-high`, `-xhigh`, `-minimal`, or ` (High)`.
public enum ModelName {
    private static let suffixPattern = #"(?:[-_](?:extra[-_]?high|very[-_]?high|xhigh|high|medium|med|low|minimal)|\s*\((?:extra\s*high|very\s*high|xhigh|high|medium|low|minimal)\))$"#

    public static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "unknown" }
        while let r = s.range(of: suffixPattern, options: [.regularExpression, .caseInsensitive]) {
            let candidate = String(s[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.isEmpty { break }
            s = candidate
        }
        return s
    }
}

public enum JSONCoding {
    public static var encoder: JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e
    }
    public static var decoder: JSONDecoder {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }
}

public enum DateParse {
    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()

    /// Parses ISO-8601 strings or unix timestamps (seconds / milliseconds).
    public static func parse(_ v: JSONValue?) -> Date? {
        guard let v else { return nil }
        switch v {
        case .number(let n): return Date(timeIntervalSince1970: n > 1e12 ? n / 1000 : n)
        case .string(let s):
            if let d = isoFrac.date(from: s) ?? iso.date(from: s) { return d }
            if let n = Double(s) { return Date(timeIntervalSince1970: n > 1e12 ? n / 1000 : n) }
            return nil
        default: return nil
        }
    }
}
