import Foundation

// MARK: - Collector plumbing

/// A token usage source. Implement this protocol (and register it in `CollectorFactory`)
/// when an agent's logs need custom parsing; most agents can use the generic `jsonl` collector.
public protocol UsageCollector {
    var agentID: String { get }
    /// Scan sources incrementally and store new records. Returns number of records written.
    func collect(into store: TokenStore) -> Int
}

public enum CollectorFactory {
    public typealias Builder = (AgentSpec, UsageSourceSpec) -> UsageCollector?
    nonisolated(unsafe) private static var builders: [String: Builder] = [
        "jsonl": { JSONLCollector(spec: $0, source: $1) },
        "codex": { CodexCollector(spec: $0, source: $1) },
        "opencode": { OpenCodeCollector(spec: $0, source: $1) },
    ]

    public static func register(_ name: String, builder: @escaping Builder) { builders[name] = builder }

    public static func make(for spec: AgentSpec) -> UsageCollector? {
        guard let src = spec.usage, let b = builders[src.collector] else { return nil }
        return b(spec, src)
    }
}

/// Named project resolvers referenced by `usage.projectResolver`.
public enum ProjectResolvers {
    public typealias Resolver = (_ file: String, _ line: JSONValue) -> String?
    nonisolated(unsafe) private static var cache: [String: [String: String]] = [:]
    nonisolated(unsafe) private static var claudeParentCwdCache: [String: String] = [:]
    nonisolated(unsafe) private static var resolvers: [String: Resolver] = [
        "antigravity": { file, _ in antigravityWorkspace(transcript: file) },
        "claude-code": { file, line in claudeCodeProject(file: file, line: line) },
    ]

    public static func register(_ name: String, _ r: @escaping Resolver) { resolvers[name] = r }
    public static func resolve(_ name: String?, file: String, line: JSONValue) -> String? {
        guard let name, let r = resolvers[name] else { return nil }
        return r(file, line)
    }
    public static func clearCache() {
        cache.removeAll()
        claudeParentCwdCache.removeAll()
        ProjectName.clearCache()
    }

    /// Attributes Claude Code subagent sessions (`.../<sessionId>/subagents/agent-*.jsonl`)
    /// back to their parent session's project directory even when the subagent ran in a temp/worktree dir.
    static func claudeCodeProject(file: String, line: JSONValue) -> String? {
        if let subRange = file.range(of: "/subagents/") {
            let parentSessionDir = String(file[..<subRange.lowerBound])
            let parentJSONL = parentSessionDir + ".jsonl"
            if let parentCwd = cachedClaudeParentCwd(parentJSONL: parentJSONL), !parentCwd.isEmpty {
                return parentCwd
            }
        }
        if let rawCwd = line.string(at: "cwd"), !rawCwd.isEmpty {
            return ProjectName.normalize(rawCwd)
        }
        return nil
    }

