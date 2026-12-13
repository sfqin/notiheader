import Foundation

public enum Paths {
    public static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    public static var appSupport: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NotiHeader", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    public static var database: URL { appSupport.appendingPathComponent("usage.sqlite") }
    public static var config: URL { appSupport.appendingPathComponent("config.json") }
    public static var portFile: URL { appSupport.appendingPathComponent("port") }
    public static var tokenFile: URL { appSupport.appendingPathComponent("token") }
    public static var collectLockFile: URL { appSupport.appendingPathComponent("collect.lock") }
    public static var logFile: URL { appSupport.appendingPathComponent("notiheader.log") }

    /// User-defined agent plugins (JSON). Drop a *.json file here to add / override an agent.
    public static var agentsDir: URL {
        let url = appSupport.appendingPathComponent("agents", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Stable location of the `nh` helper used by hooks (copied from the app bundle on launch).
    public static var helperBinary: URL {
        let dir = appSupport.appendingPathComponent("bin", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("nh")
    }

    public static func expand(_ path: String) -> String {
        if path == "~" { return home.path }
        if path.hasPrefix("~/") { return home.path + String(path.dropFirst(1)) }
        return path
    }

    public static let defaultPort: UInt16 = 47321

    public static func currentPort() -> UInt16 {
        if let s = try? String(contentsOf: portFile, encoding: .utf8),
           let p = UInt16(s.trimmingCharacters(in: .whitespacesAndNewlines)) { return p }
        return defaultPort
    }
}

public enum Log {
    private static let queue = DispatchQueue(label: "notiheader.log")
    nonisolated(unsafe) private static let formatter = ISO8601DateFormatter()
    private static let formatterLock = NSLock()
    /// Rotate `notiheader.log` -> `notiheader.log.1` once it exceeds this size.
    public static let maxBytes: UInt64 = 2 * 1024 * 1024
    /// When true (set by short-lived CLI processes), writes happen synchronously so `exit()` never drops lines.
    nonisolated(unsafe) public static var synchronous = false

    public static func info(_ msg: String) {
        formatterLock.lock()
        let stamp = formatter.string(from: Date())
        formatterLock.unlock()
        let line = "[\(stamp)] \(msg)\n"
        let write = {
            let url = Paths.logFile
            let fm = FileManager.default
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
               size.uint64Value > maxBytes {
                let rotated = url.appendingPathExtension("1")
                try? fm.removeItem(at: rotated)
                try? fm.moveItem(at: url, to: rotated)
            }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
        if synchronous { queue.sync(execute: write) } else { queue.async(execute: write) }
        #if DEBUG
        FileHandle.standardError.write(Data(line.utf8))
        #endif
    }
}
