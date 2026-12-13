import Foundation
import SQLite3

/// Minimal glob supporting `~`, `*`, `?`, `[...]` per path component and `**` for any depth.
public enum FileGlob {
    private static let maxDepth = 24
    private static let maxResults = 10_000

    private struct DirID: Hashable {
        let dev: dev_t
        let ino: ino_t
    }

    public static func expand(_ pattern: String) -> [String] {
        let expanded = Paths.expand(pattern)
        let comps = expanded.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var results: [String] = []
        var visited = Set<DirID>()
        walk(base: "/", comps: ArraySlice(comps), depth: 0, visited: &visited, into: &results)
        return results
    }

    private static func isPattern(_ s: String) -> Bool {
        s.contains("*") || s.contains("?") || s.contains("[")
    }

    private static func nonSymlinkDirID(_ path: String) -> DirID? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        let mode = st.st_mode & S_IFMT
        guard mode == S_IFDIR else { return nil } // rejects symlinks (S_IFLNK) and non-dirs
        return DirID(dev: st.st_dev, ino: st.st_ino)
    }

    private static func walk(
        base: String,
        comps: ArraySlice<String>,
        depth: Int,
        visited: inout Set<DirID>,
        into results: inout [String]
    ) {
        guard results.count < maxResults, depth <= maxDepth else { return }
        let fm = FileManager.default
        guard let first = comps.first else {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: base, isDirectory: &isDir), !isDir.boolValue { results.append(base) }
            return
        }
        let rest = comps.dropFirst()
        let join: (String) -> String = { base.hasSuffix("/") ? base + $0 : base + "/" + $0 }
        if first == "**" {
            walk(base: base, comps: rest, depth: depth, visited: &visited, into: &results)  // zero dirs
            guard let items = try? fm.contentsOfDirectory(atPath: base) else { return }
            for item in items where !item.hasPrefix(".") {
                if results.count >= maxResults { return }
                let p = join(item)
                guard let dirID = nonSymlinkDirID(p), visited.insert(dirID).inserted else { continue }
                walk(base: p, comps: comps, depth: depth + 1, visited: &visited, into: &results)
            }
        } else if isPattern(first) {
            guard let items = try? fm.contentsOfDirectory(atPath: base) else { return }
            for item in items where fnmatch(first, item, 0) == 0 {
                if results.count >= maxResults { return }
                walk(base: join(item), comps: rest, depth: depth + 1, visited: &visited, into: &results)
            }
        } else {
            let p = join(first)
            if fm.fileExists(atPath: p) {
                walk(base: p, comps: rest, depth: depth + 1, visited: &visited, into: &results)
            }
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
