import Foundation
import Darwin
import NotiCore

// MARK: - Entry point

Log.synchronous = true
let rawArgs = Array(CommandLine.arguments.dropFirst())
guard let subcmd = rawArgs.first else {
    printHelp()
    exit(0)
}
let subArgs = Array(rawArgs.dropFirst())

switch subcmd {
case "hook":      runHook(subArgs)
case "doubao-stop": runDoubaoStop()
case "run":       runWrapper(subArgs)
case "notify":    runNotify(subArgs)
case "usage":     runUsage(subArgs)
case "collect":   runCollect(subArgs)
case "stats":     runStats(subArgs)
case "install":   runInstall(subArgs)
case "uninstall": runUninstall(subArgs)
case "report":    runReport(subArgs)
case "health":    exit(LocalClient.health() ? 0 : 1)
case "help", "--help", "-h":
    printHelp()
default:
    fputs("未知命令: \(subcmd)\n\n", stderr)
    printHelp()
    exit(1)
}

// MARK: - Arg parsing helper

struct ParsedArgs {
    var flags: Set<String> = []
    var options: [String: String] = [:]
    var positional: [String] = []
    var trailing: [String] = [] // everything after `--`

    static func parse(_ args: [String], valueFlags: Set<String>) -> ParsedArgs {
        var out = ParsedArgs()
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "--" {
                out.trailing = Array(args[(i + 1)...])
                break
            }
            if a.hasPrefix("--") || (a.hasPrefix("-") && a.count == 2) {
                if let eq = a.firstIndex(of: "=") {
                    let k = String(a[..<eq])
                    let v = String(a[a.index(after: eq)...])
                    out.options[k] = v
                } else if valueFlags.contains(a), i + 1 < args.count {
                    out.options[a] = args[i + 1]
                    i += 1
                } else {
                    out.flags.insert(a)
                }
            } else {
                out.positional.append(a)
            }
            i += 1
        }
        return out
    }
}

// MARK: - Subcommands

/// `nh hook --agent <id> [--event <name>] [--cwd <path>]`
/// Always exits 0 and finishes quickly so it never blocks an AI agent.
func runHook(_ args: [String]) {
    let parsed = ParsedArgs.parse(args, valueFlags: ["--agent", "--event", "--cwd"])
    let agent = parsed.options["--agent"] ?? parsed.positional.first ?? "shell"
    let event = parsed.options["--event"] ?? ""
    let spec = AgentRegistry.shared.spec(agent)

    // Read stdin if piped (non-TTY), with a strict 0.8s budget.
    let stdinData = readStdinWithTimeout(seconds: 0.8)
    let payload: JSONValue? = stdinData.isEmpty ? nil : JSONValue.parse(stdinData)

    let context = ProcessTree.captureContext(cwd: parsed.options["--cwd"])
    let envelope = HookEnvelope(
        agent: agent,
        event: event,
        payload: payload,
        context: context
    )
    _ = LocalClient.post(path: "/v1/event", body: envelope)

    if let out = spec?.hook?.stdout, !out.isEmpty {
        print(out)
    }
    exit(0)
}

/// Consumes only the tiny allowlisted metadata projected by the private Stop plug-in.
func runDoubaoStop() {
    let data = readStdinWithTimeout(seconds:0.6)
    guard data.count <= 1024, let json = JSONValue.parse(data),
          json.string(at:"hook_event_name") == "Stop",
          var envelope = DoubaoNativeStop.make(session:json.string(at:"session_id"),turn:json.string(at:"turn_id")) else { exit(1) }
    guard DoubaoStopOrigin.hasDesktopAncestor(getpid()) else { Log.info("DoubaoOfficialStop helper rejected: no verified desktop ancestor"); exit(1) }
    envelope.payload = .object(["turn_id":.string(json.string(at:"turn_id")!),"helper_pid":.string(String(getpid()))])
    exit(LocalClient.post(path:"/v1/event",body:envelope,timeout:2.0,retries:0) ? 0 : 1)
}