    private static func cachedClaudeParentCwd(parentJSONL: String) -> String? {
        if let hit = claudeParentCwdCache[parentJSONL] {
            return hit.isEmpty ? nil : hit
        }
        var found: String?
        if let fh = FileHandle(forReadingAtPath: parentJSONL) {
            defer { try? fh.close() }
            // Read the first 64 KB of the parent session log to find its initial `cwd`.
            let data = fh.readData(ofLength: 64 * 1024)
            if let text = String(data: data, encoding: .utf8) {
                for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                    guard line.contains("\"cwd\""), let json = JSONValue.parse(line: line) else { continue }
                    if let cwd = json.string(at: "cwd") {
                        let normalized = ProjectName.normalize(cwd)
                        if !normalized.isEmpty {
                            found = normalized
                            break
                        }
                    }
                }
            }
        }
        claudeParentCwdCache[parentJSONL] = found ?? ""
        return found
    }

    /// .../<root>/brain/<conversationId>/.system_generated/logs/transcript.jsonl
    ///   -> workspace of the conversation from <root>/conversation_summaries.db
    static func antigravityWorkspace(transcript file: String) -> String? {
        let comps = file.split(separator: "/").map(String.init)
        guard let bi = comps.lastIndex(of: "brain"), bi + 1 < comps.count else { return nil }
        let convID = comps[bi + 1]
        let root = "/" + comps[..<bi].joined(separator: "/")
        let dbPath = root + "/conversation_summaries.db"
        if cache[dbPath] == nil {
            var map: [String: String] = [:]
            for row in SQLiteReader.rows(db: dbPath, sql: "SELECT conversation_id, workspace_uris, parent_conversation_id FROM conversation_summaries") {
                guard row.count >= 2 else { continue }
                if let data = row[1].data(using: .utf8),
                   let arr = try? JSONSerialization.jsonObject(with: data) as? [String],
                   let first = arr.first {
                    map[row[0]] = first.replacingOccurrences(of: "file://", with: "").removingPercentEncoding ?? first
                } else if row.count >= 3, !row[2].isEmpty {
                    map[row[0]] = "@parent:" + row[2]
                }
            }
            cache[dbPath] = map
        }
        guard var ws = cache[dbPath]?[convID] else { return nil }
        // Sub-agents inherit their parent's workspace.
        var hops = 0
        while ws.hasPrefix("@parent:"), hops < 5 {
            ws = cache[dbPath]?[String(ws.dropFirst(8))] ?? ""
            hops += 1
        }
        return ws.isEmpty || ws.hasPrefix("@parent:") ? nil : ws
    }
}

// MARK: - Incremental JSONL reader

enum IncrementalJSONL {
    private static let zstdCandidates = [
        "/opt/homebrew/bin/zstd",
        "/usr/local/bin/zstd",
        "/opt/miniconda3/bin/zstd",
        "/opt/anaconda3/bin/zstd",
        "/usr/bin/zstd",
    ]

