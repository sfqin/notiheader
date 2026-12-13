import Foundation

// MARK: - Plugin spec
//
// Every supported AI tool is described by an `AgentSpec`. Built-in specs live in
// `BuiltinAgents.swift`; users can add or override agents by dropping JSON files in
// ~/Library/Application Support/NotiHeader/agents/*.json  (same schema).

public struct AgentSpec: Codable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// SF Symbol name used in the notch.
    public var icon: String?
    /// Hex color, e.g. "#D97757".
    public var color: String?
    /// Bundle IDs of desktop apps belonging to this agent (focus fallback).
    public var bundleIDs: [String]?
    /// Optional URL template to jump straight to the exact session (e.g. "workbuddy://chat/{sessionId}").
    public var sessionDeepLink: String?
    /// Executable names used to auto-detect the agent in `nh run` (e.g. ["doubao"]).
    public var commands: [String]?
    public var hook: HookSpec?
    public var watch: WatchSpec?
    public var usage: UsageSourceSpec?

    public init(id: String, name: String) { self.id = id; self.name = name }
}

/// Declarative file watcher for desktop apps that append JSONL trajectories or rewrite JSON transcript snapshots.
public struct WatchSpec: Codable, Sendable {
    /// Watcher format: nil / "jsonl" (append-only JSONL tail) or "muse-transcript" (atomic JSON snapshot).
    public var format: String?
    public var glob: [String]
    public var match: [String: String]
    public var skipIfPresent: [String]?
    public var textPath: String
    /// Optional matcher for lines indicating a turn/session has started working (emits `.working`).
    public var startMatch: [String: String]?
    /// Optional text path for `.working` summary (falls back to "正在处理中...").
    public var startTextPath: String?
    /// Optional single matcher for lines indicating a turn was cancelled/aborted (emits `.cancelled` to clear spinners).
    public var cancelMatch: [String: String]?
    /// Optional list of matchers where any match indicates a turn was cancelled/aborted (emits `.cancelled`).
    public var cancelMatches: [[String: String]]?
    /// Optional regex with capture group 1 applied to the watched file path to extract a session ID.
    public var sessionIDPattern: String?

    public init(format: String? = nil, glob: [String], match: [String: String], skipIfPresent: [String]? = nil,
                textPath: String, startMatch: [String: String]? = nil, startTextPath: String? = nil,
                cancelMatch: [String: String]? = nil, cancelMatches: [[String: String]]? = nil,
                sessionIDPattern: String? = nil) {
        self.format = format; self.glob = glob; self.match = match
        self.skipIfPresent = skipIfPresent; self.textPath = textPath
        self.startMatch = startMatch; self.startTextPath = startTextPath
        self.cancelMatch = cancelMatch; self.cancelMatches = cancelMatches
        self.sessionIDPattern = sessionIDPattern
    }
}

public struct HookSpec: Codable, Sendable {
    /// Built-in installer that wires `nh hook` into the agent's config:
    /// "claude-settings" | "codex-hooks" | "antigravity-hooks" | nil (manual).
    public var installer: String?
    /// Raw event name -> notification kind ("completed", "attention", "error", "info", "ignore").
    public var events: [String: EventKind]
    /// Payload path containing the event name (when `nh hook` is called without --event).
    public var eventField: String?
    /// Payload paths tried in order for the one-line summary.
    public var summaryFields: [String]?
    /// Read the last assistant message from a transcript file.
    public var transcript: TranscriptSpec?
    /// Payload paths used as summary if nothing else is found (e.g. the user's prompt).
    public var fallbackFields: [String]?
    /// Skip the notification when any condition matches.
    public var skipWhen: [Condition]?
    /// Named built-in filter (e.g. "antigravity-subagent").
    public var filter: String?
    /// Payload path holding the working directory / project.
    public var projectField: String?
    /// Payload path holding a session id (used to coalesce notifications).
    public var sessionField: String?
    /// What `nh hook` prints on stdout for this agent (some agents require valid JSON).
    public var stdout: String?
    /// Hook timeout written by installers (seconds).
    public var timeout: Int?
}

public struct TranscriptSpec: Codable, Sendable {
    public var pathField: String
    /// path -> expected string value; all must match.
    public var match: [String: String]
    public var textPath: String
}

public struct Condition: Codable, Sendable {
    public var path: String
    public var equals: JSONValue
}

public struct UsageSourceSpec: Codable, Sendable {
    /// "jsonl" (generic, configured by `fields`) or a built-in collector name ("codex").
    public var collector: String
    /// File globs, `~` and `**` supported.
    public var glob: [String]?
    /// path -> expected string value; a line is used only if all match.
    public var match: [String: String]?
    public var fields: UsageFieldMap?
    /// Named built-in project resolver (e.g. "antigravity").
    public var projectResolver: String?
    /// Models to ignore (e.g. "<synthetic>").
    public var skipModels: [String]?
    /// Re-read whole files when they change (for files that may be rewritten instead of appended).
    public var rescan: Bool?
}

public struct UsageFieldMap: Codable, Sendable {
    /// Unique id template. Placeholders: any JSON path, plus {file}, {offset}, {fileStem}.
    public var id: String?
    public var timestamp: String?
    public var model: String?
    public var project: String?
    public var input: String?
    public var output: String?
    public var cacheRead: String?
    public var cacheWrite: String?
    public var reasoning: String?
    /// Set when `input` already contains cached tokens (OpenAI style) so we subtract cacheRead.
    public var inputIncludesCache: Bool?
}

// MARK: - Registry

public final class AgentRegistry: @unchecked Sendable {
    public static let shared = AgentRegistry()

    private let lock = NSLock()
    private let userDir: URL
    private var specs: [String: AgentSpec] = [:]
    private var order: [String] = []

    public init(userDir: URL = Paths.agentsDir) {
        self.userDir = userDir
        reload()
    }

    public func reload() {
        var map: [String: AgentSpec] = [:]
        var ids: [String] = []
        let decoder = JSONDecoder()
        for json in BuiltinAgents.json {
            if let s = try? decoder.decode(AgentSpec.self, from: Data(json.utf8)) {
                map[s.id] = s; ids.append(s.id)
            } else {
                Log.info("Failed to decode builtin agent spec: \(json.prefix(60))")
            }
        }
        let dir = userDir
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for f in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where f.pathExtension == "json" {
            do {
                let s = try decoder.decode(AgentSpec.self, from: Data(contentsOf: f))
                if map[s.id] == nil { ids.append(s.id) }
                map[s.id] = s
            } catch {
                Log.info("Invalid agent plugin \(f.lastPathComponent): \(error)")
            }
        }
        lock.lock(); specs = map; order = ids; lock.unlock()
    }

    public var all: [AgentSpec] {
        lock.lock(); defer { lock.unlock() }
        return order.compactMap { specs[$0] }
    }

    public func spec(_ id: String) -> AgentSpec? {
        lock.lock(); defer { lock.unlock() }
        return specs[id]
    }

    /// Display spec, falling back to a generic one for unknown agents.
    public func display(_ id: String) -> AgentSpec {
        if let s = spec(id) { return s }
        var s = AgentSpec(id: id, name: id)
        s.icon = "terminal"; s.color = "#8E8E93"
        return s
    }

    /// Find agent by command name (used by `nh run`).
    public func agent(forCommand cmd: String) -> AgentSpec? {
        let base = (cmd as NSString).lastPathComponent
        return all.first { $0.commands?.contains(base) == true || $0.id == base }
    }
}
