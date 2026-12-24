import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum GroupBy: String, CaseIterable, Codable, Sendable, Identifiable {
    case agent, model, project
    public var id: String { rawValue }
    public var title: String { title(lang: .zh) }
    public func title(lang: AppLanguage) -> String {
        switch self {
        case .agent:   return L("工具", "Agent", lang: lang)
        case .model:   return L("模型", "Model", lang: lang)
        case .project: return L("项目", "Project", lang: lang)
        }
    }
    var column: String { rawValue }
}

public enum Bucket: String, Codable, Sendable { case hour, day, month }

public struct TokenTotals: Codable, Sendable, Hashable {
    public var input: Int64 = 0
    public var output: Int64 = 0
    public var cacheRead: Int64 = 0
    public var cacheWrite: Int64 = 0
    public var reasoning: Int64 = 0
    public var total: Int64 = 0
    public var calls: Int64 = 0
    public init() {}
    public static func + (a: TokenTotals, b: TokenTotals) -> TokenTotals {
        var r = TokenTotals()
        r.input = a.input + b.input; r.output = a.output + b.output
        r.cacheRead = a.cacheRead + b.cacheRead; r.cacheWrite = a.cacheWrite + b.cacheWrite
        r.reasoning = a.reasoning + b.reasoning; r.total = a.total + b.total; r.calls = a.calls + b.calls
        return r
    }
}

public struct SeriesPoint: Sendable, Hashable, Identifiable {
    public var bucketStart: Date
    public var key: String
    public var totals: TokenTotals
    public var id: String { "\(bucketStart.timeIntervalSince1970)|\(key)" }
}

public struct BreakdownRow: Sendable, Hashable, Identifiable {
    public var key: String
    public var totals: TokenTotals
    public var id: String { key }
}

public struct ReportBucket: Codable, Sendable {
    public var hourStart: Date
    public var agent: String
    public var model: String
    public var project: String
    public var totals: TokenTotals
}

