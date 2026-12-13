import Foundation
import SQLite3

/// Minimal glob supporting `~`, `*`, `?`, `[...]` per path component and `**` for any depth.
public enum FileGlob {
    public static func expand(_ pattern: String) -> [String] {
        let expanded = Paths.expand(pattern)
        let comps = expanded.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var results: [String] = []
        walk(base: "/", comps: ArraySlice(comps), into: &results)
        return results
    }

    private static func isPattern(_ s: String) -> Bool {
        s.contains("*") || s.contains("?") || s.contains("[")
    }

    private static func walk(base: String, comps: ArraySlice<String>, into results: inout [String]) {
        let fm = FileManager.default
        guard let first = comps.first else {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: base, isDirectory: &isDir), !isDir.boolValue { results.append(base) }
            return
        }
        let rest = comps.dropFirst()
        let join: (String) -> String = { base.hasSuffix("/") ? base + $0 : base + "/" + $0 }
        if first == "**" {
            walk(base: base, comps: rest, into: &results)  // zero dirs
            guard let items = try? fm.contentsOfDirectory(atPath: base) else { return }
            for item in items where !item.hasPrefix(".") {
                let p = join(item)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue {
                    walk(base: p, comps: comps, into: &results)
                }
            }
        } else if isPattern(first) {
            guard let items = try? fm.contentsOfDirectory(atPath: base) else { return }
            for item in items where fnmatch(first, item, 0) == 0 {
                walk(base: join(item), comps: rest, into: &results)
            }
        } else {
            let p = join(first)
            if fm.fileExists(atPath: p) { walk(base: p, comps: rest, into: &results) }
        }
    }
}

/// Read-only helper for peeking into other apps' SQLite databases.
public enum SQLiteReader {
    public static func rows(db path: String, sql: String, args: [String] = []) -> [[String]] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { return [] }
        var db: OpaquePointer?
        let hasWAL = fm.fileExists(atPath: path + "-wal")
        let openRC: Int32
        if !hasWAL, let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) {
            openRC = sqlite3_open_v2("file:\(encoded)?mode=ro&immutable=1", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        } else {
            openRC = sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil)
        }
        guard openRC == SQLITE_OK else { sqlite3_close(db); return [] }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1000)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, a) in args.enumerated() { sqlite3_bind_text(stmt, Int32(i + 1), a, -1, transient) }
        var out: [[String]] = []
        let n = sqlite3_column_count(stmt)
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append((0..<n).map { c in sqlite3_column_text(stmt, c).map { String(cString: $0) } ?? "" })
        }
        return out
    }
}
