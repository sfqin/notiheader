import Foundation
import Darwin

/// Inspects the current process tree (used by `nh` to remember which terminal / app launched an agent).
public enum ProcessTree {
    public static func info(pid: Int32) -> ProcInfo? {
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0, size > 0 else { return nil }
        let ppid = kp.kp_eproc.e_ppid
        let name = withUnsafePointer(to: kp.kp_proc.p_comm) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) + 1) { String(cString: $0) }
        }
        return ProcInfo(pid: pid, ppid: ppid, name: name, path: path(pid: pid))
    }

    public static func path(pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : nil
    }

    /// Controlling tty of a process, e.g. "/dev/ttys003".
    public static func tty(pid: Int32) -> String? {
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0 else { return nil }
        let dev = kp.kp_eproc.e_tdev
        if dev == -1 || dev == 0 { return nil }
        guard let name = devname(dev, S_IFCHR) else { return nil }
        let s = String(cString: name)
        if s.isEmpty || s == "??" { return nil }
        return "/dev/" + s
    }

    /// Ancestry chain starting at `pid` (nearest first), stopping at launchd.
    public static func ancestry(from pid: Int32 = getpid(), maxDepth: Int = 24) -> [ProcInfo] {
        var out: [ProcInfo] = []
        var current = pid
        for _ in 0..<maxDepth {
            guard current > 1, let p = info(pid: current) else { break }
            out.append(p)
            if p.ppid == current { break }
            current = p.ppid
        }
        return out
    }

    public static let orcaBundleID = "com.stablyai.orca"

    public static func isOrcaHost(_ ctx: LaunchContext) -> Bool {
        ctx.bundleID == orcaBundleID
            || ctx.hostAppPaths.contains(where: { ($0 as NSString).lastPathComponent == "Orca.app" })
    }

    /// Orca exports the remote-selection variables as empty strings for local sessions.
    private static func isLocalOrca(_ env: [String: String]) -> Bool {
        env["SSH_CONNECTION"] == nil && env["SSH_TTY"] == nil
            && (env["ORCA_PAIRING_CODE"] ?? "").isEmpty
            && ["", "local"].contains(env["ORCA_ENVIRONMENT"] ?? "")
    }

    /// Only accept the documented, local runtime-issued terminal ID form.
    public static func orcaTerminalHandle(in env: [String: String]) -> String? {
        guard isLocalOrca(env),
              let handle = env["ORCA_TERMINAL_HANDLE"], handle.hasPrefix("term_"),
              handle.utf8.count == 41, UUID(uuidString: String(handle.dropFirst(5))) != nil else { return nil }
        return handle
    }

    /// The Orca chat that owns this process, when it runs on this machine's own Orca.
    public static func orcaSessionID(in env: [String: String]) -> String? {
        guard isLocalOrca(env), let id = env["ORCA_AGENT_SESSION_ID"],
              id.utf8.count == 36, let uuid = UUID(uuidString: id) else { return nil }
        return uuid.uuidString.lowercased()
    }

    /// Captures the launch context of the current process.
    public static func captureContext(cwd: String? = nil) -> LaunchContext {
        let env = ProcessInfo.processInfo.environment
        var ctx = LaunchContext()
        ctx.cwd = cwd ?? FileManager.default.currentDirectoryPath
        ctx.termProgram = env["TERM_PROGRAM"]
        ctx.bundleID = env["__CFBundleIdentifier"]
        ctx.itermSessionID = env["ITERM_SESSION_ID"]
        ctx.termSessionID = env["TERM_SESSION_ID"]
        ctx.tmuxPane = env["TMUX_PANE"]
        if env["SSH_CONNECTION"] != nil || env["SSH_TTY"] != nil { ctx.remoteOrigin = true }
        ctx.ancestry = ancestry()
        ctx.orcaSessionID = orcaSessionID(in: env)
        // First ancestor with a controlling terminal.
        if isatty(STDIN_FILENO) != 0, let t = ttyname(STDIN_FILENO) {
            ctx.tty = String(cString: t)
        } else {
            for p in ctx.ancestry {
                if let t = tty(pid: p.pid) { ctx.tty = t; break }
            }
        }
        return ctx
    }
}