/// SQLite-backed long-term storage of token usage.
/// Raw records are kept forever; `daily_rollup` is a materialized per-day summary written at midnight.
public final class TokenStore: @unchecked Sendable {
    public static let shared = TokenStore(url: Paths.database)

    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "notiheader.tokenstore")

    public init(url: URL) {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(url.path, &db, flags, nil) != SQLITE_OK {
            Log.info("Cannot open database at \(url.path)")
        }
        sqlite3_busy_timeout(db, 5000)
        exec("PRAGMA journal_mode=WAL;")
        exec("""
        CREATE TABLE IF NOT EXISTS usage (
            id TEXT PRIMARY KEY,
            agent TEXT NOT NULL,
            model TEXT NOT NULL,
            project TEXT NOT NULL,
            ts INTEGER NOT NULL,
            input INTEGER NOT NULL DEFAULT 0,
            output INTEGER NOT NULL DEFAULT 0,
            cache_read INTEGER NOT NULL DEFAULT 0,
            cache_write INTEGER NOT NULL DEFAULT 0,
            reasoning INTEGER NOT NULL DEFAULT 0,
            total INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX IF NOT EXISTS idx_usage_ts ON usage(ts);
        CREATE TABLE IF NOT EXISTS file_state (
            path TEXT PRIMARY KEY,
            offset INTEGER NOT NULL,
            size INTEGER NOT NULL,
            mtime REAL NOT NULL,
            ctx TEXT
        );
        CREATE TABLE IF NOT EXISTS daily_rollup (
            day TEXT NOT NULL,
            agent TEXT NOT NULL,
            model TEXT NOT NULL,
            project TEXT NOT NULL,
            input INTEGER, output INTEGER, cache_read INTEGER, cache_write INTEGER, reasoning INTEGER, total INTEGER, calls INTEGER,
            PRIMARY KEY (day, agent, model, project)
        );
        CREATE TABLE IF NOT EXISTS kv (k TEXT PRIMARY KEY, v TEXT);
        PRAGMA user_version = 1;
        """)
        if get("db_migration_v") != "2" {
            normalizeExistingModels()
            normalizeExistingProjects()
            set("db_migration_v", "2")
        }
    }

    deinit { sqlite3_close(db) }

    // MARK: - Low level

    @discardableResult
    private func exec(_ sql: String) -> Bool {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            Log.info("SQL error: \(err.map { String(cString: $0) } ?? "?") in \(sql.prefix(80))")
            sqlite3_free(err)
            return false
        }
        return true
    }

    private func prepare(_ sql: String) -> OpaquePointer? {
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
            Log.info("Prepare failed: \(String(cString: sqlite3_errmsg(db))) — \(sql.prefix(80))")
            return nil
        }
        return stmt
    }

    private func bind(_ stmt: OpaquePointer?, _ idx: Int32, _ value: Any?) {
        switch value {
        case nil: sqlite3_bind_null(stmt, idx)
        case let v as String: sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT)
        case let v as Int64: sqlite3_bind_int64(stmt, idx, v)
        case let v as Int: sqlite3_bind_int64(stmt, idx, Int64(v))
        case let v as Double: sqlite3_bind_double(stmt, idx, v)
        default: sqlite3_bind_null(stmt, idx)
        }
    }

    private func text(_ stmt: OpaquePointer?, _ col: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, col) else { return "" }
        return String(cString: c)
    }

    private func query(_ sql: String, _ args: [Any?] = [], row: (OpaquePointer?) -> Void) {
        queue.sync {
            guard let stmt = prepare(sql) else { return }
            defer { sqlite3_finalize(stmt) }
            for (i, a) in args.enumerated() { bind(stmt, Int32(i + 1), a) }
            while sqlite3_step(stmt) == SQLITE_ROW { row(stmt) }
        }
    }

    private func run(_ sql: String, _ args: [Any?] = []) {
        queue.sync {
            guard let stmt = prepare(sql) else { return }
            defer { sqlite3_finalize(stmt) }
            for (i, a) in args.enumerated() { bind(stmt, Int32(i + 1), a) }
            if sqlite3_step(stmt) != SQLITE_DONE {
                Log.info("Step failed: \(String(cString: sqlite3_errmsg(db)))")
            }
        }
    }

    // MARK: - Writes

    /// Upserts records (same id replaces the previous value — collectors may re-read files).
    @discardableResult
    public func upsert(_ records: [UsageRecord]) -> Int {
        upsertVerified(records).written
    }

    /// Upserts records atomically and reports whether the entire batch committed cleanly.
    /// Collectors MUST NOT advance file offsets when `ok == false`.
    public func upsertVerified(_ records: [UsageRecord]) -> (written: Int, ok: Bool) {
        guard !records.isEmpty else { return (0, true) }
        var n = 0
        var ok = false
        queue.sync {
            guard exec("BEGIN") else { return }
            let sql = """
            INSERT INTO usage (id, agent, model, project, ts, input, output, cache_read, cache_write, reasoning, total)
            VALUES (?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET agent=excluded.agent, model=excluded.model, project=excluded.project,
              ts=excluded.ts, input=excluded.input, output=excluded.output, cache_read=excluded.cache_read,
              cache_write=excluded.cache_write, reasoning=excluded.reasoning, total=excluded.total
            """
            guard let stmt = prepare(sql) else { _ = exec("ROLLBACK"); return }
            var stepFailed = false
            for r in records {
                sqlite3_reset(stmt)
                bind(stmt, 1, r.id); bind(stmt, 2, r.agent); bind(stmt, 3, r.model); bind(stmt, 4, r.project)
                bind(stmt, 5, Int64(r.timestamp.timeIntervalSince1970))
                bind(stmt, 6, r.input); bind(stmt, 7, r.output); bind(stmt, 8, r.cacheRead)
                bind(stmt, 9, r.cacheWrite); bind(stmt, 10, r.reasoning); bind(stmt, 11, r.total)
                if sqlite3_step(stmt) == SQLITE_DONE {
                    n += 1
                } else {
                    Log.info("Upsert step failed: \(String(cString: sqlite3_errmsg(db)))")
                    stepFailed = true
                    break
                }
            }
            sqlite3_finalize(stmt)
            if stepFailed {
                _ = exec("ROLLBACK")
                n = 0
                ok = false
            } else if exec("COMMIT") {
                ok = true
            } else {
                _ = exec("ROLLBACK")
                n = 0
                ok = false
            }
        }
        return (n, ok)
    }

    // MARK: - File state (incremental collectors)

    public struct FileState: Sendable {
        public var offset: Int64
        public var size: Int64
        public var mtime: Double
        public var ctx: String?
        public init(offset: Int64, size: Int64, mtime: Double, ctx: String?) {
            self.offset = offset; self.size = size; self.mtime = mtime; self.ctx = ctx
        }
    }

    public func fileState(_ path: String) -> FileState? {
        var st: FileState?
        query("SELECT offset, size, mtime, ctx FROM file_state WHERE path=?", [path]) { s in
            st = FileState(offset: sqlite3_column_int64(s, 0), size: sqlite3_column_int64(s, 1),
                           mtime: sqlite3_column_double(s, 2),
                           ctx: sqlite3_column_type(s, 3) == SQLITE_NULL ? nil : text(s, 3))
        }
        return st
    }

    public func setFileState(_ path: String, _ st: FileState) {
        run("INSERT OR REPLACE INTO file_state (path, offset, size, mtime, ctx) VALUES (?,?,?,?,?)",
            [path, st.offset, st.size, st.mtime, st.ctx])
    }

    public func resetCollectorState() {
        run("DELETE FROM file_state")
    }

    // MARK: - KV

    public func get(_ key: String) -> String? {
        var v: String?
        query("SELECT v FROM kv WHERE k=?", [key]) { v = text($0, 0) }
        return v
    }

    public func set(_ key: String, _ value: String?) {
        if let value { run("INSERT OR REPLACE INTO kv (k, v) VALUES (?,?)", [key, value]) }
        else { run("DELETE FROM kv WHERE k=?", [key]) }
    }

    /// First accepted turn wins atomically across restarts; inability to persist fails closed.
    public func claimDoubaoStop(_ digest: String) -> Bool {
        guard digest.range(of: #"^[a-f0-9]{64}$"#, options:.regularExpression) != nil else { return false }
        return queue.sync {
            guard let stmt = prepare("INSERT OR IGNORE INTO kv (k, v) VALUES (?, '1')") else { return false }
            defer { sqlite3_finalize(stmt) }
            bind(stmt,1,"doubao_official_stop:" + digest)
            return sqlite3_step(stmt) == SQLITE_DONE && sqlite3_changes(db) == 1
        }
    }

    // MARK: - Reads

    private static let sumColumns = "SUM(input), SUM(output), SUM(cache_read), SUM(cache_write), SUM(reasoning), SUM(total), COUNT(*)"

    private func totals(_ s: OpaquePointer?, from col: Int32) -> TokenTotals {
        var t = TokenTotals()
        t.input = sqlite3_column_int64(s, col); t.output = sqlite3_column_int64(s, col + 1)
        t.cacheRead = sqlite3_column_int64(s, col + 2); t.cacheWrite = sqlite3_column_int64(s, col + 3)
        t.reasoning = sqlite3_column_int64(s, col + 4); t.total = sqlite3_column_int64(s, col + 5)
        t.calls = sqlite3_column_int64(s, col + 6)
        return t
    }

    public func totals(from: Date, to: Date, agent: String? = nil) -> TokenTotals {
        var t = TokenTotals()
        var sql = "SELECT \(Self.sumColumns) FROM usage WHERE ts >= ? AND ts < ?"
        var args: [Any?] = [Int64(from.timeIntervalSince1970), Int64(to.timeIntervalSince1970)]
        if let agent { sql += " AND agent = ?"; args.append(agent) }
        query(sql, args) { t = totals($0, from: 0) }
        return t
    }

    /// Totals grouped by agent / model / project in [from, to).
    public func breakdown(from: Date, to: Date, by group: GroupBy, filter: [GroupBy: String] = [:]) -> [BreakdownRow] {
        var rows: [BreakdownRow] = []
        let (whereSQL, args) = whereClause(from: from, to: to, filter: filter)
        query("SELECT \(group.column), \(Self.sumColumns) FROM usage \(whereSQL) GROUP BY \(group.column) ORDER BY SUM(total) DESC, \(group.column) ASC", args) { s in
            rows.append(BreakdownRow(key: text(s, 0), totals: totals(s, from: 1)))
        }
        return rows
    }

    /// Totals grouped by `(primary, secondary)` in [from, to), with each primary group's
    /// secondary rows sorted deterministically from largest total to smallest (tie-broken by key).
    public func nestedBreakdown(from: Date, to: Date, by primary: GroupBy, then secondary: GroupBy) -> [String: [BreakdownRow]] {
        var grouped: [String: [BreakdownRow]] = [:]
        let sql = """
        SELECT \(primary.column), \(secondary.column), \(Self.sumColumns)
        FROM usage
        WHERE ts >= ? AND ts < ?
        GROUP BY \(primary.column), \(secondary.column)
        ORDER BY \(primary.column) ASC, SUM(total) DESC, \(secondary.column) ASC
        """
        query(sql, [Int64(from.timeIntervalSince1970), Int64(to.timeIntervalSince1970)]) { s in
            let pKey = text(s, 0)
            let sKey = text(s, 1)
            grouped[pKey, default: []].append(BreakdownRow(key: sKey, totals: totals(s, from: 2)))
        }
        return grouped
    }

    /// Time series bucketed by local hour, day, or month, split by group.
    public func series(from: Date, to: Date, bucket: Bucket, by group: GroupBy, filter: [GroupBy: String] = [:]) -> [SeriesPoint] {
        let fmt: String
        switch bucket {
        case .hour:  fmt = "%Y-%m-%d %H:00:00"
        case .day:   fmt = "%Y-%m-%d 00:00:00"
        case .month: fmt = "%Y-%m-01 00:00:00"
        }
        let (whereSQL, args) = whereClause(from: from, to: to, filter: filter)
        let sql = """
        SELECT strftime('\(fmt)', ts, 'unixepoch', 'localtime') AS b, \(group.column), \(Self.sumColumns)
        FROM usage \(whereSQL) GROUP BY b, \(group.column) ORDER BY b ASC, \(group.column) ASC
        """
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX"); df.timeZone = .current
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var points: [SeriesPoint] = []
        query(sql, args) { s in
            guard let d = df.date(from: text(s, 0)) else { return }
            points.append(SeriesPoint(bucketStart: d, key: text(s, 1), totals: totals(s, from: 2)))
        }
        return points
    }

    private func whereClause(from: Date, to: Date, filter: [GroupBy: String]) -> (String, [Any?]) {
        var sql = "WHERE ts >= ? AND ts < ?"
        var args: [Any?] = [Int64(from.timeIntervalSince1970), Int64(to.timeIntervalSince1970)]
        for (g, v) in filter.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            sql += " AND \(g.column) = ?"; args.append(v)
        }
        return (sql, args)
    }

    /// Hourly buckets (agent × model × project) for reporting.
    public func reportBuckets(from: Date, to: Date) -> [ReportBucket] {
        let sql = """
        SELECT (ts / 3600) * 3600 AS h, agent, model, project, \(Self.sumColumns)
        FROM usage WHERE ts >= ? AND ts < ? GROUP BY h, agent, model, project ORDER BY h
        """
        var out: [ReportBucket] = []
        query(sql, [Int64(from.timeIntervalSince1970), Int64(to.timeIntervalSince1970)]) { s in
            out.append(ReportBucket(hourStart: Date(timeIntervalSince1970: Double(sqlite3_column_int64(s, 0))),
                                    agent: text(s, 1), model: text(s, 2), project: text(s, 3), totals: totals(s, from: 4)))
        }
        return out
    }

    /// Materializes per-day totals for the given local day (called at midnight; idempotent).
    public func rollup(day: Date, calendar: Calendar = .current) {
        let start = calendar.startOfDay(for: day)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return }
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"; df.timeZone = calendar.timeZone
        let key = df.string(from: start)
        run("DELETE FROM daily_rollup WHERE day = ?", [key])
        run("""
        INSERT INTO daily_rollup (day, agent, model, project, input, output, cache_read, cache_write, reasoning, total, calls)
        SELECT ?, agent, model, project, \(Self.sumColumns) FROM usage WHERE ts >= ? AND ts < ? GROUP BY agent, model, project
        """, [key, Int64(start.timeIntervalSince1970), Int64(end.timeIntervalSince1970)])
    }

    public func recordCount() -> Int64 {
        var n: Int64 = 0
        query("SELECT COUNT(*) FROM usage") { n = sqlite3_column_int64($0, 0) }
        return n
    }

    public func earliestTimestamp() -> Date? {
        var ts: Int64?
        query("SELECT MIN(ts) FROM usage") { s in
            if sqlite3_column_type(s, 0) != SQLITE_NULL {
                ts = sqlite3_column_int64(s, 0)
            }
        }
        return ts.map { Date(timeIntervalSince1970: Double($0)) }
    }

    /// Normalizes any stored model names (e.g. `claude-opus-5-5-medium` -> `claude-opus-5-5`).
    @discardableResult
    public func normalizeExistingModels() -> Int {
        var distinct: [String] = []
        query("SELECT DISTINCT model FROM usage") { s in
            distinct.append(text(s, 0))
        }
        var updated = 0
        for raw in distinct {
            let clean = ModelName.normalize(raw)
            if clean != raw {
                run("UPDATE usage SET model = ? WHERE model = ?", [clean, raw])
                updated += 1
            }
        }
        if updated > 0 {
            // Rebuild daily_rollup rows if any exist so rollups stay consistent.
            var days: [String] = []
            query("SELECT DISTINCT day FROM daily_rollup") { days.append(text($0, 0)) }
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yyyy-MM-dd"
            for dayStr in days {
                if let d = df.date(from: dayStr) { rollup(day: d) }
            }
        }
        return updated
    }

    /// Normalizes stored project paths so home/temp/auto-timestamp workspaces unify into `""` ("(未知项目)").
    @discardableResult
    public func normalizeExistingProjects() -> Int {
        var distinct: [String] = []
        query("SELECT DISTINCT project FROM usage WHERE project != ''") { s in
            distinct.append(text(s, 0))
        }
        var updated = 0
        for raw in distinct {
            let clean = ProjectName.normalize(raw)
            if clean != raw {
                run("UPDATE usage SET project = ? WHERE project = ?", [clean, raw])
                updated += 1
            }
        }
        if updated > 0 {
            var days: [String] = []
            query("SELECT DISTINCT day FROM daily_rollup") { days.append(text($0, 0)) }
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yyyy-MM-dd"
            for dayStr in days {
                if let d = df.date(from: dayStr) { rollup(day: d) }
            }
        }
        return updated
    }
}
