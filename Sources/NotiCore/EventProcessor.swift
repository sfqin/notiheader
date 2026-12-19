import Foundation

/// A normalized notification ready for the notch UI and focus jumper.
public struct NotchNotification: Identifiable, Sendable, Equatable {
    public var id: UUID
    public var agentID: String
    public var agentName: String
    public var icon: String
    public var colorHex: String
    public var kind: EventKind
    public var projectName: String
    public var projectPath: String
    public var summary: String
    public var model: String?
    public var sessionID: String?
    public var sessionDeepLink: String?
    public var context: LaunchContext
    public var bundleIDs: [String]
    public var timestamp: Date
    public var isRead: Bool

    public init(
        id: UUID = UUID(),
        agentID: String,
        agentName: String,
        icon: String,
        colorHex: String,
        kind: EventKind,
        projectName: String,
        projectPath: String,
        summary: String,
        model: String? = nil,
        sessionID: String? = nil,
        sessionDeepLink: String? = nil,
        context: LaunchContext = LaunchContext(),
        bundleIDs: [String] = [],
        timestamp: Date = Date(),
        isRead: Bool = false
    ) {
        self.id = id; self.agentID = agentID; self.agentName = agentName
        self.icon = icon; self.colorHex = colorHex; self.kind = kind
        self.projectName = projectName; self.projectPath = projectPath
        self.summary = summary; self.model = model; self.sessionID = sessionID; self.sessionDeepLink = sessionDeepLink
        self.context = context; self.bundleIDs = bundleIDs; self.timestamp = timestamp
        self.isRead = isRead
    }

    public static func == (lhs: NotchNotification, rhs: NotchNotification) -> Bool {
        lhs.id == rhs.id && lhs.isRead == rhs.isRead && lhs.kind == rhs.kind && lhs.summary == rhs.summary
    }
}

/// Converts a raw `HookEnvelope` into a `NotchNotification` using the agent's plugin spec.
public enum EventProcessor {
    public static func process(
        _ envelope: HookEnvelope,
        registry: AgentRegistry = .shared,
        mutedAgents: Set<String> = []
    ) -> NotchNotification? {
        if mutedAgents.contains(envelope.agent) { return nil }
        let spec = registry.display(envelope.agent)
        let hook = spec.hook
        let payload = envelope.payload

        // 1. Resolve event kind.
        let eventName: String = {
            if !envelope.event.isEmpty { return envelope.event }
            if let f = hook?.eventField, let s = payload?.string(at: f), !s.isEmpty { return s }
            return ""
        }()
        let kind: EventKind
        if let explicit = envelope.kind {
            kind = explicit
        } else if isCancelledPayload(payload) {
            // Silently clear any active working indicator when the user cancels/aborts a turn.
            kind = .cancelled
        } else if let mapped = hook?.events[eventName] {
            kind = mapped
        } else if hook != nil && !eventName.isEmpty {
            // Unmapped hook event (e.g. PreToolUse / PostToolUse if ever invoked) -> ignore.
            return nil
        } else {
            kind = .completed
        }
        if kind == .ignore { return nil }

        // Guardian runs belong to Codex's approval evaluator, not the user's turn.
        // Keep real approvals/errors, and do not use the evaluator transcript as
        // a fallback message for those events.
        let guardian = spec.id == "codex"
            && hook?.transcript.flatMap { payload?.string(at: $0.pathField) }
                .map { isCodexGuardianTranscript(Paths.expand($0)) } == true
        if guardian && (kind == .working || kind == .completed || kind == .cancelled) {
            return nil
        }

        // 2. Evaluate skipWhen rules (do not skip `.cancelled` so we always clear stale spinners).
        if kind != .cancelled, let rules = hook?.skipWhen, let payload {
            for r in rules where payload.value(at: r.path) == r.equals {
                return nil
            }
        }

        // 3. Built-in filter (e.g. suppress Antigravity subagent stop notifications).
        if let filter = hook?.filter, shouldFilter(filter, payload: payload) {
            return nil
        }

        // 4. Resolve project path & short display name.
        let projectPath = resolveProjectPath(envelope: envelope, hook: hook)
        let projectName = shortProjectName(projectPath)

        // 5. Resolve one-line summary & optional model name (for host-app provider badge).
        let (rawSummary, transcriptModel) = resolveSummaryAndModel(
            envelope: envelope, hook: guardian ? nil : hook, kind: kind
        )
        let resolvedModel = resolveModel(envelope: envelope, transcriptModel: transcriptModel)
        // Suppress internal host-app background helper turns (e.g. Orca composer next-message prediction).
        if isInternalBackgroundPrompt(rawSummary, payload: payload) {
            return nil
        }
        // Suppress noisy background auth-refresh, idle-prompt, and OpenCode external_directory notifications.
        if kind == .attention {
            let trimmedLower = rawSummary.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let notifType = payload?.string(at: "notification_type")?.lowercased() ?? ""
            let permType = (payload?.string(at: "permission") ?? payload?.string(at: "action") ?? "").lowercased()
            if notifType == "auth_success"
                || notifType == "idle_prompt"
                || permType == "external_directory"
                || trimmedLower == "external_directory"
                || trimmedLower.hasPrefix("auth_success")
                || trimmedLower.contains("waiting for your input")
                || trimmedLower.contains("等待你的输入") {
                return nil
            }
        }
        let summary = sanitizeSummary(rawSummary, maxLength: 110)

        let sessionID: String? = {
            if let s = envelope.sessionID, !s.isEmpty { return s }
            return hook?.sessionField.flatMap { payload?.string(at: $0) }
        }()
        let deepLink: String? = {
            guard let tpl = spec.sessionDeepLink, let sid = sessionID, !sid.isEmpty else { return nil }
            let encoded = sid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? sid
            return tpl.replacingOccurrences(of: "{sessionId}", with: encoded)
        }()
        var origin = envelope.context
        origin.officialDoubaoStop = envelope.agent == "doubao" && envelope.event == DoubaoNativeStop.event ? envelope.context.officialDoubaoStop : nil
        // Explicit remote/foreign host and account data may only narrow, never widen eligibility.
        let host = payload?.string(at: "host_id") ?? payload?.string(at: "hostId")
        if let host, !["", "local", "localhost"].contains(host.lowercased()) { origin.remoteOrigin = true }
        origin.accountScope = origin.accountScope ?? payload?.string(at: "account_id")
        origin.userScope = origin.userScope ?? payload?.string(at: "user_id")
        origin.spaceScope = origin.spaceScope ?? payload?.string(at: "space_id")
        return NotchNotification(
            agentID: spec.id,
            agentName: envelope.title?.isEmpty == false ? envelope.title! : spec.name,
            icon: spec.icon ?? "terminal",
            colorHex: spec.color ?? "#8E8E93",
            kind: kind,
            projectName: projectName,
            projectPath: projectPath,
            summary: summary,
            model: resolvedModel,
            sessionID: sessionID,
            sessionDeepLink: deepLink,
            context: origin,
            bundleIDs: spec.bundleIDs ?? [],
            timestamp: envelope.timestamp
        )
    }

