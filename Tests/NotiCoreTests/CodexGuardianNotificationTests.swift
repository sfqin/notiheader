import Foundation
import Testing
@testable import NotiCore

struct CodexGuardianNotificationTests {
    private let assessment = #"{"risk_level":"low","user_authorization":"high","outcome":"allow","rationale":"synthetic"}"#
    private let guardian = #"{"type":"session_meta","payload":{"source":{"subagent":{"other":"guardian"}}}}"#
    private let spawned = #"{"type":"session_meta","payload":{"source":{"subagent":{"thread_spawn":{"parent_thread_id":"a0","depth":1}}}}}"#
    private let ordinary = #"{"type":"session_meta","payload":{"source":{"subagent":{"other":"ordinary"}}}}"#
    private let start = #"{"type":"event_msg","payload":{"type":"task_started"}}"#

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func event(_ type: String, _ message: String) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: ["type":"event_msg","payload":["type":type,"last_agent_message":message]])
        return try #require(String(data: data, encoding: .utf8))
    }

    private func append(_ lines: [String], to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
    }

    @Test("Codex guardian rollout does not emit working or assessment events, before or after seeding")
    func watcherSkipsGuardianButKeepsIdenticalOrdinaryReply() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let internalLog = dir.appendingPathComponent("rollout-2026-12-18T01-13-38-a0.jsonl")
        let userLog = dir.appendingPathComponent("rollout-2026-12-18T01-13-38-b0.jsonl")
        let done = try event("task_complete", assessment)
        try Data((guardian + "\n" + done + "\n").utf8).write(to: internalLog)
        try Data((ordinary + "\n").utf8).write(to: userLog)
        var spec = try #require(AgentRegistry.shared.spec("codex"))
        spec.watch?.glob = [internalLog.path,userLog.path]
        try JSONEncoder().encode(spec).write(to: dir.appendingPathComponent("codex.json"))
        let registry = AgentRegistry(userDir: dir)
        let watcher = LogWatcher()
        watcher.seed(registry: registry)
        #expect(watcher.poll(registry: registry).isEmpty)
        try append([start], to: internalLog)
        try append([start], to: userLog)
        let starts = watcher.poll(registry: registry)
        #expect(starts.map(\.sessionID) == ["b0"])
        #expect(starts.map(\.kind) == [.working])
        try append([done], to: internalLog)
        try append([done], to: userLog)
        let finishes = watcher.poll(registry: registry)
        #expect(finishes.map(\.sessionID) == ["b0"])
        #expect(finishes.map(\.message) == [assessment])
        let restarted = LogWatcher()
        restarted.seed(registry: registry)
        #expect(restarted.poll(registry: registry).isEmpty)
        try append([start,done], to: internalLog)
        try append([try event("task_complete", "已完成用户任务。")], to: userLog)
        #expect(restarted.poll(registry: registry).map(\.message) == ["已完成用户任务。"])
    }

    @Test("Codex reports only the parent when three spawned threads inherit its earlier completion")
    func watcherSkipsSpawnedThreadsAndInheritedHistory() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let parent = dir.appendingPathComponent("rollout-2026-12-25T19-05-54-a0.jsonl")
        let children = (1...3).map { dir.appendingPathComponent("rollout-2026-12-25T19-10-33-b\($0).jsonl") }
        let header = #"{"type":"session_meta","payload":{"source":"vscode","id":"a0"}}"#
        let previous = try event("task_complete", "上一轮回复")
        try Data("\(header)\n\(previous)\n".utf8).write(to: parent)
        var spec = try #require(AgentRegistry.shared.spec("codex"))
        spec.watch?.glob = [dir.appendingPathComponent("rollout-*.jsonl").path]
        try JSONEncoder().encode(spec).write(to: dir.appendingPathComponent("codex.json"))
        let registry = AgentRegistry(userDir: dir)
        let watcher = LogWatcher(excludingAgentIDs: Set(registry.all.map(\.id)).subtracting(["codex"]))
        watcher.seed(registry: registry)

        try append([start], to: parent)
        let abort = #"{"type":"event_msg","payload":{"type":"turn_aborted"}}"#
        for child in children {
            try Data("\(spawned)\n\(header)\n\(previous)\n\(start)\n\(abort)\n\(start)\n".utf8).write(to: child)
        }
        let starts = watcher.poll(registry: registry)
        #expect(starts.map(\.sessionID) == ["a0"])
        #expect(starts.map(\.kind) == [.working])

        for child in children {
            try append([try event("task_complete", "子任务完成")], to: child)
        }
        #expect(watcher.poll(registry: registry).isEmpty)
        try append([try event("task_complete", "主任务完成")], to: parent)
        let finishes = watcher.poll(registry: registry)
        #expect(finishes.map(\.sessionID) == ["a0"])
        #expect(finishes.map(\.message) == ["主任务完成"])
    }

    @Test("Codex hooks silence spawned threads but retain approvals, errors and user-created forks")
    func hookSkipsSpawnedThreadLifecycle() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("rollout-2026-12-25T19-10-33-b1.jsonl")
        try Data((spawned + "\n").utf8).write(to: log)
        let payload = JSONValue.object(["transcript_path": .string(log.path)])
        func note(_ event: String, kind: EventKind? = nil) -> NotchNotification? {
            EventProcessor.process(HookEnvelope(agent: "codex", event: event, kind: kind,
                                               payload: payload, context: LaunchContext()))
        }
        #expect(note("UserPromptSubmit") == nil)
        #expect(note("Stop") == nil)
        #expect(note("Interrupt") == nil)
        #expect(note("PermissionRequest")?.kind == .attention)
        #expect(note("error", kind: .error)?.kind == .error)

        let fork = #"{"type":"session_meta","payload":{"source":"vscode","forked_from_id":"a0"}}"#
        try Data((fork + "\n").utf8).write(to: log)
        #expect(note("UserPromptSubmit")?.kind == .working)
        #expect(note("Stop")?.kind == .completed)
    }

    @Test("Codex hook checks exact guardian provenance, retaining approvals, errors, JSON and other agents")
    func hookRetainsApprovalsErrorsAndUserJSON() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let t = dir.appendingPathComponent("rollout-2026-12-18T01-13-38-a0.jsonl")
        try Data((guardian + "\n").utf8).write(to: t)
        let payload = JSONValue.object(["transcript_path":.string(t.path)])
        func note(agent: String = "codex", event: String, kind: EventKind? = nil, message: String, payload: JSONValue? = nil) -> NotchNotification? {
            EventProcessor.process(HookEnvelope(agent: agent,event:event,kind:kind,message:message,payload:payload,context:LaunchContext()))
        }
        #expect(note(event:"Stop",message:assessment,payload:payload) == nil)
        #expect(note(event:"UserPromptSubmit",message:"internal",payload:payload) == nil)
        #expect(note(event:"PermissionRequest",message:"请审批",payload:payload)?.summary == "请审批")
        let withoutMessage = JSONValue.object([
            "transcript_path": .string(t.path), "last_assistant_message": .string(assessment)
        ])
        #expect(note(event:"PermissionRequest",message:"",payload:withoutMessage)?.summary == "需要你的操作")
        #expect(note(event:"error",kind:.error,message:"正常失败",payload:payload)?.kind == .error)
        #expect(note(event:"Stop",message:assessment)?.summary == assessment)
        #expect(note(event:"Stop",message:"这里引用 risk_level 和 user_authorization。")?.summary.contains("risk_level") == true)
        #expect(note(event:"Stop",message:"示例：\n```json\n" + assessment + "\n```")?.summary.hasPrefix("示例：") == true)
        #expect(note(event:"UserPromptSubmit",message:"用户工作")?.kind == .working)
        #expect(note(event:"Stop",message:"普通完成")?.kind == .completed)
        #expect(note(agent:"claude-code",event:"Stop",message:assessment,payload:payload)?.summary == assessment)
    }
}