    private static func findZstd() -> String? {
        let fm = FileManager.default
        for p in zstdCandidates where fm.isExecutableFile(atPath: p) { return p }
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let p = "\(dir)/zstd"
                if fm.isExecutableFile(atPath: p) { return p }
            }
        }
        return nil
    }

    /// Reads new complete lines appended since the last call (or full stream for `.zst` compressed files).
    /// `ctx` persists between calls (per file).
    static func read(path: String, store: TokenStore, rescan: Bool = false,
                     process: (_ line: Substring, _ offset: Int64, _ ctx: inout [String: JSONValue]) -> [UsageRecord]) -> Int {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.int64Value else { return 0 }
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0

        var state = store.fileState(path)
        if let s = state, s.size == size, s.mtime == mtime { return 0 }

        if path.hasSuffix(".zst") {
            return readZstd(path: path, size: size, mtime: mtime, store: store, process: process)
        }

        var ctx: [String: JSONValue] = [:]
        if let s = state, s.offset <= size, !rescan {
            if let c = s.ctx, let v = JSONValue.parse(Data(c.utf8)), case .object(let o) = v { ctx = o }
        } else {
            state = nil
        }
        var offset = state?.offset ?? 0
        guard let fh = FileHandle(forReadingAtPath: path) else { return 0 }
        defer { try? fh.close() }
        do { try fh.seek(toOffset: UInt64(offset)) } catch { return 0 }

        var written = 0
        var allOK = true
        var carry = Data()
        var batch: [UsageRecord] = []
        let chunkSize = 4 << 20
        let maxCarryBytes = 16 << 20
        while true {
            let chunk = fh.readData(ofLength: chunkSize)
            if chunk.isEmpty { break }
            carry.append(chunk)
            // Process complete lines only; guard against unbounded carry on corrupted/binary files.
            guard let lastNL = carry.lastIndex(of: 0x0A) else {
                if carry.count > maxCarryBytes {
                    offset += Int64(carry.count)
                    carry.removeAll(keepingCapacity: false)
                }
                continue
            }
            let complete = carry[carry.startIndex...lastNL]
            var lineStart = offset
            for rawLine in complete.split(separator: 0x0A, omittingEmptySubsequences: false) {
                let len = Int64(rawLine.count) + 1
                defer { lineStart += len }
                if rawLine.isEmpty { continue }
                if let s = String(data: rawLine, encoding: .utf8) {
                    batch.append(contentsOf: process(Substring(s), lineStart, &ctx))
                }
            }
            // `split` on the trailing newline yields an extra empty element; correct the offset.
            offset += Int64(complete.count)
            carry = Data(carry[carry.index(after: lastNL)...])
            if batch.count > 2000 {
                let res = store.upsertVerified(batch)
                written += res.written
                batch.removeAll()
                if !res.ok { allOK = false; break }
            }
        }
        if allOK && !batch.isEmpty {
            let res = store.upsertVerified(batch)
            written += res.written
            if !res.ok { allOK = false }
        }
        if allOK {
            let ctxString: String? = ctx.isEmpty ? nil :
                (try? JSONEncoder().encode(JSONValue.object(ctx))).flatMap { String(data: $0, encoding: .utf8) }
            store.setFileState(path, .init(offset: offset, size: size, mtime: mtime, ctx: ctxString))
        }
        return written
    }

    private static func readZstd(path: String, size: Int64, mtime: Double, store: TokenStore,
                                 process: (_ line: Substring, _ offset: Int64, _ ctx: inout [String: JSONValue]) -> [UsageRecord]) -> Int {
        guard let zstdPath = findZstd() else {
            Log.info("Skipping compressed log \(path): zstd not found (install via `brew install zstd`)")
            return 0
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: zstdPath)
        proc.arguments = ["-dc", "--", path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch {
            Log.info("Failed to run zstd on \(path): \(error)")
            return 0
        }

        let fh = pipe.fileHandleForReading
        var ctx: [String: JSONValue] = [:]
        var offset: Int64 = 0
        var carry = Data()
        var batch: [UsageRecord] = []
        let chunkSize = 4 << 20
        let maxCarryBytes = 16 << 20
        while true {
            let chunk = fh.readData(ofLength: chunkSize)
            if chunk.isEmpty { break }
            carry.append(chunk)
            guard let lastNL = carry.lastIndex(of: 0x0A) else {
                if carry.count > maxCarryBytes {
                    offset += Int64(carry.count)
                    carry.removeAll(keepingCapacity: false)
                }
                continue
            }
            let complete = carry[carry.startIndex...lastNL]
            var lineStart = offset
            for rawLine in complete.split(separator: 0x0A, omittingEmptySubsequences: false) {
                let len = Int64(rawLine.count) + 1
                defer { lineStart += len }
                if rawLine.isEmpty { continue }
                if let s = String(data: rawLine, encoding: .utf8) {
                    batch.append(contentsOf: process(Substring(s), lineStart, &ctx))
                }
            }
            offset += Int64(complete.count)
            carry = Data(carry[carry.index(after: lastNL)...])
        }
        if !carry.isEmpty, let s = String(data: carry, encoding: .utf8) {
            batch.append(contentsOf: process(Substring(s), offset, &ctx))
        }
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return 0 }
        let res = store.upsertVerified(batch)
        if res.ok {
            store.setFileState(path, .init(offset: size, size: size, mtime: mtime, ctx: nil))
        }
        return res.written
    }
}

// MARK: - Generic JSONL collector (configured entirely from the plugin JSON)

public struct JSONLCollector: UsageCollector {
    public let spec: AgentSpec
    public let source: UsageSourceSpec
    public var agentID: String { spec.id }

