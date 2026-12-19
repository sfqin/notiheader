import Foundation

/// Lightweight watcher for agents configured with `AgentSpec.watch` (e.g. Qianwen, Codex, Muse).
/// Seeds existing file sizes/snapshots on first run so historical messages never spam notifications;
/// emits a `HookEnvelope` whenever a newly appended line or updated snapshot matches the spec.
public final class LogWatcher: @unchecked Sendable {
    private struct MuseSnapshotState {
        var mtime: TimeInterval
        var size: UInt64
        var lastMessageID: String?
        var lastCompletedID: String?
        var isWorking: Bool
    }

    private let excludedAgentIDs: Set<String>
    private var offsets: [String: UInt64] = [:]
    private var museStates: [String: MuseSnapshotState] = [:]
    private var seeded = false
    private var isPolling = false
    private let lock = NSLock()

    public init(excludingAgentIDs: Set<String> = []) {
        self.excludedAgentIDs = excludingAgentIDs
    }

    /// Records current file sizes/snapshots without emitting any notifications.
    public func seed(registry: AgentRegistry = .shared) {
        lock.lock(); defer { lock.unlock() }
        for spec in registry.all {
            guard !excludedAgentIDs.contains(spec.id), let watch = spec.watch else { continue }
            for pattern in watch.glob {
                for file in FileGlob.expand(pattern) {
                    if watch.format == "muse-transcript" {
                        if let st = readMuseSeedState(path: file) {
                            museStates[file] = st
                        }
                    } else if let sz = fileSize(file) {
                        offsets[file] = sz
                    }
                }
            }
        }
        seeded = true
    }

    /// Polls all watched specs and returns any newly triggered events.
    /// Non-reentrant: overlapping timer ticks return immediately instead of piling up on the global queue.
    public func poll(registry: AgentRegistry = .shared) -> [HookEnvelope] {
        lock.lock()
        if isPolling {
            lock.unlock()
            return []
        }
        if !seeded {
            lock.unlock()
            seed(registry: registry)
            return []
        }
        isPolling = true
        defer {
            isPolling = false
            lock.unlock()
        }

        var events: [HookEnvelope] = []
        for spec in registry.all {
            guard !excludedAgentIDs.contains(spec.id), let watch = spec.watch else { continue }
            for pattern in watch.glob {
                for file in FileGlob.expand(pattern) {
                    if watch.format == "muse-transcript" {
                        if let ev = pollMuseTranscript(path: file, agentID: spec.id) {
                            events.append(ev)
                        }
                        continue
                    }

                    guard let sz = fileSize(file) else { continue }
                    var prev = offsets[file] ?? 0
                    if sz < prev {
                        // File truncated/recreated — reset to 0 and read the new content instead of dropping it.
                        prev = 0
                    }
                    if sz == prev { continue }
                    // The watcher services completion/start/cancellation only. A
                    // Guardian rollout is not a user session; leave its records
                    // alone and let the real PermissionRequest hook reach the UI.
                    if spec.id == "codex", EventProcessor.isCodexGuardianTranscript(file) {
                        offsets[file] = sz
                        continue
                    }
                    let (newOffset, outcomes) = readNewMatches(path: file, from: prev, fileSize: sz, watch: watch)
                    offsets[file] = newOffset
                    let sid = extractSessionID(from: file, pattern: watch.sessionIDPattern)
                    for (kind, text) in outcomes {
                        events.append(HookEnvelope(
                            agent: spec.id,
                            event: "watch",
                            kind: kind,
                            message: text,
                            sessionID: sid,
                            context: LaunchContext()
                        ))
                    }
                }
            }
        }
        return events
    }

    // MARK: - Muse JSON snapshot watcher (`chat-main-transcript.json`)