/// `nh run [--agent <id>] [--title <title>] -- <cmd> [args...]`
func runWrapper(_ args: [String]) {
    let parsed = ParsedArgs.parse(args, valueFlags: ["--agent", "--title"])
    let cmdLine = parsed.trailing.isEmpty ? parsed.positional : parsed.trailing
    guard let executable = cmdLine.first else {
        fputs("用法: nh run [--agent <id>] -- <命令> [参数...]\n", stderr)
        exit(2)
    }
    let cmdArgs = Array(cmdLine.dropFirst())
    let detected = parsed.options["--agent"] ?? AgentRegistry.shared.agent(forCommand: executable)?.id ?? "shell"

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [executable] + cmdArgs
    process.standardInput = FileHandle.standardInput
    process.standardOutput = FileHandle.standardOutput
    process.standardError = FileHandle.standardError

    // Forward Ctrl+C / SIGTERM to child process and mark as cancelled.
    final class InterruptFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func mark() { lock.lock(); value = true; lock.unlock() }
        func isSet() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
    }
    let interruptFlag = InterruptFlag()

    let baseName = (executable as NSString).lastPathComponent
    let runSessionID = "run:\(getpid())"
    let startEnv = HookEnvelope(
        agent: detected,
        event: "run_start",
        kind: .working,
        title: parsed.options["--title"],
        message: "\(baseName) 运行中...",
        sessionID: runSessionID,
        context: ProcessTree.captureContext()
    )
    _ = LocalClient.post(path: "/v1/event", body: startEnv, timeout: 0.5)

    let started = Date()
    do {
        // Launch child BEFORE ignoring SIGINT/SIGTERM in the parent so the child does NOT inherit SIG_IGN.
        try process.run()
    } catch {
        let cancelEnv = HookEnvelope(
            agent: detected,
            event: "run_cancelled",
            kind: .cancelled,
            title: parsed.options["--title"],
            message: "",
            sessionID: runSessionID,
            context: ProcessTree.captureContext()
        )
        _ = LocalClient.post(path: "/v1/event", body: cancelEnv, timeout: 0.5)
        fputs("无法启动命令 \(executable): \(error.localizedDescription)\n", stderr)
        exit(127)
    }

    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    let sigIntSrc = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    sigIntSrc.setEventHandler {
        interruptFlag.mark()
        if process.isRunning { kill(process.processIdentifier, SIGINT) }
    }
    sigIntSrc.resume()
    let sigTermSrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
    sigTermSrc.setEventHandler {
        interruptFlag.mark()
        if process.isRunning { kill(process.processIdentifier, SIGTERM) }
    }
    sigTermSrc.resume()

    process.waitUntilExit()
    sigIntSrc.cancel()
    sigTermSrc.cancel()

    let elapsed = Date().timeIntervalSince(started)
    let status = process.terminationStatus
    let cancelled = interruptFlag.isSet()
        || process.terminationReason == .uncaughtSignal
        || status == 130
        || status == 143

    if cancelled {
        let cancelEnv = HookEnvelope(
            agent: detected,
            event: "run_cancelled",
            kind: .cancelled,
            title: parsed.options["--title"],
            message: "",
            sessionID: runSessionID,
            context: ProcessTree.captureContext()
        )
        _ = LocalClient.post(path: "/v1/event", body: cancelEnv, timeout: 0.8)
        exit(status == 0 ? 130 : status)
    }

    let durationText = formatDuration(elapsed)
    let msg = status == 0
        ? "\(baseName) 已完成（耗时 \(durationText)）"
        : "\(baseName) 退出码 \(status)（耗时 \(durationText)）"

    let env = HookEnvelope(
        agent: detected,
        event: "run_exit",
        kind: status == 0 ? .completed : .error,
        title: parsed.options["--title"],
        message: msg,
        sessionID: runSessionID,
        context: ProcessTree.captureContext()
    )
    _ = LocalClient.post(path: "/v1/event", body: env, timeout: 1.0)
    exit(status)
}