    public func collect(into store: TokenStore) -> Int {
        guard let f = source.fields else { return 0 }
        var n = 0
        for pattern in source.glob ?? [] {
            for file in FileGlob.expand(pattern) {
                let stem = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
                let fileFallbackDate = ((try? FileManager.default.attributesOfItem(atPath: file)[.modificationDate]) as? Date) ?? Date()
                n += IncrementalJSONL.read(path: file, store: store, rescan: source.rescan == true) { line, offset, _ in
                    guard let json = JSONValue.parse(line: line) else { return [] }
                    if let m = source.match {
                        for (k, v) in m where json.string(at: k) != v { return [] }
                    }
                    let model = f.model.flatMap { json.string(at: $0) } ?? "unknown"
                    if source.skipModels?.contains(model) == true { return [] }
                    let input = json.int(at: f.input), output = json.int(at: f.output)
                    let cr = json.int(at: f.cacheRead), cw = json.int(at: f.cacheWrite)
                    if input + output + cr + cw == 0 { return [] }
                    let extra = ["file": file, "offset": String(offset), "fileStem": stem]
                    let id = f.id.flatMap { json.render(template: $0, extra: extra) } ?? "\(file)#\(offset)"
                    let ts = DateParse.parse(f.timestamp.flatMap { json.value(at: $0) }) ?? fileFallbackDate
                    let project = ProjectResolvers.resolve(source.projectResolver, file: file, line: json)
                        ?? f.project.flatMap { json.string(at: $0) } ?? ""
                    return [UsageRecord(id: "\(spec.id):\(id)", agent: spec.id, model: model, project: project, timestamp: ts,
                                        input: f.inputIncludesCache == true ? input - cr : input,
                                        output: output, cacheRead: cr, cacheWrite: cw, reasoning: json.int(at: f.reasoning))]
                }
            }
        }
        return n
    }
}

// MARK: - Codex collector
//
// Codex rollout files (~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl) emit cumulative
// `token_count` events. We store deltas of `total_token_usage` so repeated events are not
// double-counted, and track model / cwd from `turn_context` & `session_meta` lines.

public struct CodexCollector: UsageCollector {
    public let spec: AgentSpec
    public let source: UsageSourceSpec
    public var agentID: String { spec.id }

    public func collect(into store: TokenStore) -> Int {
        var allFiles: [String] = []
        for pattern in source.glob ?? [] {
            allFiles.append(contentsOf: FileGlob.expand(pattern))
        }
        // Prefer uncompressed .jsonl over archived .jsonl.zst for the same session so incremental
        // delta rows and full-reparse .zst rows never collide on the same primary key.
        func sessionID(for file: String) -> String {
            var stem = (file as NSString).lastPathComponent
            if stem.hasSuffix(".zst") { stem = String(stem.dropLast(4)) }
            if stem.hasSuffix(".jsonl") { stem = String(stem.dropLast(6)) }
            return stem.count >= 36 ? String(stem.suffix(36)) : stem
        }
        var uncompressedSessions = Set<String>()
        for file in allFiles where !file.hasSuffix(".zst") {
            uncompressedSessions.insert(sessionID(for: file))
        }

        var n = 0
        for file in allFiles {
            let sid = sessionID(for: file)
            if file.hasSuffix(".zst") && uncompressedSessions.contains(sid) {
                continue
            }
            let fileFallbackDate = ((try? FileManager.default.attributesOfItem(atPath: file)[.modificationDate]) as? Date) ?? Date()
            n += IncrementalJSONL.read(path: file, store: store) { line, offset, ctx in
                // Cheap pre-filter before JSON parsing.
                guard line.contains("\"token_count\"") || line.contains("\"turn_context\"") || line.contains("\"session_meta\"") else { return [] }
                guard let json = JSONValue.parse(line: line) else { return [] }
                let type = json.string(at: "type")
                let payload = json["payload"]
                if type == "session_meta" {
                    if let cwd = payload?.string(at: "cwd") { ctx["cwd"] = .string(cwd) }
                    return []
                }
                if type == "turn_context" {
                    if let m = payload?.string(at: "model") { ctx["model"] = .string(m) }
                    if let cwd = payload?.string(at: "cwd") { ctx["cwd"] = .string(cwd) }
                    return []
                }
                guard type == "event_msg", payload?.string(at: "type") == "token_count",
                      let total = payload?.value(at: "info.total_token_usage") else { return [] }
                let cur = (input: total.int(at: "input_tokens"), cached: total.int(at: "cached_input_tokens"),
                           output: total.int(at: "output_tokens"), reasoning: total.int(at: "reasoning_output_tokens"),
                           cacheWrite: total.int(at: "cache_write_input_tokens"))
                let prev = (input: ctx["p_in"]?.intValue ?? 0, cached: ctx["p_cached"]?.intValue ?? 0,
                            output: ctx["p_out"]?.intValue ?? 0, reasoning: ctx["p_reason"]?.intValue ?? 0,
                            cacheWrite: ctx["p_cw"]?.intValue ?? 0)
                ctx["p_in"] = .number(Double(cur.input)); ctx["p_cached"] = .number(Double(cur.cached))
                ctx["p_out"] = .number(Double(cur.output)); ctx["p_reason"] = .number(Double(cur.reasoning))
                ctx["p_cw"] = .number(Double(cur.cacheWrite))
                var dIn = cur.input - prev.input, dCached = cur.cached - prev.cached
                var dOut = cur.output - prev.output, dReason = cur.reasoning - prev.reasoning
                var dCW = cur.cacheWrite - prev.cacheWrite
                if dIn < 0 || dOut < 0 || dCached < 0 || dReason < 0 || dCW < 0 {
                    // Counter reset (e.g. new context) — fall back to last_token_usage.
                    let last = payload?.value(at: "info.last_token_usage")
                    dIn = last?.int(at: "input_tokens") ?? 0; dCached = last?.int(at: "cached_input_tokens") ?? 0
                    dOut = last?.int(at: "output_tokens") ?? 0; dReason = last?.int(at: "reasoning_output_tokens") ?? 0
                    dCW = last?.int(at: "cache_write_input_tokens") ?? 0
                }
                if dIn + dOut + dCW == 0 { return [] }
                let ordinal = json.string(at: "ordinal") ?? String(offset)
                let ts = DateParse.parse(json["timestamp"]) ?? fileFallbackDate
                return [UsageRecord(id: "codex:\(sid):\(ordinal)", agent: spec.id,
                                    model: ctx["model"]?.stringValue ?? "unknown",
                                    project: ctx["cwd"]?.stringValue ?? "",
                                    timestamp: ts,
                                    input: dIn - max(0, dCached), output: dOut,
                                    cacheRead: max(0, dCached), cacheWrite: max(0, dCW), reasoning: max(0, dReason))]
            }
        }
        return n
    }
}