    private func fileStat(_ path: String) -> (mtime: TimeInterval, size: UInt64)? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let sz = attrs[.size] as? NSNumber,
              let mod = attrs[.modificationDate] as? Date else { return nil }
        return (mod.timeIntervalSince1970, sz.uint64Value)
    }

    private func readMuseSeedState(path: String) -> MuseSnapshotState? {
        guard let stat = fileStat(path) else { return nil }
        let parsed = parseMuseLatestMessage(path: path)
        return MuseSnapshotState(
            mtime: stat.mtime,
            size: stat.size,
            lastMessageID: parsed?.id,
            lastCompletedID: (parsed?.role == "assistant" && parsed?.isStreaming == false && !(parsed?.content.isEmpty ?? true)) ? parsed?.id : nil,
            isWorking: false
        )
    }

    private struct MuseLatestMessage {
        let id: String
        let role: String
        let content: String
        let isStreaming: Bool
        let isCancelled: Bool
    }

    private func parseMuseLatestMessage(path: String) -> MuseLatestMessage? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let root = JSONValue.parse(data),
              case .array(let idVals) = root["messageIds"],
              case .object(let byId) = root["messagesById"] else { return nil }

        let cancelStatuses: Set<String> = ["cancelled", "canceled", "aborted", "interrupted", "stopped", "failed"]
        for val in idVals.reversed() {
            guard case .string(let mid) = val, let msg = byId[mid] else { continue }
            let isCarrier = (msg["presentationCarrier"] == .bool(true))
            let content = (msg.string(at: "content") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if isCarrier && content.isEmpty { continue }

            let role = msg.string(at: "role") ?? ""
            guard role == "user" || role == "assistant" else { continue }
            let isStreaming = (msg["isTextStreaming"] == .bool(true))
            let statusRaw = (msg.string(at: "status") ?? msg.string(at: "display_status") ?? msg.string(at: "state") ?? "").lowercased()
            let isCancelled = cancelStatuses.contains(statusRaw)
                || msg["cancelled"] == .bool(true)
                || msg["canceled"] == .bool(true)
                || msg["aborted"] == .bool(true)
                || msg["interrupted"] == .bool(true)

            return MuseLatestMessage(id: mid, role: role, content: content, isStreaming: isStreaming, isCancelled: isCancelled)
        }
        return nil
    }

    private func pollMuseTranscript(path: String, agentID: String) -> HookEnvelope? {
        guard let stat = fileStat(path) else { return nil }
        if let prev = museStates[path], prev.mtime == stat.mtime, prev.size == stat.size {
            return nil
        }
        guard let latest = parseMuseLatestMessage(path: path) else {
            museStates[path] = MuseSnapshotState(mtime: stat.mtime, size: stat.size, lastMessageID: museStates[path]?.lastMessageID, lastCompletedID: museStates[path]?.lastCompletedID, isWorking: false)
            return nil
        }

        let prev = museStates[path]
        let sessionID = (path as NSString).lastPathComponent
        var nextState = MuseSnapshotState(
            mtime: stat.mtime,
            size: stat.size,
            lastMessageID: latest.id,
            lastCompletedID: prev?.lastCompletedID,
            isWorking: prev?.isWorking ?? false
        )

        var emitted: (EventKind, String)? = nil

        if latest.isCancelled {
            if nextState.isWorking || latest.id != prev?.lastMessageID {
                emitted = (.cancelled, "")
            }
            nextState.isWorking = false
        } else if latest.role == "user" {
            if latest.id != prev?.lastMessageID {
                nextState.isWorking = true
                emitted = (.working, latest.content.isEmpty ? "正在处理中..." : latest.content)
            }
        } else if latest.role == "assistant" {
            if latest.isStreaming {
                if !nextState.isWorking {
                    nextState.isWorking = true
                    emitted = (.working, latest.content.isEmpty ? "正在回复中..." : latest.content)
                }
            } else if !latest.content.isEmpty {
                if latest.id != prev?.lastCompletedID {
                    nextState.lastCompletedID = latest.id
                    nextState.isWorking = false
                    emitted = (.completed, latest.content)
                } else {
                    nextState.isWorking = false
                }
            } else if nextState.isWorking {
                // Streaming stopped with empty assistant content -> treat as cancelled.
                nextState.isWorking = false
                emitted = (.cancelled, "")
            }
        }

        museStates[path] = nextState
        guard let (kind, text) = emitted else { return nil }
        return HookEnvelope(
            agent: agentID,
            event: "watch",
            kind: kind,
            message: text,
            sessionID: sessionID,
            context: LaunchContext()
        )
    }

    private func extractSessionID(from path: String, pattern: String?) -> String? {
        guard let pattern, !pattern.isEmpty,
              let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(path.startIndex..<path.endIndex, in: path)
        guard let match = regex.firstMatch(in: path, range: range),
              match.numberOfRanges > 1,
              let r = Range(match.range(at: 1), in: path) else { return nil }
        return String(path[r])
    }

    private func fileSize(_ path: String) -> UInt64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let n = attrs[.size] as? NSNumber else { return nil }
        return n.uint64Value
    }

    private static let maxPollReadBytes: UInt64 = 4 << 20 // 4 MB per tick cap

    private func readNewMatches(path: String, from startOffset: UInt64, fileSize: UInt64, watch: WatchSpec) -> (UInt64, [(EventKind, String)]) {
        guard let fh = FileHandle(forReadingAtPath: path) else { return (startOffset, []) }
        defer { try? fh.close() }
        var effectiveStart = startOffset
        var skippedLeadingPartial = false
        if fileSize > effectiveStart, fileSize - effectiveStart > Self.maxPollReadBytes {
            effectiveStart = fileSize - Self.maxPollReadBytes
            skippedLeadingPartial = true
        }
        do { try fh.seek(toOffset: effectiveStart) } catch { return (startOffset, []) }
        let data = fh.readData(ofLength: Int(Self.maxPollReadBytes))
        guard let lastNL = data.lastIndex(of: 0x0A) else {
            return (effectiveStart, [])
        }
        let complete = data[data.startIndex...lastNL]
        let newOffset = effectiveStart + UInt64(complete.count)
        var rawLines = complete.split(separator: 0x0A, omittingEmptySubsequences: true)
        if skippedLeadingPartial && rawLines.count > 1 {
            rawLines.removeFirst()
        }

        // Preserve terminal outcomes (.completed / .cancelled) even if a new .working turn starts
        // in the same poll window, while coalescing consecutive .working states.
        var outcomes: [(EventKind, String)] = []
        func appendOutcome(_ kind: EventKind, _ text: String) {
            if kind == .working {
                if let last = outcomes.last, last.0 == .working {
                    outcomes[outcomes.count - 1] = (kind, text)
                    return
                }
            } else if kind == .completed || kind == .cancelled {
                // If an earlier un-emitted working state preceded this terminal event in the same poll window, drop the redundant working spinner.
                if let last = outcomes.last, last.0 == .working {
                    outcomes.removeLast()
                }
            }
            outcomes.append((kind, text))
        }

        for rawLine in rawLines {
            guard let s = String(data: rawLine, encoding: .utf8),
                  let json = JSONValue.parse(line: Substring(s)) else { continue }

            // 1. Check completion match first.
            if !watch.match.isEmpty && matchesDict(json, watch.match) {
                var shouldSkip = false
                if let skipKeys = watch.skipIfPresent {
                    for k in skipKeys {
                        if let val = json.value(at: k), val != .null {
                            shouldSkip = true; break
                        }
                    }
                }
                if !shouldSkip {
                    let text = json.string(at: watch.textPath)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !text.isEmpty {
                        appendOutcome(.completed, text)
                        continue
                    } else if watch.startMatch != nil {
                        // Turn completed without an explicit text payload (e.g. tool-only Codex turn).
                        appendOutcome(.completed, "任务已完成")
                        continue
                    }
                }
            }

            // 2. Check cancelled/aborted matchers (e.g. Codex turn_aborted, Qianwen turn_completed cancelled).
            if matchesCancel(json, watch: watch) {
                appendOutcome(.cancelled, "")
                continue
            }

            // 3. Check start-working match (e.g. turn_started / task_started / user message).
            if let startMatch = watch.startMatch, matchesDict(json, startMatch) {
                let text = watch.startTextPath
                    .flatMap { json.string(at: $0) }
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                appendOutcome(.working, (text?.isEmpty == false ? text! : "正在处理中..."))
            }
        }
        return (newOffset, outcomes)
    }

    private func matchesCancel(_ json: JSONValue, watch: WatchSpec) -> Bool {
        if let single = watch.cancelMatch, !single.isEmpty, matchesDict(json, single) {
            return true
        }
        if let list = watch.cancelMatches {
            for rule in list where !rule.isEmpty && matchesDict(json, rule) {
                return true
            }
        }
        return false
    }

    private func matchesDict(_ json: JSONValue, _ expected: [String: String]) -> Bool {
        for (k, v) in expected where json.string(at: k) != v {
            return false
        }
        return true
    }

    /// Checks Antigravity's `conversation_summaries.db` for any tracked working `sessionIDs`
    /// that have already transitioned to IDLE or KILLED (e.g. user clicked Stop mid-invocation
    /// when Antigravity does not invoke the `Stop` hook).
    public static func stoppedAntigravitySessions(
        sessionIDs: [String],
        dbPaths: [String]? = nil
    ) -> [String] {
        guard !sessionIDs.isEmpty else { return [] }
        let candidates: [String] = dbPaths ?? (
            [
                Paths.expand("~/.gemini/antigravity/conversation_summaries.db"),
                Paths.expand("~/.gemini/antigravity-cli/conversation_summaries.db"),
                Paths.expand("~/.gemini/antigravity-ide/conversation_summaries.db"),
            ] + FileGlob.expand("~/Library/Application Support/orca/agy-sessions/*/conversation_summaries.db")
        )
        let existingDBs = candidates.filter { FileManager.default.fileExists(atPath: $0) }
        guard !existingDBs.isEmpty else { return [] }

        var stopped: [String] = []
        for sid in sessionIDs {
            var foundRow = false
            var isRunning = false
            for db in existingDBs {
                let rows = SQLiteReader.rows(
                    db: db,
                    sql: "SELECT status, not_fully_idle, killed FROM conversation_summaries WHERE conversation_id = ? LIMIT 1",
                    args: [sid]
                )
                guard let row = rows.first else { continue }
                foundRow = true
                let status = row.count > 0 ? row[0] : ""
                let notFullyIdle = row.count > 1 ? (Int(row[1]) ?? 0) : 0
                let killed = row.count > 2 ? (Int(row[2]) ?? 0) : 0
                if killed == 0 && (status == "CASCADE_RUN_STATUS_RUNNING" || notFullyIdle != 0) {
                    isRunning = true
                    break
                }
            }
            if foundRow && !isRunning {
                stopped.append(sid)
            }
        }
        return stopped
    }
}