    // MARK: - Filters

    /// Codex stores its approval evaluator in a separate rollout whose first
    /// session_meta record marks the exact source. Never classify by reply text:
    /// an ordinary Codex session can legitimately return the same JSON.
    static func isCodexGuardianTranscript(_ path: String) -> Bool {
        guard isAllowedTranscriptPath(path) else { return false }
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        // A session header can contain instructions; bound the read and parse
        // only the first complete JSONL record, never a line of conversation.
        guard let bytes = try? file.read(upToCount: 256 * 1024),
              let newline = bytes.firstIndex(of: 0x0A),
              let metadata = JSONValue.parse(Data(bytes[..<newline])),
              metadata["type"] == .string("session_meta") else { return false }
        return metadata.value(at: "payload.source.subagent.other") == .string("guardian")
    }

    /// Detects internal host-app background helper prompts (e.g. Orca's `composer_predictions`
    /// turn: "Do not call any tools and do not continue the task. Write the message the user is most likely to send you next...")
    /// so neither their `.working` nor `.completed` events pollute the notch.
    public static func isInternalBackgroundPrompt(_ text: String, payload: JSONValue?) -> Bool {
        if let payload {
            for key in ["turn_trigger", "turnTrigger", "thread_source", "threadSource", "generation_trigger"] {
                if let val = payload.string(at: key)?.lowercased(),
                   val.contains("composer_prediction") {
                    return true
                }
            }
            if let prompt = payload.string(at: "prompt"), isPredictionPromptText(prompt) {
                return true
            }
            if let msg = payload.string(at: "last_assistant_message"),
               msg.trimmingCharacters(in: .whitespacesAndNewlines) == "NO_PREDICTION" {
                return true
            }
        }
        return isPredictionPromptText(text) || text.trimmingCharacters(in: .whitespacesAndNewlines) == "NO_PREDICTION"
    }