// MARK: - OpenCode collector
//
// OpenCode stores sessions and assistant message token usage in ~/.local/share/opencode/opencode.db
// (SQLite with WAL). Subagent sessions carry `parent_id`, so we attribute their usage to the parent
// session's directory when present.

public struct OpenCodeCollector: UsageCollector {
    public let spec: AgentSpec
    public let source: UsageSourceSpec
    public var agentID: String { spec.id }

    public func collect(into store: TokenStore) -> Int {
        var total = 0
        for pattern in source.glob ?? [] {
            for dbPath in FileGlob.expand(pattern) {
                total += collectDB(at: dbPath, into: store)
            }
        }
        return total
    }

    private func collectDB(at dbPath: String, into store: TokenStore) -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dbPath) else { return 0 }

        // Check combined mtime/size of main DB + WAL to skip unchanged DBs cheaply.
        let mainAttrs = try? fm.attributesOfItem(atPath: dbPath)
        let walAttrs = try? fm.attributesOfItem(atPath: dbPath + "-wal")
        let mainMtime = (mainAttrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let walMtime = (walAttrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let latestMtime = max(mainMtime, walMtime)
        let combinedSize = ((mainAttrs?[.size] as? NSNumber)?.int64Value ?? 0)
            + ((walAttrs?[.size] as? NSNumber)?.int64Value ?? 0)

        let stateKey = "opencode:\(dbPath)"
        let prev = store.fileState(stateKey)
        if let prev, prev.size == combinedSize, abs(prev.mtime - latestMtime) < 0.001 {
            return 0
        }
        let cursorMs = prev?.offset ?? 0

        let sql = """
        SELECT m.id,
               COALESCE(NULLIF(p.directory, ''), s.directory, ''),
               COALESCE(json_extract(m.data, '$.modelID'), ''),
               COALESCE(json_extract(m.data, '$.tokens.input'), 0),
               COALESCE(json_extract(m.data, '$.tokens.output'), 0),
               COALESCE(json_extract(m.data, '$.tokens.reasoning'), 0),
               COALESCE(json_extract(m.data, '$.tokens.cache.read'), 0),
               COALESCE(json_extract(m.data, '$.tokens.cache.write'), 0),
               m.time_created,
               m.time_updated
        FROM message m
        LEFT JOIN session s ON s.id = m.session_id
        LEFT JOIN session p ON p.id = s.parent_id
        WHERE json_extract(m.data, '$.role') = 'assistant'
          AND m.time_updated >= ?
        ORDER BY m.time_updated ASC
        """
        let rows = SQLiteReader.rows(db: dbPath, sql: sql, args: [String(cursorMs)])
        var batch: [UsageRecord] = []
        var maxUpdated = cursorMs
        for r in rows where r.count >= 10 {
            let msgID = r[0]
            let rawDir = r[1]
            let model = r[2]
            let input = Int64(r[3]) ?? 0
            let output = Int64(r[4]) ?? 0
            let reasoning = Int64(r[5]) ?? 0
            let cacheRead = Int64(r[6]) ?? 0
            let cacheWrite = Int64(r[7]) ?? 0
            let createdMs = Int64(r[8]) ?? 0
            let updatedMs = Int64(r[9]) ?? createdMs
            if updatedMs > maxUpdated { maxUpdated = updatedMs }
            guard !msgID.isEmpty, (input + output + reasoning + cacheRead + cacheWrite) > 0 else { continue }
            let ts = Date(timeIntervalSince1970: Double(createdMs > 0 ? createdMs : updatedMs) / 1000.0)
            batch.append(UsageRecord(
                id: "\(agentID):\(msgID)",
                agent: agentID,
                model: model,
                project: ProjectName.normalize(rawDir),
                timestamp: ts,
                input: max(0, input),
                output: max(0, output),
                cacheRead: max(0, cacheRead),
                cacheWrite: max(0, cacheWrite),
                reasoning: max(0, reasoning)
            ))
        }
        let written = batch.isEmpty ? 0 : store.upsert(batch)
        store.setFileState(stateKey, TokenStore.FileState(
            offset: maxUpdated,
            size: combinedSize,
            mtime: latestMtime,
            ctx: nil
        ))
        return written
    }
}