/// `nh notify [--agent <id>] [--kind completed|attention|error|info] [--title <t>] [--project <p>] --message <msg>`
func runNotify(_ args: [String]) {
    let parsed = ParsedArgs.parse(args, valueFlags: ["--agent", "--kind", "--title", "--project", "--message", "-m"])
    let agent = parsed.options["--agent"] ?? "shell"
    let kind = parsed.options["--kind"].flatMap(EventKind.init(rawValue:)) ?? .completed
    let msg = parsed.options["--message"] ?? parsed.options["-m"] ?? parsed.positional.joined(separator: " ")
    guard !msg.isEmpty else {
        fputs("用法: nh notify [--agent <id>] [--kind completed|attention|error|info] --message <内容>\n", stderr)
        exit(2)
    }
    var ctx = ProcessTree.captureContext(cwd: parsed.options["--project"])
    if ProcessTree.isOrcaHost(ctx) {
        ctx.orcaTerminalHandle = ProcessTree.orcaTerminalHandle(in: ProcessInfo.processInfo.environment)
    }
    let env = HookEnvelope(
        agent: agent,
        event: "manual",
        kind: kind,
        title: parsed.options["--title"],
        message: msg,
        sessionID: ctx.orcaTerminalHandle.map { "orca-terminal:" + $0 },
        context: ctx
    )
    if LocalClient.post(path: "/v1/event", body: env, timeout: 1.5) {
        print("已发送提醒 (\(agent)): \(msg)")
        exit(0)
    } else {
        fputs("发送失败：NotiHeader.app 未运行（端口 \(Paths.currentPort()) 无响应）\n", stderr)
        exit(1)
    }
}

/// `nh usage --agent <id> --model <m> [--project <p>] --input <n> --output <n> [--cache-read <n>] [--cache-write <n>] [--reasoning <n>] [--id <id>]`
func runUsage(_ args: [String]) {
    let parsed = ParsedArgs.parse(args, valueFlags: [
        "--agent", "--model", "--project", "--input", "--output", "--cache-read", "--cache-write", "--reasoning", "--id"
    ])
    guard let agent = parsed.options["--agent"], let model = parsed.options["--model"] else {
        fputs("用法: nh usage --agent <id> --model <model> --input <n> --output <n> [--cache-read <n>] [--cache-write <n>] [--project <path>]\n", stderr)
        exit(2)
    }
    let rec = UsageRecord(
        id: parsed.options["--id"] ?? "cli:\(agent):\(UUID().uuidString)",
        agent: agent,
        model: model,
        project: parsed.options["--project"] ?? FileManager.default.currentDirectoryPath,
        timestamp: Date(),
        input: Int64(parsed.options["--input"] ?? "0") ?? 0,
        output: Int64(parsed.options["--output"] ?? "0") ?? 0,
        cacheRead: Int64(parsed.options["--cache-read"] ?? "0") ?? 0,
        cacheWrite: Int64(parsed.options["--cache-write"] ?? "0") ?? 0,
        reasoning: Int64(parsed.options["--reasoning"] ?? "0") ?? 0
    )
    if LocalClient.post(path: "/v1/usage", body: rec, timeout: 1.0) {
        print("已上报用量: \(agent) / \(model) = \(TokenFormat.compact(rec.total)) tokens")
    } else {
        TokenStore.shared.upsert([rec])
        print("已写入本地库: \(agent) / \(model) = \(TokenFormat.compact(rec.total)) tokens")
    }
}

/// `nh collect [--rescan]`
func runCollect(_ args: [String]) {
    let parsed = ParsedArgs.parse(args, valueFlags: [])
    if parsed.flags.contains("--rescan") {
        TokenStore.shared.resetCollectorState()
        print("已重置增量采集游标，开始全量扫描...")
    }
    let added = CollectorEngine.shared.runAll(waitIfBusy: true)
    let total = TokenStore.shared.recordCount()
    print("采集完成：本次写入 \(added) 条记录，库内共 \(total) 条记录。")
}