    private static func isPredictionPromptText(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return false }
        return lower.hasPrefix("do not call any tools and do not continue the task")
            || lower.contains("do not call any tools and do not continue the task.")
            || lower.contains("write the message the user is most likely to send you next")
    }

    /// Returns true if an incoming envelope is the start of a background prediction turn,
    /// along with its session key so the caller can also suppress its follow-up completion event.
    public static func backgroundPredictionSessionKey(for envelope: HookEnvelope, registry: AgentRegistry = .shared) -> String? {
        let spec = registry.display(envelope.agent)
        let payload = envelope.payload
        let candidateText = envelope.message
            ?? payload?.string(at: "prompt")
            ?? ""
        guard isInternalBackgroundPrompt(candidateText, payload: payload) else { return nil }
        let sid = envelope.sessionID
            ?? spec.hook?.sessionField.flatMap { payload?.string(at: $0) }
            ?? ""
        guard !sid.isEmpty else { return nil }
        return "\(spec.id):\(sid)"
    }

    private static func isCancelledPayload(_ payload: JSONValue?) -> Bool {
        guard let payload else { return false }
        let cancelTokens: Set<String> = [
            "user_canceled", "user_cancelled", "canceled", "cancelled", "aborted", "interrupted"
        ]
        for key in ["terminationReason", "stop_reason", "reason", "status"] {
            if let s = payload.string(at: key)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               cancelTokens.contains(s) {
                return true
            }
        }
        for flag in ["interrupted", "cancelled", "canceled", "aborted"] {
            if payload.value(at: flag) == .bool(true) { return true }
        }
        return false
    }

    private static func shouldFilter(_ name: String, payload: JSONValue?) -> Bool {
        switch name {
        case "antigravity-subagent":
            guard let payload, let convID = payload.string(at: "conversationId"), !convID.isEmpty else { return false }
            let dbPath: String
            if let tp = payload.string(at: "transcriptPath"),
               let r = tp.range(of: "/brain/") {
                dbPath = String(tp[..<r.lowerBound]) + "/conversation_summaries.db"
            } else {
                dbPath = Paths.expand("~/.gemini/antigravity/conversation_summaries.db")
            }
            let rows = SQLiteReader.rows(
                db: dbPath,
                sql: "SELECT parent_conversation_id, nesting_depth FROM conversation_summaries WHERE conversation_id = ? LIMIT 1",
                args: [convID]
            )
            if let row = rows.first {
                let parent = row.count > 0 ? row[0] : ""
                let depth = row.count > 1 ? (Int(row[1]) ?? 0) : 0
                if !parent.isEmpty || depth > 0 { return true }
            }
            return false
        default:
            return false
        }
    }

    // MARK: - Project & Summary extraction

    private static func resolveProjectPath(envelope: HookEnvelope, hook: HookSpec?) -> String {
        if let f = hook?.projectField, let p = envelope.payload?.string(at: f), !p.isEmpty {
            return p
        }
        if let ws = envelope.payload?.string(at: "workspacePaths[0]"), !ws.isEmpty {
            return ws
        }
        return envelope.context.cwd ?? ""
    }

    public static func shortProjectName(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let expandedHome = Paths.home.path
        if trimmed == expandedHome || trimmed == "~" { return "~" }
        let clean = trimmed.hasSuffix("/") && trimmed.count > 1 ? String(trimmed.dropLast()) : trimmed
        return (clean as NSString).lastPathComponent
    }

    private static func resolveModel(envelope: HookEnvelope, transcriptModel: String?) -> String? {
        if let m = transcriptModel, !m.isEmpty { return m }
        guard let payload = envelope.payload else { return nil }
        for key in ["model", "message.model", "providerData.model", "payload.model"] {
            if let m = payload.string(at: key), !m.isEmpty { return m }
        }
        return nil
    }

    private static func resolveSummaryAndModel(envelope: HookEnvelope, hook: HookSpec?, kind: EventKind) -> (String, String?) {
        if let m = envelope.message, !m.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (m, nil)
        }
        // For working events, prefer user prompt / fallback fields rather than reading the previous assistant reply from transcript.
        if kind == .working {
            if let fields = hook?.fallbackFields, let payload = envelope.payload {
                for f in fields {
                    if let s = payload.string(at: f), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return (s, nil)
                    }
                }
            }
            return ("正在处理中...", nil)
        }
        if kind == .cancelled { return ("", nil) }
        var transcriptModel: String?
        if let t = hook?.transcript, let payload = envelope.payload,
           let rawPath = payload.string(at: t.pathField), !rawPath.isEmpty {
            if let entry = readLastTranscriptEntry(path: Paths.expand(rawPath), spec: t) {
                transcriptModel = entry.model
                if let fields = hook?.summaryFields {
                    for f in fields {
                        if let s = payload.string(at: f), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            return (s, transcriptModel)
                        }
                    }
                }
                return (entry.text, transcriptModel)
            }
        }
        if let fields = hook?.summaryFields, let payload = envelope.payload {
            for f in fields {
                if let s = payload.string(at: f), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return (s, transcriptModel)
                }
            }
        }
        if let fields = hook?.fallbackFields, let payload = envelope.payload {
            for f in fields {
                if let s = payload.string(at: f), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return (s, transcriptModel)
                }
            }
        }
        switch kind {
        case .working:   return ("正在处理中...", transcriptModel)
        case .completed: return ("任务已完成", transcriptModel)
        case .attention: return ("需要你的操作", transcriptModel)
        case .error:     return ("执行出错", transcriptModel)
        case .info:      return ("收到一条提醒", transcriptModel)
        case .cancelled, .ignore: return ("", transcriptModel)
        }
    }

    /// Reads the tail of a JSONL transcript file and returns the last matching text entry.
    public static func readLastTranscriptText(path: String, spec: TranscriptSpec, maxTailBytes: Int = 256 * 1024) -> String? {
        readLastTranscriptEntry(path: path, spec: spec, maxTailBytes: maxTailBytes)?.text
    }

    /// Validates that a hook-supplied `transcript_path` is a regular non-symlink file located inside
    /// an allowed AI agent log directory (never arbitrary files such as `~/.ssh/id_rsa`).
    public static func isAllowedTranscriptPath(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return false }
        let resolved = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        let home = Paths.home.standardizedFileURL.resolvingSymlinksInPath().path
        let tmpDir = FileManager.default.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let allowedRoots: [String] = [
            home + "/.claude/",
            home + "/.config/claude/",
            home + "/.codex/",
            home + "/.gemini/",
            home + "/.workbuddy/",
            home + "/.codebuddy/",
            home + "/.local/share/opencode/",
            home + "/Library/Application Support/orca/",
            home + "/Library/Application Support/DoubaoWork/",
            home + "/Library/Application Support/Qianwen/",
            home + "/Library/Caches/com.meta.endo/",
            tmpDir.hasSuffix("/") ? tmpDir : tmpDir + "/",
        ]
        return allowedRoots.contains { resolved.hasPrefix($0) }
    }

    private static func readLastTranscriptEntry(path: String, spec: TranscriptSpec, maxTailBytes: Int = 256 * 1024) -> (text: String, model: String?)? {
        guard isAllowedTranscriptPath(path) else { return nil }
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        let fh = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard let size = try? fh.seekToEnd() else { return nil }
        let start = size > UInt64(maxTailBytes) ? size - UInt64(maxTailBytes) : 0
        do { try fh.seek(toOffset: start) } catch { return nil }
        let data = fh.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        if start > 0 && lines.count > 1 { lines.removeFirst() } // drop potentially truncated leading line
        for line in lines.reversed() {
            guard let json = JSONValue.parse(line: line) else { continue }
            var matched = true
            for (k, v) in spec.match {
                if json.string(at: k) != v { matched = false; break }
            }
            if !matched { continue }
            if let found = json.string(at: spec.textPath),
               !found.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let model = json.string(at: "model")
                    ?? json.string(at: "message.model")
                    ?? json.string(at: "providerData.model")
                return (found, model)
            }
        }
        return nil
    }

    /// Collapses markdown / multiline assistant replies into a crisp one-line summary.
    public static func sanitizeSummary(_ text: String, maxLength: Int = 110) -> String {
        // Strip XML-style wrappers like <USER_REQUEST> if falling back to raw user input.
        var cleaned = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        // Remove fenced code blocks' triple backticks and markdown headings/bullets.
        cleaned = cleaned.replacingOccurrences(of: "```[a-zA-Z0-9_-]*", with: " ", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: "`", with: "")
        cleaned = cleaned.replacingOccurrences(of: "**", with: "")
        let lines = cleaned.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .map { line -> String in
                var s = line
                while s.hasPrefix("#") || s.hasPrefix("-") || s.hasPrefix("*") || s.hasPrefix(">") {
                    s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces)
                }
                return s
            }
            .filter { !$0.isEmpty }
        let joined = lines.joined(separator: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard joined.count > maxLength else { return joined }
        return String(joined.prefix(maxLength - 1)) + "…"
    }
}
