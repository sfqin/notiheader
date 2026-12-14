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
            if kind == "opencode-plugin" {
                let desired = opencodePluginSource(agentID: spec.id, helperPath: helperPath)
                let existing = try? String(contentsOf: cfgURL, encoding: .utf8)
                let changed = (existing != desired)
                if changed {
                    try FileManager.default.createDirectory(at: cfgURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try desired.write(to: cfgURL, atomically: true, encoding: .utf8)
                }
                return HookInstallResult(agentID: spec.id, agentName: spec.name, detected: detected, changed: changed, configPath: cfgURL.path,
                                         message: changed ? "已安装 OpenCode 插件" : "已是最新")
            }
            var root = try readJSONObject(at: cfgURL)
            let changed: Bool
            switch kind {
            case "antigravity-hooks":
                changed = upsertAntigravity(&root, agentID: spec.id, events: events, helperPath: helperPath, timeout: timeout)
            case "codex-hooks":
                changed = try upsertGroupedHooks(&root, agentID: spec.id, events: events, helperPath: helperPath, timeout: timeout, includeMatcher: false)
            case "claude-settings", "workbuddy-settings", "codebuddy-settings":
                changed = try upsertGroupedHooks(&root, agentID: spec.id, events: events, helperPath: helperPath, timeout: timeout, includeMatcher: true)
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
            if kind == "opencode-plugin" {
                let raw = (try? String(contentsOf: cfgURL, encoding: .utf8)) ?? ""
                guard isOurCommand(raw, agentID: spec.id) else {
                    return HookInstallResult(agentID: spec.id, agentName: spec.name, detected: true, changed: false, configPath: cfgURL.path, message: "未找到 NotiHeader 插件")
                }
                try fm.removeItem(at: cfgURL)
                return HookInstallResult(agentID: spec.id, agentName: spec.name, detected: true, changed: true, configPath: cfgURL.path, message: "已卸载")
            }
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

    private static func upsertGroupedHooks(_ root: inout [String: Any], agentID: String, events: [String], helperPath: String, timeout: Int, includeMatcher: Bool) throws -> Bool {
        var hooksDict: [String: Any]
        if let existing = root["hooks"] {
            guard let dict = existing as? [String: Any] else {
                throw NSError(domain: "NotiHeader.HookInstaller", code: 2, userInfo: [NSLocalizedDescriptionKey: "配置文件中 hooks 字段格式异常，已中止写入以保护原有配置"])
            }
            hooksDict = dict
        } else {
            hooksDict = [:]
        }
        let before = canonicalJSON(hooksDict)
        for ev in events {
            var groups: [[String: Any]]
            if let existingEv = hooksDict[ev] {
                guard let arr = existingEv as? [[String: Any]] else {
                    throw NSError(domain: "NotiHeader.HookInstaller", code: 3, userInfo: [NSLocalizedDescriptionKey: "配置文件中 hooks.\(ev) 格式异常，已中止写入以保护原有配置"])
                }
                groups = arr
            } else {
                groups = []
            }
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
        case "opencode-plugin":    return homeDir.appendingPathComponent(".config/opencode/plugins/notiheader.js")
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
        case "opencode-plugin":
            return fm.fileExists(atPath: homeDir.appendingPathComponent(".config/opencode").path)
                || fm.fileExists(atPath: homeDir.appendingPathComponent(".local/share/opencode").path)
                || fm.fileExists(atPath: homeDir.appendingPathComponent(".opencode").path)
        default:
            return false
        }
    }

    private static func opencodePluginSource(agentID: String, helperPath: String) -> String {
        let escapedHelper = helperPath
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return """
        // Managed by NotiHeader: \(marker) --agent \(agentID)
        // Reports OpenCode session lifecycle events to NotiHeader (works standalone and inside Orca).
        import { spawn } from "node:child_process";

        const HELPER = "\(escapedHelper)";
        const AGENT_ID = "\(agentID)";

        function sendHook(eventName, payload) {
          try {
            const child = spawn(HELPER, ["hook", "--agent", AGENT_ID, "--event", eventName], {
              stdio: ["pipe", "ignore", "ignore"],
              detached: true,
            });
            child.on("error", () => {});
            if (child.stdin) {
              child.stdin.on("error", () => {});
              child.stdin.end(JSON.stringify({ hook_event_name: eventName, ...payload }));
            }
            if (child.unref) child.unref();
          } catch {}
        }

        const NotiHeaderPlugin = async (ctx) => {
          const defaultCwd = ctx?.directory || process.cwd();
          const childSessions = new Set();
          const sessions = new Map();
          const messages = new Map();

          function getSession(id) {
            if (!id) return null;
            let st = sessions.get(id);
            if (!st) {
              if (sessions.size >= 64) sessions.delete(sessions.keys().next().value);
              st = { cwd: defaultCwd, model: "", lastUser: "", lastAssistant: "", isBusy: false };
              sessions.set(id, st);
            }
            return st;
          }

          return {
            event: async ({ event }) => {
              if (!event || typeof event.type !== "string") return;
              const props = event.properties || {};

              if (event.type === "session.created" || event.type === "session.updated") {
                const info = props.info;
                if (info?.id) {
                  if (info.parentID) childSessions.add(info.id);
                  const st = getSession(info.id);
                  if (st && info.directory) st.cwd = info.directory;
                }
                return;
              }

              if (event.type === "message.updated") {
                const info = props.info;
                if (info?.id && info?.sessionID) {
                  if (messages.size >= 256) messages.delete(messages.keys().next().value);
                  messages.set(info.id, { role: info.role || "", sessionID: info.sessionID });
                  const st = getSession(info.sessionID);
                  if (st) {
                    if (info.path?.cwd) st.cwd = info.path.cwd;
                    const model = info.modelID || info.model?.modelID || "";
                    if (model) st.model = model;
                  }
                }
                return;
              }

              if (event.type === "message.part.updated") {
                const part = props.part;
                if (part?.type === "text" && typeof part.text === "string" && part.text.trim()) {
                  const meta = messages.get(part.messageID);
                  const sid = part.sessionID || meta?.sessionID;
                  const st = getSession(sid);
                  if (st) {
                    const text = part.text.trim().slice(-400);
                    if (meta?.role === "user") st.lastUser = text;
                    else if (meta?.role === "assistant") st.lastAssistant = text;
                  }
                }
                return;
              }

              const sid = props.sessionID || props.info?.id || "";
              if (!sid || childSessions.has(sid)) return;
              const st = getSession(sid);
              if (!st) return;

              if (event.type === "session.status") {
                const statusType = props.status?.type || event.status?.type;
                if (statusType === "busy" && !st.isBusy) {
                  st.isBusy = true;
                  st.lastAssistant = "";
                  sendHook("SessionBusy", {
                    session_id: sid,
                    cwd: st.cwd,
                    model: st.model || undefined,
                    prompt: st.lastUser || "",
                  });
                } else if (statusType === "idle" && st.isBusy) {
                  st.isBusy = false;
                  sendHook("SessionIdle", {
                    session_id: sid,
                    cwd: st.cwd,
                    model: st.model || undefined,
                    last_assistant_message: st.lastAssistant || "",
                  });
                }
                return;
              }

              if (event.type === "session.idle") {
                if (st.isBusy) {
                  st.isBusy = false;
                  sendHook("SessionIdle", {
                    session_id: sid,
                    cwd: st.cwd,
                    model: st.model || undefined,
                    last_assistant_message: st.lastAssistant || "",
                  });
                }
                return;
              }

              if (event.type === "session.error") {
                const err = props.error || {};
                const name = String(err.name || "");
                const wasBusy = st.isBusy;
                st.isBusy = false;
                if (name === "MessageAbortedError" || name.toLowerCase().includes("abort")) {
                  sendHook("SessionCancelled", { session_id: sid, cwd: st.cwd });
                } else if (wasBusy) {
                  const msg = err.data?.message || err.message || "执行出错";
                  sendHook("SessionIdle", {
                    session_id: sid,
                    cwd: st.cwd,
                    model: st.model || undefined,
                    last_assistant_message: String(msg),
                  });
                }
                return;
              }

              if (event.type === "permission.asked" || event.type === "permission.v2.asked") {
                const perm = String(props.permission || props.action || "").toLowerCase();
                if (perm === "external_directory") return;
                const msg = props.title || props.permission || props.action || "等待授权确认";
                sendHook("PermissionRequest", {
                  session_id: sid,
                  cwd: st.cwd,
                  model: st.model || undefined,
                  permission: perm || undefined,
                  message: String(msg),
                });
                return;
              }

              if (event.type === "question.asked" || event.type === "question.v2.asked") {
                const msg = props.question || props.questions?.[0]?.question || "等待你的回答";
                sendHook("AskUserQuestion", {
                  session_id: sid,
                  cwd: st.cwd,
                  model: st.model || undefined,
                  message: String(msg),
                });
              }
            },
          };
        };

        export default process.env.ORCA_OPENCODE_PLUGIN_API === "v1"
          ? NotiHeaderPlugin
          : { id: "notiheader", server: NotiHeaderPlugin };
        """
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
        let fm = FileManager.default
        // Follow symlinks (e.g. chezmoi/stow-managed dotfiles) instead of replacing the symlink with a regular file.
        let targetURL = fm.fileExists(atPath: url.path) ? url.resolvingSymlinksInPath() : url
        let existingPerms = (try? fm.attributesOfItem(atPath: targetURL.path)[.posixPermissions]) as? NSNumber

        try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        var out = data
        out.append(0x0A)
        try out.write(to: targetURL, options: .atomic)
        if let perms = existingPerms {
            try? fm.setAttributes([.posixPermissions: perms], ofItemAtPath: targetURL.path)
        }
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