/// `nh stats [--period day|week|month] [--offset <n>] [--by agent|model|project] [--no-collect] [--json]`
func runStats(_ args: [String]) {
    let parsed = ParsedArgs.parse(args, valueFlags: ["--period", "--offset", "--by"])
    let period = parsed.options["--period"].flatMap(StatsPeriod.init(rawValue:)) ?? .day
    let offset = parsed.options["--offset"].flatMap(Int.init) ?? 0
    let groupBy = parsed.options["--by"].flatMap(GroupBy.init(rawValue:)) ?? .agent

    if !parsed.flags.contains("--no-collect") {
        _ = CollectorEngine.shared.runAll()
    }

    let (start, end) = period.range(offset: offset)
    let totals = TokenStore.shared.totals(from: start, to: end)
    let rows = TokenStore.shared.breakdown(from: start, to: end, by: groupBy)

    if parsed.flags.contains("--json") {
        struct JSONStats: Encodable {
            struct Row: Encodable { let key: String; let totals: TokenTotals }
            let period: String; let label: String; let start: Date; let end: Date
            let groupBy: String; let totals: TokenTotals; let rows: [Row]
        }
        let payload = JSONStats(
            period: period.rawValue, label: period.label(offset: offset), start: start, end: end,
            groupBy: groupBy.rawValue, totals: totals,
            rows: rows.map { .init(key: $0.key, totals: $0.totals) }
        )
        let enc = JSONCoding.encoder; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(payload), let s = String(data: data, encoding: .utf8) {
            print(s)
        }
        return
    }

    print("NotiHeader Token 统计 — \(period.label(offset: offset))  [按\(groupBy.title)]")
    print(String(repeating: "─", count: 76))
    print(String(format: "总计: %@ tokens  (输入 %@ | 输出 %@ | 缓存读 %@ | 缓存写 %@ | 调用 %lld 次)",
                 TokenFormat.compact(totals.total),
                 TokenFormat.compact(totals.input),
                 TokenFormat.compact(totals.output),
                 TokenFormat.compact(totals.cacheRead),
                 TokenFormat.compact(totals.cacheWrite),
                 totals.calls))
    print(String(repeating: "─", count: 76))
    if rows.isEmpty {
        print("该时段暂无数据。")
        return
    }
    print(pad("名称", 32) + pad("总计", 10, right: true) + pad("输入", 10, right: true) + pad("输出", 10, right: true) + pad("缓存读", 10, right: true))
    for r in rows {
        let name: String = {
            if groupBy == .agent { return AgentRegistry.shared.display(r.key).name }
            if groupBy == .project { return r.key.isEmpty ? "(未知项目)" : EventProcessor.shortProjectName(r.key) }
            return r.key
        }()
        print(
            pad(truncate(name, 30), 32)
            + pad(TokenFormat.compact(r.totals.total), 10, right: true)
            + pad(TokenFormat.compact(r.totals.input), 10, right: true)
            + pad(TokenFormat.compact(r.totals.output), 10, right: true)
            + pad(TokenFormat.compact(r.totals.cacheRead), 10, right: true)
        )
    }
}

/// `nh install [agent-id]`
func runInstall(_ args: [String]) {
    if let exe = Bundle.main.executableURL {
        HookInstaller.syncHelperBinary(from: exe)
    }
    let results: [HookInstallResult]
    if let id = args.first {
        if let r = HookInstaller.install(agentID: id, onlyIfDetected: false) {
            results = [r]
        } else {
            fputs("未找到支持自动安装 hook 的工具: \(id)\n", stderr)
            exit(1)
        }
    } else {
        results = HookInstaller.installAllDetected()
    }
    for r in results {
        let icon = r.changed ? "✅" : (r.detected ? "ℹ️" : "⏭️")
        print("\(icon) \(r.agentName) (\(r.agentID)): \(r.message)")
        if r.detected { print("   配置: \(r.configPath)") }
    }
}

