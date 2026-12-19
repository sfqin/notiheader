import Foundation
import Testing
@testable import NotiCore

/// No real logs are read. An old custom override is deliberately loaded to
/// verify the production watcher excludes it even when a user retains it.
struct DoubaoTrajectoryBoundaryTests {
    @Test("An old Doubao trajectory override cannot start a working cue or create a false completion")
    func retainedLegacyOverrideDoesNotFeedProductionWatcher() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        let agents = tmp.appendingPathComponent("agents", isDirectory: true)
        try fm.createDirectory(at: agents, withIntermediateDirectories: true)
        let doubao = tmp.appendingPathComponent("legacy-doubao.jsonl")
        let other = tmp.appendingPathComponent("other.jsonl")
        for path in [doubao, other] { try Data().write(to: path) }
        for raw in BuiltinAgents.json {
            var spec = try JSONDecoder().decode(AgentSpec.self, from: Data(raw.utf8))
            switch spec.id {
            case DoubaoNativeStop.agentID:
                spec.watch = WatchSpec(glob: [doubao.path], match: ["role":"assistant"],
                                       skipIfPresent: ["tool_calls"], textPath: "content",
                                       startMatch: ["role":"user"], startTextPath: "content")
            case "qwen":
                spec.watch = WatchSpec(glob: [other.path], match: ["role":"assistant"], textPath: "content")
            default:
                spec.watch = nil
            }
            try JSONEncoder().encode(spec).write(to: agents.appendingPathComponent("\(spec.id).json"))
        }
        let registry = AgentRegistry(userDir: agents)
        #expect(registry.spec(DoubaoNativeStop.agentID)?.watch?.glob == [doubao.path])
        let watcher = LogWatcher(excludingAgentIDs: [DoubaoNativeStop.agentID])
        watcher.seed(registry: registry)
        func append(_ line: String, to log: URL) throws {
            let handle = try FileHandle(forWritingTo: log)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((line + "\n").utf8))
        }
        try append(#"{"role":"user","content":"synthetic prompt"}"#, to: doubao)
        #expect(watcher.poll(registry: registry).isEmpty)
        try append(#"{"role":"tool","content":"synthetic error"}"#, to: doubao)
        #expect(watcher.poll(registry: registry).isEmpty)
        try append(#"{"role":"assistant","content":"legacy false completion"}"#, to: doubao)
        #expect(watcher.poll(registry: registry).isEmpty)
        let afterRestart = LogWatcher(excludingAgentIDs: [DoubaoNativeStop.agentID])
        afterRestart.seed(registry: registry)
        #expect(afterRestart.poll(registry: registry).isEmpty)
        try append(#"{"role":"assistant","content":"supported other watcher"}"#, to: other)
        let events = afterRestart.poll(registry: registry)
        #expect(events.map(\.agent) == ["qwen"] && events.map(\.kind) == [.completed])
    }
}