// MARK: - Engine

public final class CollectorEngine: @unchecked Sendable {
    public static let shared = CollectorEngine()
    private let queue = DispatchQueue(label: "notiheader.collector", qos: .utility)
    private var running = false
    private let lock = NSLock()

    /// Runs all collectors. Thread-safe & cross-process serialized via `flock`.
    /// When `waitIfBusy` is false (periodic background runs), overlapping in-process calls are coalesced.
    @discardableResult
    public func runAll(store: TokenStore = .shared, registry: AgentRegistry = .shared, waitIfBusy: Bool = false) -> Int {
        lock.lock()
        if running && !waitIfBusy { lock.unlock(); return 0 }
        while running {
            lock.unlock()
            Thread.sleep(forTimeInterval: 0.05)
            lock.lock()
        }
        running = true; lock.unlock()
        defer { lock.lock(); running = false; lock.unlock() }

        let lockFD = open(Paths.collectLockFile.path, O_CREAT | O_RDWR, 0o600)
        if lockFD >= 0 {
            let mode = waitIfBusy ? LOCK_EX : (LOCK_EX | LOCK_NB)
            if flock(lockFD, mode) != 0 {
                close(lockFD)
                return 0
            }
        }
        defer {
            if lockFD >= 0 {
                flock(lockFD, LOCK_UN)
                close(lockFD)
            }
        }

        ProjectResolvers.clearCache()
        var total = 0
        for spec in registry.all {
            guard let c = CollectorFactory.make(for: spec) else { continue }
            let started = Date()
            let n = c.collect(into: store)
            total += n
            if n > 0 { Log.info("collector \(spec.id): \(n) records in \(String(format: "%.2f", Date().timeIntervalSince(started)))s") }
        }
        return total
    }

    public func runAsync(completion: (@Sendable (Int) -> Void)? = nil) {
        queue.async { [self] in
            let n = runAll()
            completion?(n)
        }
    }
}
