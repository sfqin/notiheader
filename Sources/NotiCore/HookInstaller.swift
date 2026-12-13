import Foundation

public struct HookInstallResult: Sendable, Equatable {
    public var agentID: String
    public var agentName: String
    public var detected: Bool
    public var changed: Bool
    public var configPath: String
    public var message: String

    public init(agentID: String, agentName: String, detected: Bool, changed: Bool, configPath: String, message: String) {
        self.agentID = agentID; self.agentName = agentName; self.detected = detected
        self.changed = changed; self.configPath = configPath; self.message = message
    }
}

/// Non-destructive installer for AI agent hooks.
/// Always backs up existing config files (`.bak-notiheader`) and preserves third-party hooks.
public enum HookInstaller {
    public static let marker = "NotiHeader/bin/nh"

    /// Copies the bundled `nh` executable to `~/Library/Application Support/NotiHeader/bin/nh`
    /// so hooks point to a stable path even if the `.app` moves.
    @discardableResult
    public static func syncHelperBinary(from sourceURL: URL, to destURL: URL = Paths.helperBinary) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sourceURL.path) else { return false }
        if sourceURL.standardizedFileURL == destURL.standardizedFileURL { return true }
        do {
            try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let tmp = destURL.appendingPathExtension("tmp-\(getpid())")
            try? fm.removeItem(at: tmp)
            try fm.copyItem(at: sourceURL, to: tmp)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmp.path)
            if fm.fileExists(atPath: destURL.path) {
                _ = try fm.replaceItemAt(destURL, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: destURL)
            }
            Log.info("Synced nh helper to \(destURL.path)")
            return true
        } catch {
            Log.info("Failed to sync nh helper: \(error)")
            return false
        }
    }

    public static func installAllDetected(
        registry: AgentRegistry = .shared,
        homeDir: URL = Paths.home,
        helperPath: String = Paths.helperBinary.path
    ) -> [HookInstallResult] {
        registry.all.compactMap { spec in
            guard spec.hook?.installer != nil else { return nil }
            return install(spec: spec, onlyIfDetected: true, homeDir: homeDir, helperPath: helperPath)
        }
    }

    public static func install(
        agentID: String,
        onlyIfDetected: Bool = false,
        registry: AgentRegistry = .shared,
        homeDir: URL = Paths.home,
        helperPath: String = Paths.helperBinary.path
    ) -> HookInstallResult? {
        guard let spec = registry.spec(agentID), spec.hook?.installer != nil else { return nil }
        return install(spec: spec, onlyIfDetected: onlyIfDetected, homeDir: homeDir, helperPath: helperPath)
    }

    public static func uninstallAll(
        registry: AgentRegistry = .shared,
        homeDir: URL = Paths.home
    ) -> [HookInstallResult] {
        registry.all.compactMap { spec in
            guard spec.hook?.installer != nil else { return nil }
            return uninstall(spec: spec, homeDir: homeDir)
        }
    }

    public static func uninstall(
        agentID: String,
        registry: AgentRegistry = .shared,
        homeDir: URL = Paths.home
    ) -> HookInstallResult? {
        guard let spec = registry.spec(agentID), spec.hook?.installer != nil else { return nil }
        return uninstall(spec: spec, homeDir: homeDir)
    }

    public static func isInstalled(spec: AgentSpec, homeDir: URL = Paths.home) -> Bool {
        guard let hook = spec.hook, let kind = hook.installer else { return false }
        let file = configURL(for: kind, homeDir: homeDir)
        guard let data = try? Data(contentsOf: file),
              let raw = String(data: data, encoding: .utf8) else { return false }
        let text = raw.replacingOccurrences(of: "\\/", with: "/")
        return isOurCommand(text, agentID: spec.id)
    }

    /// Validates that an agent ID or hook event name contains only safe identifier characters
    /// before interpolating it into a shell command string.
    public static func isSafeIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 64 else { return false }
        return value.range(of: #"^[A-Za-z0-9][A-Za-z0-9_.-]*$"#, options: .regularExpression) != nil
    }

    // MARK: - Core dispatch

    private static func install(
        spec: AgentSpec,
        onlyIfDetected: Bool,
        homeDir: URL,
        helperPath: String
    ) -> HookInstallResult {
        guard let hook = spec.hook, let kind = hook.installer else {
            return HookInstallResult(agentID: spec.id, agentName: spec.name, detected: false, changed: false, configPath: "", message: "不支持自动安装")
        }
        let cfgURL = configURL(for: kind, homeDir: homeDir)
        let detected = isDetected(kind: kind, homeDir: homeDir)
        if onlyIfDetected && !detected {
            return HookInstallResult(agentID: spec.id, agentName: spec.name, detected: false, changed: false, configPath: cfgURL.path, message: "未检测到工具，已跳过")
        }

        guard isSafeIdentifier(spec.id) else {
            return HookInstallResult(agentID: spec.id, agentName: spec.name, detected: detected, changed: false, configPath: cfgURL.path,
                                     message: "非法的 agent ID: \(spec.id)")
        }
        let events = hook.events.filter { $0.value != .ignore }.keys.sorted()
        if let badEvent = events.first(where: { !isSafeIdentifier($0) }) {
            return HookInstallResult(agentID: spec.id, agentName: spec.name, detected: detected, changed: false, configPath: cfgURL.path,
                                     message: "非法的 hook 事件名: \(badEvent)")
        }
        let timeout = hook.timeout ?? 10

        do {
            var root = try readJSONObject(at: cfgURL)
            let changed: Bool
            switch kind {
            case "antigravity-hooks":
                changed = upsertAntigravity(&root, agentID: spec.id, events: events, helperPath: helperPath, timeout: timeout)
            case "codex-hooks":
                changed = upsertGroupedHooks(&root, agentID: spec.id, events: events, helperPath: helperPath, timeout: timeout, includeMatcher: false)
            case "claude-settings", "workbuddy-settings", "codebuddy-settings":
                changed = upsertGroupedHooks(&root, agentID: spec.id, events: events, helperPath: helperPath, timeout: timeout, includeMatcher: true)
            default:
                return HookInstallResult(agentID: spec.id, agentName: spec.name, detected: detected, changed: false, configPath: cfgURL.path, message: "未知安装器: \(kind)")
            }
            if changed {
                try backupIfNeeded(cfgURL)
                try writeJSONObject(root, to: cfgURL)
            }
            return HookInstallResult(agentID: spec.id, agentName: spec.name, detected: detected, changed: changed, configPath: cfgURL.path,
                                     message: changed ? "已安装 (\(events.joined(separator: ", ")))" : "已是最新")
        } catch {
            return HookInstallResult(agentID: spec.id, agentName: spec.name, detected: detected, changed: false, configPath: cfgURL.path,
                                     message: "安装失败: \(error.localizedDescription)")
        }
    }

    private static func uninstall(spec: AgentSpec, homeDir: URL) -> HookInstallResult {
        guard let hook = spec.hook, let kind = hook.installer else {
            return HookInstallResult(agentID: spec.id, agentName: spec.name, detected: false, changed: false, configPath: "", message: "不支持自动卸载")
        }
        let cfgURL = configURL(for: kind, homeDir: homeDir)
        let fm = FileManager.default
        guard fm.fileExists(atPath: cfgURL.path) else {
            return HookInstallResult(agentID: spec.id, agentName: spec.name, detected: false, changed: false, configPath: cfgURL.path, message: "配置文件不存在")
        }
        do {
            var root = try readJSONObject(at: cfgURL)
            let changed: Bool
            switch kind {
            case "antigravity-hooks":
                changed = root.removeValue(forKey: "notiheader") != nil
            case "codex-hooks", "claude-settings", "workbuddy-settings", "codebuddy-settings":
                changed = removeGroupedHooks(&root, agentID: spec.id)
            default:
                changed = false
            }
            if changed {
                try backupIfNeeded(cfgURL)
                try writeJSONObject(root, to: cfgURL)
            }
            return HookInstallResult(agentID: spec.id, agentName: spec.name, detected: true, changed: changed, configPath: cfgURL.path,
                                     message: changed ? "已卸载" : "未找到 NotiHeader hook")
        } catch {
            return HookInstallResult(agentID: spec.id, agentName: spec.name, detected: true, changed: false, configPath: cfgURL.path,
                                     message: "卸载失败: \(error.localizedDescription)")
        }
    }

    // MARK: - Format handlers

    private static func commandString(helperPath: String, agentID: String, event: String) -> String {
        let escaped = helperPath.replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\" hook --agent \(agentID) --event \(event)"
    }

    private static func isOurCommand(_ cmd: String, agentID: String) -> Bool {
        guard cmd.contains(marker) else { return false }
        let needle = "--agent \(agentID)"
        var searchStart = cmd.startIndex
        while let r = cmd.range(of: needle, range: searchStart..<cmd.endIndex) {
            if r.upperBound == cmd.endIndex { return true }
            let next = cmd[r.upperBound]
            if next == " " || next == "\"" || next == "'" || next == "\n" || next == "\t" {
                return true
            }
            searchStart = r.upperBound
        }
        return false
    }

    private static func upsertAntigravity(_ root: inout [String: Any], agentID: String, events: [String], helperPath: String, timeout: Int) -> Bool {
        var entry: [String: Any] = [:]
        for ev in events {
            let handler: [String: Any] = [
                "type": "command",
                "command": commandString(helperPath: helperPath, agentID: agentID, event: ev),
                "timeout": timeout,
            ]
            entry[ev] = [handler]
        }
        let before = canonicalJSON(root["notiheader"])
        let after = canonicalJSON(entry)
        if before == after { return false }
        root["notiheader"] = entry
        return true
    }

    private static func upsertGroupedHooks(_ root: inout [String: Any], agentID: String, events: [String], helperPath: String, timeout: Int, includeMatcher: Bool) -> Bool {
        var hooksDict = (root["hooks"] as? [String: Any]) ?? [:]
        let before = canonicalJSON(hooksDict)
        for ev in events {
            var groups = (hooksDict[ev] as? [[String: Any]]) ?? []
            // Strip any existing NotiHeader entries for this agent so updates are idempotent.
            groups = stripOurHandlers(from: groups, agentID: agentID)
            let handler: [String: Any] = [
                "type": "command",
                "command": commandString(helperPath: helperPath, agentID: agentID, event: ev),
                "timeout": timeout,
            ]
            var wrapper: [String: Any] = ["hooks": [handler]]
            if includeMatcher { wrapper["matcher"] = "" }
            groups.append(wrapper)
            hooksDict[ev] = groups
        }
        let after = canonicalJSON(hooksDict)
        if before == after { return false }
        root["hooks"] = hooksDict
        return true
    }

    private static func removeGroupedHooks(_ root: inout [String: Any], agentID: String) -> Bool {
        guard var hooksDict = root["hooks"] as? [String: Any] else { return false }
        let before = canonicalJSON(hooksDict)
        for key in Array(hooksDict.keys) {
            guard let groups = hooksDict[key] as? [[String: Any]] else { continue }
            let filtered = stripOurHandlers(from: groups, agentID: agentID)
            if filtered.isEmpty { hooksDict.removeValue(forKey: key) }
            else { hooksDict[key] = filtered }
        }
        let after = canonicalJSON(hooksDict)
        if before == after { return false }
        root["hooks"] = hooksDict
        return true
    }

    private static func stripOurHandlers(from groups: [[String: Any]], agentID: String) -> [[String: Any]] {
        var out: [[String: Any]] = []
        for var g in groups {
            if let inner = g["hooks"] as? [[String: Any]] {
                let kept = inner.filter { h in
                    guard let cmd = h["command"] as? String else { return true }
                    return !isOurCommand(cmd, agentID: agentID)
                }
                if !kept.isEmpty {
                    g["hooks"] = kept
                    out.append(g)
                }
            } else if let cmd = g["command"] as? String, isOurCommand(cmd, agentID: agentID) {
                continue
            } else {
                out.append(g)
            }
        }
        return out
    }

    // MARK: - Paths & IO

    static func configURL(for kind: String, homeDir: URL) -> URL {
        switch kind {
        case "antigravity-hooks": return homeDir.appendingPathComponent(".gemini/config/hooks.json")
        case "codex-hooks":       return homeDir.appendingPathComponent(".codex/hooks.json")
        case "claude-settings":    return homeDir.appendingPathComponent(".claude/settings.json")
        case "workbuddy-settings": return homeDir.appendingPathComponent(".workbuddy/settings.json")
        case "codebuddy-settings": return homeDir.appendingPathComponent(".codebuddy/settings.json")
        default:                  return homeDir.appendingPathComponent(".notiheader-\(kind).json")
        }
    }

    static func isDetected(kind: String, homeDir: URL) -> Bool {
        let fm = FileManager.default
        switch kind {
        case "antigravity-hooks":
            return fm.fileExists(atPath: homeDir.appendingPathComponent(".gemini/antigravity").path)
                || fm.fileExists(atPath: homeDir.appendingPathComponent(".gemini/antigravity-cli").path)
                || fm.fileExists(atPath: homeDir.appendingPathComponent(".gemini/antigravity-ide").path)
                || fm.fileExists(atPath: homeDir.appendingPathComponent(".gemini/config/hooks.json").path)
        case "codex-hooks":
            return fm.fileExists(atPath: homeDir.appendingPathComponent(".codex").path)
        case "claude-settings":
            return fm.fileExists(atPath: homeDir.appendingPathComponent(".claude").path)
        case "workbuddy-settings":
            return fm.fileExists(atPath: homeDir.appendingPathComponent(".workbuddy").path)
        case "codebuddy-settings":
            return fm.fileExists(atPath: homeDir.appendingPathComponent(".codebuddy").path)
        default:
            return false
        }
    }

    private static func readJSONObject(at url: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        if data.isEmpty { return [:] }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "NotiHeader.HookInstaller", code: 1, userInfo: [NSLocalizedDescriptionKey: "配置文件根节点不是 JSON 对象"])
        }
        return obj
    }

    private static func writeJSONObject(_ obj: [String: Any], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        var out = data
        out.append(0x0A)
        try out.write(to: url, options: .atomic)
    }

    private static func backupIfNeeded(_ url: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        let backup = URL(fileURLWithPath: url.path + ".bak-notiheader")
        if !fm.fileExists(atPath: backup.path) {
            try fm.copyItem(at: url, to: backup)
        }
    }

    private static func canonicalJSON(_ any: Any?) -> String {
        guard let any, JSONSerialization.isValidJSONObject(any),
              let data = try? JSONSerialization.data(withJSONObject: any, options: [.sortedKeys]),
              let s = String(data: data, encoding: .utf8) else { return "" }
        return s
    }
}