/// `nh uninstall [agent-id]`
func runUninstall(_ args: [String]) {
    let results: [HookInstallResult]
    if let id = args.first {
        if let r = HookInstaller.uninstall(agentID: id) {
            results = [r]
        } else {
            fputs("未找到工具: \(id)\n", stderr)
            exit(1)
        }
    } else {
        results = HookInstaller.uninstallAll()
    }
    for r in results {
        let icon = r.changed ? "🗑️" : "ℹ️"
        print("\(icon) \(r.agentName) (\(r.agentID)): \(r.message)")
    }
}

/// `nh report [--all]`
func runReport(_ args: [String]) {
    let parsed = ParsedArgs.parse(args, valueFlags: [])
    let fullHistory = parsed.flags.contains("--all") || parsed.flags.contains("--history")
    let sem = DispatchSemaphore(value: 0)
    Task {
        let res = await UsageReporter.reportNow(fullHistory: fullHistory)
        print(res.ok ? "✅ \(res.message)" : "❌ \(res.message)")
        sem.signal()
    }
    sem.wait()
}

// MARK: - Helpers

func readStdinWithTimeout(seconds: Double) -> Data {
    if isatty(STDIN_FILENO) != 0 { return Data() }
    final class LockedData: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = Data()
        func set(_ d: Data) { lock.lock(); storage = d; lock.unlock() }
        func get() -> Data { lock.lock(); defer { lock.unlock() }; return storage }
    }
    let box = LockedData()
    let sem = DispatchSemaphore(value: 0)
    DispatchQueue.global(qos: .userInitiated).async {
        box.set(FileHandle.standardInput.readDataToEndOfFile())
        sem.signal()
    }
    _ = sem.wait(timeout: .now() + seconds)
    return box.get()
}

func formatDuration(_ seconds: TimeInterval) -> String {
    let s = Int(seconds.rounded())
    if s < 60 { return "\(max(1, s))s" }
    let m = s / 60, rem = s % 60
    return rem == 0 ? "\(m)m" : "\(m)m\(rem)s"
}

func pad(_ s: String, _ width: Int, right: Bool = false) -> String {
    let len = displayWidth(s)
    if len >= width { return s }
    let spaces = String(repeating: " ", count: width - len)
    return right ? spaces + s : s + spaces
}

func displayWidth(_ s: String) -> Int {
    var w = 0
    for scalar in s.unicodeScalars {
        w += (scalar.value >= 0x2E80 && scalar.value <= 0x9FFF) || (scalar.value >= 0xFF00 && scalar.value <= 0xFFEF) ? 2 : 1
    }
    return w
}

func truncate(_ s: String, _ maxLen: Int) -> String {
    guard s.count > maxLen else { return s }
    return String(s.prefix(maxLen - 1)) + "…"
}

func printHelp() {
    print("""
    nh — NotiHeader 命令行助手

    用法:
      nh hook --agent <id> [--event <name>]           由 AI 工具的 hook 调用（读 stdin，永不阻塞）
      nh run [--agent <id>] -- <命令> [参数...]       包装任意 CLI 工具，结束后触发刘海提醒
      nh notify [--agent <id>] --message <内容>       手动触发一条刘海提醒
      nh usage --agent <id> --model <m> --input <n> --output <n>  上报单条 token 消耗
      nh collect [--rescan]                           扫描本地日志并入库 SQLite
      nh stats [--period day|daily|month|all] [--by agent|model|project] [--json]
      nh install [agent-id]                           安装 hooks（不传参数则安装已检测到的工具）
      nh uninstall [agent-id]                         卸载 hooks
      nh report [--all]                               立即上报远端 HTTP（--all 一次性上报全部历史数据）
      nh health                                       检查 NotiHeader.app 是否运行中
    """)
}
