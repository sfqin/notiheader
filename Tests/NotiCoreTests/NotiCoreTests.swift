import Foundation
import Testing
@testable import NotiCore

@Suite("NotiCore Tests")
struct NotiCoreTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NotiCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("JSONValue path lookups and template rendering")
    func jsonValuePathAndTemplate() throws {
        let raw = #"""
        {
          "requestId": "req_1",
          "message": {
            "id": "msg_42",
            "model": "claude-opus-5-5",
            "content": [
              {"type": "text", "text": "Hello"},
              {"type": "text", "text": "World"}
            ],
            "usage": { "input_tokens": 120, "output_tokens": 30 }
          }
        }
        """#
        let v = try #require(JSONValue.parse(Data(raw.utf8)))
        #expect(v.string(at: "message.model") == "claude-opus-5-5")
        #expect(v.string(at: "message.content[0].text") == "Hello")
        #expect(v.string(at: "message.content[*].text") == "Hello\nWorld")
        #expect(v.int(at: "message.usage.input_tokens") == 120)
        #expect(v.render(template: "{message.id}:{requestId}") == "msg_42:req_1")
    }

    @Test("TokenStore upsert, aggregations, and rollup")
    func tokenStoreUpsertAndAggregations() throws {
        let tmpDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = TokenStore(url: tmpDir.appendingPathComponent("test.sqlite"))
        let base = Date(timeIntervalSince1970: 1_765_324_800)
        let r1 = UsageRecord(id: "a:1", agent: "antigravity", model: "claude-opus", project: "/tmp/p1",
                             timestamp: base, input: 100, output: 50, cacheRead: 200, cacheWrite: 0)
        let r2 = UsageRecord(id: "c:1", agent: "codex", model: "gpt-6", project: "/tmp/p2",
                             timestamp: base.addingTimeInterval(3600), input: 300, output: 100, cacheRead: 0, cacheWrite: 50)
        #expect(store.upsert([r1, r2]) == 2)

        var r1Updated = r1; r1Updated.output = 80
        #expect(store.upsert([r1Updated]) == 1)
        #expect(store.recordCount() == 2)

        let total = store.totals(from: base.addingTimeInterval(-60), to: base.addingTimeInterval(7200))
        #expect(total.input == 400)
        #expect(total.output == 180)
        #expect(total.cacheRead == 200)
        #expect(total.cacheWrite == 50)
        #expect(total.total == 830)
        #expect(total.calls == 2)

        let byAgent = store.breakdown(from: base.addingTimeInterval(-60), to: base.addingTimeInterval(7200), by: .agent)
        #expect(byAgent.count == 2)
        #expect(byAgent[0].key == "codex")
        #expect(byAgent[0].totals.total == 450)

        let hourly = store.series(from: base.addingTimeInterval(-60), to: base.addingTimeInterval(7200), bucket: .hour, by: .agent)
        #expect(hourly.count == 2)

        store.rollup(day: base)
        let buckets = store.reportBuckets(from: base.addingTimeInterval(-60), to: base.addingTimeInterval(7200))
        #expect(buckets.count == 2)
    }

    @Test("CodexCollector computes incremental deltas without double counting")
    func codexCollectorDeltaAndIncremental() throws {
        let tmpDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = TokenStore(url: tmpDir.appendingPathComponent("codex.sqlite"))
        let file = tmpDir.appendingPathComponent("rollout-2026-12-10T01-00-00-00000002-0000-3000-8000-000000000004.jsonl")
        let part1 = """
        {"timestamp":"2026-12-10T09:00:00Z","ordinal":0,"type":"session_meta","payload":{"cwd":"/Users/test/app"}}
        {"timestamp":"2026-12-10T09:00:01Z","ordinal":1,"type":"turn_context","payload":{"model":"gpt-6-luna","cwd":"/Users/test/app"}}
        {"timestamp":"2026-12-10T09:00:05Z","ordinal":2,"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":200,"cache_write_input_tokens":0,"output_tokens":100,"reasoning_output_tokens":40}}}}
        """ + "\n"
        try Data(part1.utf8).write(to: file)

        var spec = AgentSpec(id: "codex", name: "Codex")
        let src = UsageSourceSpec(collector: "codex", glob: [file.path], match: nil, fields: nil, projectResolver: nil, skipModels: nil, rescan: nil)
        spec.usage = src
        let collector = CodexCollector(spec: spec, source: src)

        #expect(collector.collect(into: store) == 1)
        #expect(collector.collect(into: store) == 0)

        let part2 = """
        {"timestamp":"2026-12-10T09:01:05Z","ordinal":3,"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1600,"cached_input_tokens":500,"cache_write_input_tokens":0,"output_tokens":250,"reasoning_output_tokens":90}}}}
        """ + "\n"
        let fh = try FileHandle(forWritingTo: file)
        try fh.seekToEnd(); fh.write(Data(part2.utf8)); try fh.close()

        #expect(collector.collect(into: store) == 1)
        let t = store.totals(from: Date(timeIntervalSince1970: 0), to: Date().addingTimeInterval(86400 * 365))
        #expect(t.input == 1100)
        #expect(t.cacheRead == 500)
        #expect(t.output == 250)
        #expect(t.total == 1850)
        #expect(t.calls == 2)
    }

    @Test("JSONLCollector parses Antigravity transcript token lines")
    func jsonlCollectorAntigravityFormat() throws {
        let tmpDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = TokenStore(url: tmpDir.appendingPathComponent("agy.sqlite"))
        let file = tmpDir.appendingPathComponent("transcript.jsonl")
        let lines = """
        {"step_index":0,"type":"USER_INPUT","created_at":"2026-12-10T09:44:58Z","content":"hi"}
        {"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-12-10T09:45:00Z","model":"gemini-4-neon","input_tokens":500,"cache_read_tokens":1000,"output_tokens":120,"content":"Done"}
        """ + "\n"
        try Data(lines.utf8).write(to: file)

        let spec = AgentSpec(id: "antigravity", name: "Antigravity")
        let fields = UsageFieldMap(id: "{file}#{step_index}", timestamp: "created_at", model: "model", project: nil,
                                   input: "input_tokens", output: "output_tokens", cacheRead: "cache_read_tokens", cacheWrite: nil, reasoning: nil, inputIncludesCache: nil)
        let src = UsageSourceSpec(collector: "jsonl", glob: [file.path], match: ["type": "PLANNER_RESPONSE"], fields: fields, projectResolver: nil, skipModels: nil, rescan: true)
        let collector = JSONLCollector(spec: spec, source: src)

        #expect(collector.collect(into: store) == 1)
        let t = store.totals(from: Date(timeIntervalSince1970: 0), to: Date().addingTimeInterval(86400 * 365))
        #expect(t.input == 500)
        #expect(t.cacheRead == 1000)
        #expect(t.output == 120)
        #expect(t.total == 1620)
    }

    @Test("HookInstaller preserves third-party hooks, backs up, and is idempotent")
    func hookInstallerPreservesThirdPartyHooks() throws {
        let tmpDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let fakeHome = tmpDir.appendingPathComponent("home", isDirectory: true)
        let agyConfigDir = fakeHome.appendingPathComponent(".gemini/config", isDirectory: true)
        let codexDir = fakeHome.appendingPathComponent(".codex", isDirectory: true)
        try FileManager.default.createDirectory(at: agyConfigDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)

        let agyInitial = #"""
        { "coucou": { "Stop": [ { "type": "command", "command": "/bin/sh nb-hook --agent antigravity Stop", "timeout": 10 } ] } }
        """#
        let codexInitial = #"""
        { "hooks": { "Stop": [ { "hooks": [ { "type": "command", "command": "/bin/sh nb-hook --agent codex", "timeout": 10 } ] } ] } }
        """#
        let agyURL = agyConfigDir.appendingPathComponent("hooks.json")
        let codexURL = codexDir.appendingPathComponent("hooks.json")
        try Data(agyInitial.utf8).write(to: agyURL)
        try Data(codexInitial.utf8).write(to: codexURL)

        let helperPath = "/Users/test/Library/Application Support/NotiHeader/bin/nh"
        let results1 = HookInstaller.installAllDetected(homeDir: fakeHome, helperPath: helperPath)
        let agyRes1 = try #require(results1.first(where: { $0.agentID == "antigravity" }))
        let codexRes1 = try #require(results1.first(where: { $0.agentID == "codex" }))
        let claudeRes1 = try #require(results1.first(where: { $0.agentID == "claude-code" }))
        #expect(agyRes1.changed)
        #expect(codexRes1.changed)
        #expect(!claudeRes1.detected)

        #expect(FileManager.default.fileExists(atPath: agyURL.path + ".bak-notiheader"))
        #expect(FileManager.default.fileExists(atPath: codexURL.path + ".bak-notiheader"))

        let results2 = HookInstaller.installAllDetected(homeDir: fakeHome, helperPath: helperPath)
        #expect(results2.first(where: { $0.agentID == "antigravity" })?.changed == false)
        #expect(results2.first(where: { $0.agentID == "codex" })?.changed == false)

        let agyText = try String(contentsOf: agyURL, encoding: .utf8)
        let codexText = try String(contentsOf: codexURL, encoding: .utf8)
        #expect(agyText.contains("coucou"))
        #expect(agyText.contains("notiheader"))
        #expect(codexText.contains("nb-hook"))
        #expect(codexText.contains(HookInstaller.marker))

        let unRes = HookInstaller.uninstallAll(homeDir: fakeHome)
        #expect(unRes.first(where: { $0.agentID == "antigravity" })?.changed == true)
        #expect(unRes.first(where: { $0.agentID == "codex" })?.changed == true)
        let agyAfter = try String(contentsOf: agyURL, encoding: .utf8)
        let codexAfter = try String(contentsOf: codexURL, encoding: .utf8)
        #expect(agyAfter.contains("coucou"))
        #expect(!agyAfter.contains("notiheader"))
        #expect(codexAfter.contains("nb-hook"))
        #expect(!codexAfter.contains(HookInstaller.marker))
    }

    @Test("EventProcessor filters skipWhen and extracts crisp summary from transcript")
    func eventProcessorTranscriptAndSkipRules() throws {
        let tmpDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let transcript = tmpDir.appendingPathComponent("transcript.jsonl")
        let tLines = """
        {"step_index":0,"type":"USER_INPUT","content":"帮我修个 bug"}
        {"step_index":1,"type":"PLANNER_RESPONSE","content":"**修复完成**\\n- 已更新路由逻辑\\n- 全部单测通过"}
        """ + "\n"
        try Data(tLines.utf8).write(to: transcript)

        let payloadBusy = JSONValue.object([
            "conversationId": .string("nonexistent-conv"),
            "transcriptPath": .string(transcript.path),
            "fullyIdle": .bool(false),
            "cwd": .string("/Users/test/work/notiheader")
        ])
        let envBusy = HookEnvelope(agent: "antigravity", event: "Stop", payload: payloadBusy, context: LaunchContext())
        #expect(EventProcessor.process(envBusy) == nil)

        let payloadDone = JSONValue.object([
            "conversationId": .string("nonexistent-conv"),
            "transcriptPath": .string(transcript.path),
            "fullyIdle": .bool(true),
            "cwd": .string("/Users/test/work/notiheader")
        ])
        let envDone = HookEnvelope(agent: "antigravity", event: "Stop", payload: payloadDone, context: LaunchContext())
        let note = try #require(EventProcessor.process(envDone))
        #expect(note.agentID == "antigravity")
        #expect(note.kind == .completed)
        #expect(note.projectName == "notiheader")
        #expect(note.summary == "修复完成 已更新路由逻辑 全部单测通过")
    }

    @Test("ModelName strips thinking-depth suffixes without stripping model tiers")
    func modelNameNormalization() {
        #expect(ModelName.normalize("claude-opus-5-5-low") == "claude-opus-5-5")
        #expect(ModelName.normalize("claude-opus-5-5-medium") == "claude-opus-5-5")
        #expect(ModelName.normalize("gemini-4-neon-high") == "gemini-4-neon")
        #expect(ModelName.normalize("gemini-4-carbon-xhigh") == "gemini-4-carbon")
        #expect(ModelName.normalize("gemini-4-hydrogen-minimal") == "gemini-4-hydrogen")
        #expect(ModelName.normalize("Gemini 4 Carbon (Medium)") == "Gemini 4 Carbon")
        // Real model tiers must be preserved.
        #expect(ModelName.normalize("MiniMax-M3.1-Flash") == "MiniMax-M3.1-Flash")
        #expect(ModelName.normalize("qwen-max") == "qwen-max")
        #expect(ModelName.normalize("gpt-4o-mini") == "gpt-4o-mini")
    }

    @Test("WorkBuddy JSONL usage collector & hook installer work end-to-end")
    func workBuddyUsageAndHooks() throws {
        let tmpDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 1. Token collection via builtin workbuddy spec
        let store = TokenStore(url: tmpDir.appendingPathComponent("wb.sqlite"))
        let file = tmpDir.appendingPathComponent("session.jsonl")
        let lines = """
        {"id":"1","timestamp":1796720795504,"type":"reasoning","content":"thinking"}
        {"id":"2","timestamp":1796720796000,"type":"message","role":"assistant","cwd":"/Users/test/wb-proj","providerData":{"messageId":"msg_wb_1","model":"glm-5.4","usage":{"requests":1,"inputTokens":30000,"outputTokens":1500,"totalTokens":31500,"inputTokensDetails":[{"cached_tokens":20000}],"outputTokensDetails":[{"reasoning_tokens":800}]}}}
        """ + "\n"
        try Data(lines.utf8).write(to: file)

        var spec = try #require(AgentRegistry.shared.spec("workbuddy"))
        var src = try #require(spec.usage)
        src.glob = [file.path]
        spec.usage = src
        let collector = JSONLCollector(spec: spec, source: src)
        #expect(collector.collect(into: store) == 1)

        let t = store.totals(from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: 2_000_000_000))
        #expect(t.input == 10000)      // 30000 - 20000 cached
        #expect(t.cacheRead == 20000)
        #expect(t.output == 1500)
        #expect(t.reasoning == 800)
        #expect(t.total == 31500)

        // 2. Hook install preserves existing settings.json keys and uninstalls cleanly
        let fakeHome = tmpDir.appendingPathComponent("home", isDirectory: true)
        let wbDir = fakeHome.appendingPathComponent(".workbuddy", isDirectory: true)
        try FileManager.default.createDirectory(at: wbDir, withIntermediateDirectories: true)
        let settingsURL = wbDir.appendingPathComponent("settings.json")
        try Data(#"{ "sandbox": { "enabled": true } }"#.utf8).write(to: settingsURL)

        let helperPath = "/Users/test/Library/Application Support/NotiHeader/bin/nh"
        let res = try #require(HookInstaller.install(agentID: "workbuddy", onlyIfDetected: true, homeDir: fakeHome, helperPath: helperPath))
        #expect(res.detected)
        #expect(res.changed)
        let afterInstall = try String(contentsOf: settingsURL, encoding: .utf8)
        #expect(afterInstall.contains("sandbox"))
        #expect(afterInstall.contains("--agent workbuddy"))

        let unRes = try #require(HookInstaller.uninstall(agentID: "workbuddy", homeDir: fakeHome))
        #expect(unRes.changed)
        let afterUninstall = try String(contentsOf: settingsURL, encoding: .utf8)
        #expect(afterUninstall.contains("sandbox"))
        #expect(!afterUninstall.contains("--agent workbuddy"))
    }

    @Test("LogWatcher ignores seeded history, skips tool_calls, and notifies on final assistant reply")
    func logWatcherDoubaoTrajectory() throws {
        let tmpDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let traj = tmpDir.appendingPathComponent("trajectory.jsonl")
        try Data("{\"role\":\"assistant\",\"content\":\"历史消息\"}\n".utf8).write(to: traj)

        // Write a temporary agent plugin pointing to our test trajectory file.
        var spec = AgentSpec(id: "doubao-test", name: "豆包测试")
        spec.watch = WatchSpec(glob: [traj.path], match: ["role": "assistant"], skipIfPresent: ["tool_calls"], textPath: "content")
        let pluginDir = tmpDir.appendingPathComponent("agents", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        try JSONEncoder().encode(spec).write(to: pluginDir.appendingPathComponent("doubao-test.json"))

        let registry = AgentRegistry(userDir: pluginDir)
        let watcher = LogWatcher()
        watcher.seed(registry: registry)

        // Seeded historical content should NOT trigger notifications.
        #expect(watcher.poll(registry: registry).isEmpty)

        // Intermediate tool_calls assistant message should be skipped.
        let fh = try FileHandle(forWritingTo: traj)
        try fh.seekToEnd()
        fh.write(Data("{\"role\":\"assistant\",\"tool_calls\":[{\"id\":\"1\"}]}\n".utf8))
        try fh.synchronize()
        #expect(watcher.poll(registry: registry).isEmpty)

        // Final assistant reply without tool_calls triggers completion notification.
        fh.write(Data("{\"role\":\"assistant\",\"content\":\"豆包任务已完成！\"}\n".utf8))
        try fh.close()

        let events = watcher.poll(registry: registry)
        #expect(events.count == 1)
        #expect(events.first?.agent == "doubao-test")
        #expect(events.first?.kind == .completed)
        #expect(events.first?.message == "豆包任务已完成！")
    }

    @Test("Qianwen thread-events watcher & usage.jsonl collector match real schema")
    func qianwenWatcherAndUsage() throws {
        let tmpDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let eventsFile = tmpDir.appendingPathComponent("thread-events.jsonl")
        try Data().write(to: eventsFile)

        var spec = try #require(AgentRegistry.shared.spec("qwen"))
        spec.id = "qwen-test"
        spec.watch?.glob = [eventsFile.path]
        let pluginDir = tmpDir.appendingPathComponent("agents", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        try JSONEncoder().encode(spec).write(to: pluginDir.appendingPathComponent("qwen-test.json"))

        let registry = AgentRegistry(userDir: pluginDir)
        let watcher = LogWatcher()
        watcher.seed(registry: registry)

        let fh = try FileHandle(forWritingTo: eventsFile)
        try fh.seekToEnd()
        fh.write(Data("{\"type\":\"turn_started\",\"payload\":{}}\n".utf8))
        fh.write(Data("{\"type\":\"turn_completed\",\"payload\":{\"status\":\"completed\",\"assistantText\":\"千问报告已生成\"}}\n".utf8))
        try fh.close()

        let events = watcher.poll(registry: registry)
        #expect(events.count == 1)
        #expect(events.first?.message == "千问报告已生成")

        // Verify usage.jsonl collection schema
        let usageFile = tmpDir.appendingPathComponent("usage.jsonl")
        try Data("{\"providerRequestId\":\"req_q_1\",\"modelKey\":\"qwen3.5-plus\",\"timestamp\":1796893600000,\"usage\":{\"input\":1200,\"output\":300,\"cacheRead\":500,\"cacheWrite\":0}}\n".utf8).write(to: usageFile)
        let store = TokenStore(url: tmpDir.appendingPathComponent("qwen.sqlite"))
        var src = try #require(spec.usage)
        src.glob = [usageFile.path]
        let collector = JSONLCollector(spec: spec, source: src)
        #expect(collector.collect(into: store) == 1)
        let t = store.totals(from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: 2_000_000_000))
        #expect(t.input == 1200)
        #expect(t.output == 300)
        #expect(t.cacheRead == 500)
        #expect(t.total == 2000)
    }

    @Test("EventProcessor renders sessionDeepLink for WorkBuddy and Codex")
    func sessionDeepLinkRendering() throws {
        let wbPayload = JSONValue.object([
            "session_id": .string("00000002-0000-4000-8000-000000000005"),
            "message": .string("done")
        ])
        let wbEnv = HookEnvelope(agent: "workbuddy", event: "Stop", payload: wbPayload, context: LaunchContext())
        let wbNote = try #require(EventProcessor.process(wbEnv))
        #expect(wbNote.sessionDeepLink == "workbuddy://chat/00000002-0000-4000-8000-000000000005")

        let cxPayload = JSONValue.object([
            "session_id": .string("00000002-0000-7000-8000-000000000001"),
            "last_assistant_message": .string("all good")
        ])
        let cxEnv = HookEnvelope(agent: "codex", event: "Stop", payload: cxPayload, context: LaunchContext())
        let cxNote = try #require(EventProcessor.process(cxEnv))
        #expect(cxNote.sessionDeepLink == "codex://threads/00000002-0000-7000-8000-000000000001")
    }

    @Test("EventProcessor maps PreInvocation to working and USER_CANCELED to cancelled")
    func eventProcessorWorkingAndCancelled() throws {
        let tmpDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // Old assistant reply in transcript must NOT be shown during PreInvocation (.working).
        let transcript = tmpDir.appendingPathComponent("transcript.jsonl")
        try Data("{\"step_index\":1,\"type\":\"PLANNER_RESPONSE\",\"content\":\"上一轮旧回复\"}\n".utf8).write(to: transcript)

        let prePayload = JSONValue.object([
            "conversationId": .string("nonexistent-conv"),
            "transcriptPath": .string(transcript.path),
            "lastUserInput": .string("帮我重构登录流程"),
            "cwd": .string("/Users/test/work/notiheader")
        ])
        let preEnv = HookEnvelope(agent: "antigravity", event: "PreInvocation", payload: prePayload, context: LaunchContext())
        let workingNote = try #require(EventProcessor.process(preEnv))
        #expect(workingNote.kind == .working)
        #expect(workingNote.summary == "帮我重构登录流程")

        // USER_CANCELED should produce .cancelled so active spinners clear cleanly.
        let cancelPayload = JSONValue.object([
            "conversationId": .string("nonexistent-conv"),
            "terminationReason": .string("USER_CANCELED"),
            "fullyIdle": .bool(true)
        ])
        let cancelEnv = HookEnvelope(agent: "antigravity", event: "Stop", payload: cancelPayload, context: LaunchContext())
        let cancelNote = try #require(EventProcessor.process(cancelEnv))
        #expect(cancelNote.kind == .cancelled)
    }

    @Test("LogWatcher emits working on startMatch and completed on match")
    func logWatcherWorkingToCompleted() throws {
        let tmpDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let traj = tmpDir.appendingPathComponent("trajectory.jsonl")
        try Data().write(to: traj)

        var spec = AgentSpec(id: "doubao-work-test", name: "豆包工作测试")
        spec.watch = WatchSpec(
            glob: [traj.path],
            match: ["role": "assistant"],
            skipIfPresent: ["tool_calls"],
            textPath: "content",
            startMatch: ["role": "user"],
            startTextPath: "content"
        )
        let pluginDir = tmpDir.appendingPathComponent("agents", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        try JSONEncoder().encode(spec).write(to: pluginDir.appendingPathComponent("doubao-work-test.json"))

        let registry = AgentRegistry(userDir: pluginDir)
        let watcher = LogWatcher()
        watcher.seed(registry: registry)

        let fh = try FileHandle(forWritingTo: traj)
        try fh.seekToEnd()
        fh.write(Data("{\"role\":\"user\",\"content\":\"生成一份周报\"}\n".utf8))
        try fh.synchronize()

        let startEvents = watcher.poll(registry: registry)
        #expect(startEvents.count == 1)
        #expect(startEvents.first?.kind == .working)
        #expect(startEvents.first?.message == "生成一份周报")

        fh.write(Data("{\"role\":\"assistant\",\"content\":\"周报已生成\"}\n".utf8))
        try fh.close()

        let doneEvents = watcher.poll(registry: registry)
        #expect(doneEvents.count == 1)
        #expect(doneEvents.first?.kind == .completed)
        #expect(doneEvents.first?.message == "周报已生成")
    }

    @Test("Codex rollout watcher handles task_started, task_complete, turn_aborted, and sessionID extraction")
    func codexRolloutWatcher() throws {
        let tmpDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let rollout = tmpDir.appendingPathComponent("rollout-2026-12-10T05-46-48-00000002-0000-7000-8000-000000000002.jsonl")
        try Data().write(to: rollout)

        var spec = try #require(AgentRegistry.shared.spec("codex"))
        spec.id = "codex-watch-test"
        spec.watch?.glob = [rollout.path]
        let pluginDir = tmpDir.appendingPathComponent("agents", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        try JSONEncoder().encode(spec).write(to: pluginDir.appendingPathComponent("codex-watch-test.json"))

        let registry = AgentRegistry(userDir: pluginDir)
        let watcher = LogWatcher()
        watcher.seed(registry: registry)

        let fh = try FileHandle(forWritingTo: rollout)
        try fh.seekToEnd()
        fh.write(Data("{\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\"}}\n".utf8))
        try fh.synchronize()
        let startEv = watcher.poll(registry: registry)
        #expect(startEv.count == 1)
        #expect(startEv.first?.kind == .working)
        #expect(startEv.first?.sessionID == "00000002-0000-7000-8000-000000000002")

        fh.write(Data("{\"type\":\"event_msg\",\"payload\":{\"type\":\"task_complete\",\"last_agent_message\":\"可以帮你写软件\"}}\n".utf8))
        try fh.synchronize()
        let doneEv = watcher.poll(registry: registry)
        #expect(doneEv.count == 1)
        #expect(doneEv.first?.kind == .completed)
        #expect(doneEv.first?.message == "可以帮你写软件")
        #expect(doneEv.first?.sessionID == "00000002-0000-7000-8000-000000000002")

        fh.write(Data("{\"type\":\"event_msg\",\"payload\":{\"type\":\"turn_aborted\"}}\n".utf8))
        try fh.close()
        let cancelEv = watcher.poll(registry: registry)
        #expect(cancelEv.count == 1)
        #expect(cancelEv.first?.kind == .cancelled)
    }

    @Test("Muse transcript snapshot watcher handles seed, working, streaming, completed, presentationCarrier, and cancelled")
    func museTranscriptWatcher() throws {
        let tmpDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let snap = tmpDir.appendingPathComponent("chat-main-transcript.json")
        let initial = #"""
        {
          "messageIds": ["u1", "a1"],
          "messagesById": {
            "u1": { "id": "u1", "role": "user", "content": "历史提问", "isTextStreaming": false },
            "a1": { "id": "a1", "role": "assistant", "content": "历史回复", "isTextStreaming": false }
          }
        }
        """#
        try Data(initial.utf8).write(to: snap)

        var spec = try #require(AgentRegistry.shared.spec("muse"))
        spec.id = "muse-test"
        spec.watch?.glob = [snap.path]
        let pluginDir = tmpDir.appendingPathComponent("agents", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        try JSONEncoder().encode(spec).write(to: pluginDir.appendingPathComponent("muse-test.json"))

        let registry = AgentRegistry(userDir: pluginDir)
        let watcher = LogWatcher()
        watcher.seed(registry: registry)

        // 1. Seeded history produces no notifications.
        #expect(watcher.poll(registry: registry).isEmpty)

        // 2. New user message -> .working (advance mtime by writing different size).
        let userSent = #"""
        {
          "messageIds": ["u1", "a1", "u2"],
          "messagesById": {
            "u1": { "id": "u1", "role": "user", "content": "历史提问", "isTextStreaming": false },
            "a1": { "id": "a1", "role": "assistant", "content": "历史回复", "isTextStreaming": false },
            "u2": { "id": "u2", "role": "user", "content": "帮我查一下今天天气", "isTextStreaming": false }
          }
        }
        """#
        try Data(userSent.utf8).write(to: snap)
        let ev1 = watcher.poll(registry: registry)
        #expect(ev1.count == 1)
        #expect(ev1.first?.kind == .working)
        #expect(ev1.first?.message == "帮我查一下今天天气")

        // 3. Completed assistant reply + trailing empty presentationCarrier -> .completed with assistant text.
        let replied = #"""
        {
          "messageIds": ["u1", "a1", "u2", "a2", "p1"],
          "messagesById": {
            "u1": { "id": "u1", "role": "user", "content": "历史提问", "isTextStreaming": false },
            "a1": { "id": "a1", "role": "assistant", "content": "历史回复", "isTextStreaming": false },
            "u2": { "id": "u2", "role": "user", "content": "帮我查一下今天天气", "isTextStreaming": false },
            "a2": { "id": "a2", "role": "assistant", "content": "今天晴转多云，22°C。", "isTextStreaming": false },
            "p1": { "id": "p1", "role": "assistant", "content": "", "presentationCarrier": true, "isTextStreaming": false }
          }
        }
        """#
        try Data(replied.utf8).write(to: snap)
        let ev2 = watcher.poll(registry: registry)
        #expect(ev2.count == 1)
        #expect(ev2.first?.kind == .completed)
        #expect(ev2.first?.message == "今天晴转多云，22°C。")

        // 4. Cancelled assistant turn -> .cancelled.
        let cancelled = #"""
        {
          "messageIds": ["u1", "a1", "u2", "a2", "u3", "a3"],
          "messagesById": {
            "u1": { "id": "u1", "role": "user", "content": "历史提问", "isTextStreaming": false },
            "a1": { "id": "a1", "role": "assistant", "content": "历史回复", "isTextStreaming": false },
            "u2": { "id": "u2", "role": "user", "content": "帮我查一下今天天气", "isTextStreaming": false },
            "a2": { "id": "a2", "role": "assistant", "content": "今天晴转多云，22°C。", "isTextStreaming": false },
            "u3": { "id": "u3", "role": "user", "content": "写一篇长文", "isTextStreaming": false },
            "a3": { "id": "a3", "role": "assistant", "content": "", "status": "cancelled", "isTextStreaming": false }
          }
        }
        """#
        try Data(cancelled.utf8).write(to: snap)
        let ev3 = watcher.poll(registry: registry)
        #expect(ev3.count == 1)
        #expect(ev3.first?.kind == .cancelled)
    }

    @Test("Cancellation hooks & Qianwen cancelMatches map cleanly to .cancelled")
    func multiAgentCancellation() throws {
        // Codex Interrupt hook -> .cancelled
        let interruptEnv = HookEnvelope(
            agent: "codex",
            event: "Interrupt",
            payload: JSONValue.object(["session_id": .string("sess-1")]),
            context: LaunchContext()
        )
        let interruptNote = try #require(EventProcessor.process(interruptEnv))
        #expect(interruptNote.kind == .cancelled)
        #expect(interruptNote.sessionID == "sess-1")

        // Qianwen turn_completed with status=cancelled -> .cancelled
        let tmpDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let eventsFile = tmpDir.appendingPathComponent("thread-events.jsonl")
        try Data().write(to: eventsFile)

        var qSpec = try #require(AgentRegistry.shared.spec("qwen"))
        qSpec.id = "qwen-cancel-test"
        qSpec.watch?.glob = [eventsFile.path]
        let pluginDir = tmpDir.appendingPathComponent("agents", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        try JSONEncoder().encode(qSpec).write(to: pluginDir.appendingPathComponent("qwen-cancel-test.json"))

        let registry = AgentRegistry(userDir: pluginDir)
        let watcher = LogWatcher()
        watcher.seed(registry: registry)

        let fh = try FileHandle(forWritingTo: eventsFile)
        try fh.seekToEnd()
        fh.write(Data("{\"type\":\"turn_completed\",\"payload\":{\"status\":\"cancelled\"}}\n".utf8))
        try fh.close()

        let evs = watcher.poll(registry: registry)
        #expect(evs.count == 1)
        #expect(evs.first?.kind == .cancelled)
    }

    @Test("LogWatcher.stoppedAntigravitySessions detects IDLE and KILLED conversations")
    func antigravityStoppedReconciliation() throws {
        let tmpDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let dbURL = tmpDir.appendingPathComponent("conversation_summaries.db")

        let sql = """
        CREATE TABLE conversation_summaries (
            conversation_id TEXT PRIMARY KEY,
            status TEXT NOT NULL DEFAULT '',
            not_fully_idle INTEGER NOT NULL DEFAULT 0,
            killed INTEGER NOT NULL DEFAULT 0
        );
        INSERT INTO conversation_summaries VALUES ('conv-running', 'CASCADE_RUN_STATUS_RUNNING', 1, 0);
        INSERT INTO conversation_summaries VALUES ('conv-stopped', 'CASCADE_RUN_STATUS_IDLE', 0, 0);
        INSERT INTO conversation_summaries VALUES ('conv-killed', 'CASCADE_RUN_STATUS_RUNNING', 1, 1);
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        proc.arguments = [dbURL.path, sql]
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)

        let stopped = LogWatcher.stoppedAntigravitySessions(
            sessionIDs: ["conv-running", "conv-stopped", "conv-killed", "conv-unknown"],
            dbPaths: [dbURL.path]
        )
        #expect(stopped == ["conv-stopped", "conv-killed"])
    }

    @Test("LocalIPC enforces token, Content-Type, Host, and rejects browser Origin")
    func localIPCAuth() {
        let token = LocalIPC.randomHex(bytes: 32)
        let body = "{\"ok\":true}"

        func makeReq(headers: String) -> LocalIPC.Request? {
            let raw = "POST /v1/event HTTP/1.1\r\nContent-Length: \(body.utf8.count)\r\n\(headers)\r\n\r\n\(body)"
            if case .request(let req) = LocalIPC.parse(Data(raw.utf8)) { return req }
            return nil
        }

        // Valid request
        let valid = makeReq(headers: "Host: 127.0.0.1:47321\r\nContent-Type: application/json\r\nX-NotiHeader-Token: \(token)")!
        #expect(LocalIPC.authorize(valid, token: token) == .ok)

        // Missing token -> unauthorized
        let noToken = makeReq(headers: "Host: 127.0.0.1:47321\r\nContent-Type: application/json")!
        #expect(LocalIPC.authorize(noToken, token: token) == .unauthorized)

        // Browser Origin -> forbidden even with valid token
        let withOrigin = makeReq(headers: "Host: 127.0.0.1:47321\r\nOrigin: https://evil.example\r\nContent-Type: application/json\r\nX-NotiHeader-Token: \(token)")!
        #expect(LocalIPC.authorize(withOrigin, token: token) == .forbidden("browser origin not allowed"))

        // DNS rebinding Host -> forbidden
        let badHost = makeReq(headers: "Host: evil.example:47321\r\nContent-Type: application/json\r\nX-NotiHeader-Token: \(token)")!
        #expect(LocalIPC.authorize(badHost, token: token) == .forbidden("bad host"))

        // Non-JSON Content-Type -> forbidden
        let textPlain = makeReq(headers: "Host: 127.0.0.1:47321\r\nContent-Type: text/plain\r\nX-NotiHeader-Token: \(token)")!
        #expect(LocalIPC.authorize(textPlain, token: token) == .forbidden("content-type must be application/json"))
    }

    @Test("HookInstaller validates identifiers and avoids agent ID prefix collisions")
    func hookInstallerSecurityAndPrefix() throws {
        #expect(HookInstaller.isSafeIdentifier("claude-code") == true)
        #expect(HookInstaller.isSafeIdentifier("codex; rm -rf /") == false)
        #expect(HookInstaller.isSafeIdentifier("$(whoami)") == false)
        #expect(HookInstaller.isSafeIdentifier("") == false)

        let tmpHome = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmpHome) }
        let userAgents = tmpHome.appendingPathComponent("agents", isDirectory: true)
        try FileManager.default.createDirectory(at: userAgents, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tmpHome.appendingPathComponent(".codex"), withIntermediateDirectories: true)

        // Create a custom agent whose ID starts with "codex-"
        let customJSON = """
        {
          "id": "codex-foo", "name": "Codex Foo",
          "hook": { "installer": "codex-hooks", "events": { "Stop": "completed" } }
        }
        """
        try customJSON.write(to: userAgents.appendingPathComponent("codex-foo.json"), atomically: true, encoding: .utf8)
        let registry = AgentRegistry(userDir: userAgents)

        let r1 = HookInstaller.install(agentID: "codex-foo", onlyIfDetected: false, registry: registry, homeDir: tmpHome)
        #expect(r1?.changed == true)
        // `codex` must NOT appear installed just because `codex-foo` is installed.
        #expect(HookInstaller.isInstalled(spec: registry.spec("codex")!, homeDir: tmpHome) == false)
        #expect(HookInstaller.isInstalled(spec: registry.spec("codex-foo")!, homeDir: tmpHome) == true)

        // Uninstalling `codex` must NOT remove `codex-foo`.
        let u = HookInstaller.uninstall(agentID: "codex", registry: registry, homeDir: tmpHome)
        #expect(u?.changed == false)
        #expect(HookInstaller.isInstalled(spec: registry.spec("codex-foo")!, homeDir: tmpHome) == true)
    }

    @Test("UsageReporter enforces HTTPS for remote URLs and allows loopback HTTP")
    func reportURLValidation() {
        if case .valid = UsageReporter.validateReportURL("https://metrics.example.com/v1/tokens") {
        } else { Issue.record("Expected HTTPS URL to pass") }

        if case .valid = UsageReporter.validateReportURL("http://127.0.0.1:8080/tokens") {
        } else { Issue.record("Expected loopback HTTP URL to pass") }

        if case .invalid = UsageReporter.validateReportURL("http://metrics.example.com/v1/tokens") {
        } else { Issue.record("Expected remote HTTP URL to be rejected") }
    }

    @Test("JSONValue.intValue safely returns nil for out-of-range doubles")
    func jsonValueOverflowSafety() {
        #expect(JSONValue.number(42).intValue == 42)
        #expect(JSONValue.number(1e30).intValue == nil)
        #expect(JSONValue.number(.infinity).intValue == nil)
        #expect(JSONValue.number(.nan).intValue == nil)
    }

    @Test("UpdateChecker compares semver and parses GitHub Releases payload")
    func updateCheckerSemverAndParsing() {
        #expect(UpdateChecker.compareVersions("v0.2.0", "0.1.9") == .orderedDescending)
        #expect(UpdateChecker.compareVersions("0.1.0", "0.1.0") == .orderedSame)
        #expect(UpdateChecker.compareVersions("1.0.0", "1.0.0-beta.1") == .orderedDescending)
        #expect(UpdateChecker.compareVersions("0.1.0-rc.1", "0.1.0") == .orderedAscending)
        #expect(UpdateChecker.isValidRepo("alice/notiheader") == true)
        #expect(UpdateChecker.isValidRepo("bad repo/name") == false)
        #expect(UpdateChecker.isValidRepo("only-owner") == false)

        let payload = """
        {
          "tag_name": "v0.2.0",
          "name": "NotiHeader v0.2.0",
          "body": "新增检查更新功能",
          "html_url": "https://github.com/alice/notiheader/releases/tag/v0.2.0",
          "assets": [
            { "name": "NotiHeader-v0.2.0-macos-universal.zip", "browser_download_url": "https://github.com/alice/notiheader/releases/download/v0.2.0/NotiHeader-v0.2.0-macos-universal.zip" },
            { "name": "NotiHeader-0.2.0.dmg", "browser_download_url": "https://github.com/alice/notiheader/releases/download/v0.2.0/NotiHeader-0.2.0.dmg" }
          ]
        }
        """
        let res = UpdateChecker.parseRelease(data: Data(payload.utf8), currentVersion: "0.1.0")
        if case .updateAvailable(let info) = res {
            #expect(info.version == "0.2.0")
            #expect(info.notes == "新增检查更新功能")
            #expect(info.downloadURL?.absoluteString.hasSuffix("macos-universal.zip") == true)
        } else {
            Issue.record("Expected updateAvailable, got \(res)")
        }

        let upToDate = UpdateChecker.parseRelease(data: Data(payload.utf8), currentVersion: "0.2.0")
        #expect(upToDate == .upToDate(current: "0.2.0", latest: "0.2.0"))
    }

    @Test("CodeBuddy CLI hook installer & JSONL usage collector work end-to-end")
    func codebuddyEndToEnd() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let cbDir = tmp.appendingPathComponent(".codebuddy", isDirectory: true)
        let projDir = cbDir.appendingPathComponent("projects/demo", isDirectory: true)
        try FileManager.default.createDirectory(at: projDir, withIntermediateDirectories: true)

        let registry = AgentRegistry(userDir: tmp.appendingPathComponent("agents", isDirectory: true))
        let res = HookInstaller.install(agentID: "codebuddy", onlyIfDetected: true, registry: registry, homeDir: tmp)
        #expect(res?.detected == true)
        #expect(res?.changed == true)
        #expect(HookInstaller.isInstalled(spec: registry.spec("codebuddy")!, homeDir: tmp) == true)

        let logFile = projDir.appendingPathComponent("session.jsonl")
        let line = """
        {"type":"message","role":"assistant","cwd":"/tmp/qt1","timestamp":1796999677044,"providerData":{"messageId":"msg-cb-1","model":"glm-5.4","usage":{"inputTokens":25195,"outputTokens":301,"inputTokensDetails":[{"cached_tokens":192}],"outputTokensDetails":[{"reasoning_tokens":125}]}}}
        """
        try (line + "\n").write(to: logFile, atomically: true, encoding: .utf8)

        var spec = registry.spec("codebuddy")!
        spec.usage?.glob = [logFile.path]
        let store = TokenStore(url: tmp.appendingPathComponent("usage.sqlite"))
        let collector = CollectorFactory.make(for: spec)!
        let n = collector.collect(into: store)
        #expect(n == 1)

        let totals = store.totals(from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: 2_000_000_000), agent: "codebuddy")
        #expect(totals.input == 25003) // 25195 - 192 cached
        #expect(totals.cacheRead == 192)
        #expect(totals.output == 301)
        #expect(totals.reasoning == 125)
    }

    @Test("ProjectName unifies home, temp, and auto-timestamp workspaces into empty unknown project")
    func projectNameNormalization() throws {
        let home = "/Users/alice"
        #expect(ProjectName.normalize("", homePath: home) == "")
        #expect(ProjectName.normalize("~", homePath: home) == "")
        #expect(ProjectName.normalize("/Users/alice", homePath: home) == "")
        #expect(ProjectName.normalize("/Users/alice/", homePath: home) == "")
        #expect(ProjectName.normalize("/tmp/scratch", homePath: home) == "")
        #expect(ProjectName.normalize("/Users/alice/WorkBuddy/2026-11-30-17-53-21", homePath: home) == "")
        #expect(ProjectName.normalize("/Users/alice/any/2026-12-01-09-14-18", homePath: home) == "")
        #expect(ProjectName.normalize("/Users/alice/workfile/notiheader/", homePath: home) == "/Users/alice/workfile/notiheader")
        // Embedded worktree subpaths collapse back to parent repo
        #expect(ProjectName.normalize("/Users/alice/workfile/projA/.claude/worktrees/subagent-1", homePath: home) == "/Users/alice/workfile/projA")

        // Real linked git worktree mounted in a temp folder resolves back to parent repo A
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let wtDir = tmp.appendingPathComponent("wt-mounted", isDirectory: true)
        try FileManager.default.createDirectory(at: wtDir, withIntermediateDirectories: true)
        try "gitdir: /Users/alice/workfile/projA/.git/worktrees/wt-mounted\n"
            .write(to: wtDir.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        ProjectName.clearCache()
        #expect(ProjectName.normalize(wtDir.path, homePath: home) == "/Users/alice/workfile/projA")
    }

    @Test("Claude Code subagent inherits parent session project directory even when mounted in temp dir")
    func claudeCodeSubagentParentAttribution() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let projBucket = tmp.appendingPathComponent("projects/-Users-alice-projA", isDirectory: true)
        let subDir = projBucket.appendingPathComponent("sess-1/subagents", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)

        let parentFile = projBucket.appendingPathComponent("sess-1.jsonl")
        let parentLine = #"{"type":"user","cwd":"/Users/alice/workfile/projA","timestamp":"2026-12-13T01:00:00Z"}"#
        try (parentLine + "\n").write(to: parentFile, atomically: true, encoding: .utf8)

        let subFile = subDir.appendingPathComponent("agent-xyz.jsonl")
        let subLine = #"{"type":"assistant","cwd":"/tmp/ephemeral-mount","timestamp":"2026-12-13T01:01:00Z","requestId":"r1","message":{"id":"m1","model":"claude-sonnet-4-5","usage":{"input_tokens":100,"output_tokens":50}}}"#
        try (subLine + "\n").write(to: subFile, atomically: true, encoding: .utf8)

        ProjectResolvers.clearCache()
        var spec = AgentRegistry(userDir: tmp.appendingPathComponent("agents", isDirectory: true)).spec("claude-code")!
        spec.usage?.glob = [subFile.path]
        let store = TokenStore(url: tmp.appendingPathComponent("usage.sqlite"))
        let n = CollectorFactory.make(for: spec)!.collect(into: store)
        #expect(n == 1)

        let rows = store.breakdown(from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: 2_000_000_000), by: .project)
        #expect(rows.count == 1)
        #expect(rows.first?.key == "/Users/alice/workfile/projA")
    }

    @Test("StatsPeriod provides Today (hourly), Daily (per-day), Monthly (per-month), and All without Week")
    func statsPeriodDimensions() {
        #expect(StatsPeriod.allCases == [.day, .daily, .month, .all])
        #expect(StatsPeriod.day.title == "今天")
        #expect(StatsPeriod.day.bucket == .hour)
        #expect(StatsPeriod.daily.title == "按日")
        #expect(StatsPeriod.daily.bucket == .day)
        #expect(StatsPeriod.month.title == "按月")
        #expect(StatsPeriod.month.bucket == .month)
        #expect(StatsPeriod.all.bucket == .month)
    }

    @Test("EventProcessor suppresses Orca Codex composer_predictions prompts and NO_PREDICTION replies")
    func suppressesOrcaCodexPredictionPrompts() {
        let promptPayload = JSONValue.object([
            "session_id": .string("00000002-0000-7000-8000-000000000003"),
            "prompt": .string("Do not call any tools and do not continue the task. Write the message the user is most likely to send you next."),
            "cwd": .string("/Users/test/work/notiheader")
        ])
        let startEnv = HookEnvelope(agent: "codex", event: "UserPromptSubmit", payload: promptPayload, context: LaunchContext())
        #expect(EventProcessor.backgroundPredictionSessionKey(for: startEnv) == "codex:00000002-0000-7000-8000-000000000003")
        #expect(EventProcessor.process(startEnv) == nil)

        let stopPayload = JSONValue.object([
            "session_id": .string("00000002-0000-7000-8000-000000000003"),
            "last_assistant_message": .string("NO_PREDICTION")
        ])
        let stopEnv = HookEnvelope(agent: "codex", event: "Stop", payload: stopPayload, context: LaunchContext())
        #expect(EventProcessor.process(stopEnv) == nil)
    }

    @Test("OpenCode plugin install/uninstall and event processing work")
    func openCodePluginAndEvents() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp.appendingPathComponent(".config/opencode"), withIntermediateDirectories: true)

        let reg = AgentRegistry(userDir: tmp.appendingPathComponent("agents", isDirectory: true))
        let spec = try #require(reg.spec("opencode"))
        let res = try #require(HookInstaller.install(agentID: "opencode", onlyIfDetected: true, registry: reg, homeDir: tmp, helperPath: "/Users/test/Library/Application Support/NotiHeader/bin/nh"))
        #expect(res.detected == true)
        #expect(res.changed == true)
        #expect(HookInstaller.isInstalled(spec: spec, homeDir: tmp) == true)

        let pluginPath = tmp.appendingPathComponent(".config/opencode/plugins/notiheader.js")
        #expect(FileManager.default.fileExists(atPath: pluginPath.path))

        // Idempotent second install
        let res2 = try #require(HookInstaller.install(agentID: "opencode", onlyIfDetected: true, registry: reg, homeDir: tmp, helperPath: "/Users/test/Library/Application Support/NotiHeader/bin/nh"))
        #expect(res2.changed == false)

        // Event processing (busy -> working, idle -> completed)
        let orcaCtx = LaunchContext()
        let busyEnv = HookEnvelope(
            agent: "opencode",
            event: "SessionBusy",
            payload: .object([
                "session_id": .string("ses_123"),
                "cwd": .string("/Users/test/work/notiheader"),
                "model": .string("MiniMax-M4"),
                "prompt": .string("帮我重构一下模块")
            ]),
            context: orcaCtx
        )
        let busyNote = try #require(EventProcessor.process(busyEnv, registry: reg))
        #expect(busyNote.kind == .working)
        #expect(busyNote.model == "MiniMax-M4")
        #expect(busyNote.summary == "帮我重构一下模块")

        let idleEnv = HookEnvelope(
            agent: "opencode",
            event: "SessionIdle",
            payload: .object([
                "session_id": .string("ses_123"),
                "cwd": .string("/Users/test/work/notiheader"),
                "model": .string("MiniMax-M4"),
                "last_assistant_message": .string("重构完成，所有测试通过。")
            ]),
            context: orcaCtx
        )
        let idleNote = try #require(EventProcessor.process(idleEnv, registry: reg))
        #expect(idleNote.kind == .completed)
        #expect(idleNote.summary == "重构完成，所有测试通过。")

        // Uninstall cleans up plugin file
        let unres = try #require(HookInstaller.uninstall(agentID: "opencode", registry: reg, homeDir: tmp))
        #expect(unres.changed == true)
        #expect(!FileManager.default.fileExists(atPath: pluginPath.path))
    }

    @Test("AppLanguage persists in AppConfig and localizes period/group labels")
    func appLanguageLocalization() throws {
        var cfg = AppConfig()
        #expect(cfg.language == .zh)
        cfg.language = .en
        let data = try JSONEncoder().encode(cfg)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: data)
        #expect(decoded.language == .en)

        #expect(StatsPeriod.day.title(lang: .en) == "Today")
        #expect(StatsPeriod.daily.title(lang: .en) == "Daily")
        #expect(StatsPeriod.month.title(lang: .en) == "Monthly")
        #expect(StatsPeriod.all.title(lang: .en) == "All")
        #expect(StatsPeriod.all.label(lang: .en) == "All Time")
        #expect(GroupBy.agent.title(lang: .en) == "Agent")
        #expect(GroupBy.model.title(lang: .en) == "Model")
        #expect(GroupBy.project.title(lang: .en) == "Project")
    }

    @Test("FileGlob ignores symlink directory cycles under **")
    func fileGlobSymlinkCycleSafety() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let sub = tmp.appendingPathComponent("a", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: sub.appendingPathComponent("ok.jsonl"))
        // Create a symlink cycle: a/loop -> tmp
        try FileManager.default.createSymbolicLink(atPath: sub.appendingPathComponent("loop").path, withDestinationPath: tmp.path)

        let hits = FileGlob.expand(tmp.path + "/**/*.jsonl")
        #expect(hits.count == 1)
        #expect(hits.first?.hasSuffix("/a/ok.jsonl") == true)
    }

    @Test("Security: readToken rejects 0644/symlinks and EventProcessor blocks arbitrary transcript paths")
    func securityTokenAndTranscriptValidation() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let tokURL = tmp.appendingPathComponent("token")
        let tokVal = String(repeating: "a", count: 64)
        FileManager.default.createFile(atPath: tokURL.path, contents: Data(tokVal.utf8), attributes: [.posixPermissions: 0o644])
        #expect(LocalIPC.readToken(at: tokURL) == nil) // 0644 rejected

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokURL.path)
        #expect(LocalIPC.readToken(at: tokURL) == tokVal) // 0600 accepted

        let linkURL = tmp.appendingPathComponent("token-link")
        try FileManager.default.createSymbolicLink(atPath: linkURL.path, withDestinationPath: tokURL.path)
        #expect(LocalIPC.readToken(at: linkURL) == nil) // symlink rejected

        // Transcript allowlist rejects /etc/hosts and symlinks
        #expect(EventProcessor.isAllowedTranscriptPath("/etc/hosts") == false)
        let allowedFile = tmp.appendingPathComponent("transcript.jsonl")
        try Data("{}\n".utf8).write(to: allowedFile)
        #expect(EventProcessor.isAllowedTranscriptPath(allowedFile.path) == true)
        let symFile = tmp.appendingPathComponent("transcript-link.jsonl")
        try FileManager.default.createSymbolicLink(atPath: symFile.path, withDestinationPath: allowedFile.path)
        #expect(EventProcessor.isAllowedTranscriptPath(symFile.path) == false)
    }

    @Test("HookInstaller preserves 0600 permissions and refuses malformed hooks schema")
    func hookInstallerPreservesPermissionsAndRejectsBadSchema() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let claudeDir = tmp.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let cfgURL = claudeDir.appendingPathComponent("settings.json")
        FileManager.default.createFile(atPath: cfgURL.path, contents: Data("{\"apiKey\":\"secret\"}\n".utf8), attributes: [.posixPermissions: 0o600])

        let reg = AgentRegistry(userDir: tmp.appendingPathComponent("agents", isDirectory: true))
        let res = try #require(HookInstaller.install(agentID: "claude-code", onlyIfDetected: true, registry: reg, homeDir: tmp, helperPath: "/Users/test/Library/Application Support/NotiHeader/bin/nh"))
        #expect(res.changed == true)
        let perms = (try FileManager.default.attributesOfItem(atPath: cfgURL.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        // Malformed hooks field (array instead of dict) must fail cleanly without overwriting
        try Data("{\"hooks\":[\"legacy\"]}\n".utf8).write(to: cfgURL)
        let badRes = try #require(HookInstaller.install(agentID: "claude-code", onlyIfDetected: true, registry: reg, homeDir: tmp, helperPath: "/Users/test/Library/Application Support/NotiHeader/bin/nh"))
        #expect(badRes.changed == false)
        #expect(badRes.message.contains("安装失败"))
        let preserved = try String(contentsOf: cfgURL, encoding: .utf8)
        #expect(preserved.contains("legacy"))
    }

    @Test("LogWatcher preserves completed before working in same poll window and handles truncation")
    func logWatcherMultiEventAndTruncation() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let logFile = tmp.appendingPathComponent("rollout-2026-12-13T01-00-00-00000002-0000-3000-8000-000000000004.jsonl")
        try Data("{\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\"}}\n".utf8).write(to: logFile)

        var spec = try #require(AgentRegistry.shared.spec("codex"))
        spec.id = "codex-multi-test"
        spec.watch?.glob = [logFile.path]
        let pluginDir = tmp.appendingPathComponent("agents", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        try JSONEncoder().encode(spec).write(to: pluginDir.appendingPathComponent("codex-multi-test.json"))

        let reg = AgentRegistry(userDir: pluginDir)
        let watcher = LogWatcher()
        watcher.seed(registry: reg)

        // Append task_complete followed immediately by task_started in the same poll window
        let fh = try FileHandle(forWritingTo: logFile)
        try fh.seekToEnd()
        fh.write(Data("{\"type\":\"event_msg\",\"payload\":{\"type\":\"task_complete\",\"last_agent_message\":\"第一轮完成\"}}\n".utf8))
        fh.write(Data("{\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\"}}\n".utf8))
        try fh.close()

        let events = watcher.poll(registry: reg)
        #expect(events.count == 2)
        #expect(events[0].kind == .completed)
        #expect(events[0].message == "第一轮完成")
        #expect(events[1].kind == .working)

        // Truncate and write a shorter completed event — must not be skipped!
        try Data("{\"type\":\"event_msg\",\"payload\":{\"type\":\"task_complete\",\"last_agent_message\":\"截断后完成\"}}\n".utf8).write(to: logFile)
        let truncEvents = watcher.poll(registry: reg)
        #expect(truncEvents.count == 1)
        #expect(truncEvents.first?.kind == .completed)
        #expect(truncEvents.first?.message == "截断后完成")
    }

    @Test("UpdateChecker parses web redirect fallback URL when API is rate-limited")
    func updateCheckerWebRedirectFallback() throws {
        let sameURL = try #require(URL(string: "https://github.com/sfqin/notiheader/releases/tag/v0.1.1"))
        let upToDate = UpdateChecker.parseRedirectRelease(finalURL: sameURL, currentVersion: "0.1.1")
        #expect(upToDate == .upToDate(current: "0.1.1", latest: "0.1.1"))

        let newerURL = try #require(URL(string: "https://github.com/sfqin/notiheader/releases/tag/v0.2.0"))
        let avail = UpdateChecker.parseRedirectRelease(finalURL: newerURL, currentVersion: "0.1.1")
        if case .updateAvailable(let info) = avail {
            #expect(info.version == "0.2.0")
            #expect(info.pageURL == newerURL)
        } else {
            Issue.record("Expected .updateAvailable, got \(avail)")
        }
    }

    @Test("ChartSeriesBuilder produces deterministic legend and point order across refreshes")
    func chartSeriesBuilderDeterministicOrder() throws {
        func makeTotals(_ total: Int64) -> TokenTotals {
            var t = TokenTotals()
            t.input = total
            t.total = total
            t.calls = 1
            return t
        }

        let breakdown: [BreakdownRow] = [
            BreakdownRow(key: "/work/code_video", totals: makeTotals(800)),
            BreakdownRow(key: "/work/phone-backstage", totals: makeTotals(600)),
            BreakdownRow(key: "/work/app", totals: makeTotals(400)),
            BreakdownRow(key: "/personal/app", totals: makeTotals(300)),
            BreakdownRow(key: "/work/news", totals: makeTotals(200)),
            BreakdownRow(key: "/work/notiheader", totals: makeTotals(100)),
            BreakdownRow(key: "/work/tail-a", totals: makeTotals(50)),
            BreakdownRow(key: "/work/tail-b", totals: makeTotals(25)),
        ]

        let h0 = Date(timeIntervalSince1970: 1_765_324_800)
        let h1 = h0.addingTimeInterval(3600)

        // Deliberately place lower-ranked projects in the earliest hour and shuffle inputs.
        let baseSeries: [SeriesPoint] = [
            SeriesPoint(bucketStart: h0, key: "/work/tail-b", totals: makeTotals(25)),
            SeriesPoint(bucketStart: h0, key: "/work/notiheader", totals: makeTotals(100)),
            SeriesPoint(bucketStart: h0, key: "/work/news", totals: makeTotals(200)),
            SeriesPoint(bucketStart: h0, key: "/personal/app", totals: makeTotals(300)),
            SeriesPoint(bucketStart: h0, key: "/work/app", totals: makeTotals(400)),
            SeriesPoint(bucketStart: h0, key: "/work/tail-a", totals: makeTotals(50)),
            SeriesPoint(bucketStart: h1, key: "/work/phone-backstage", totals: makeTotals(600)),
            SeriesPoint(bucketStart: h1, key: "/work/code_video", totals: makeTotals(800)),
        ]

        let buildOnce: ([SeriesPoint]) -> ChartSeriesBuilder.Result = { input in
            ChartSeriesBuilder.build(
                breakdown: breakdown,
                rawSeries: input,
                topLimit: 6,
                otherLabel: "其他",
                labelForKey: { EventProcessor.shortProjectName($0) },
                disambiguatedLabelForKey: { key in
                    let url = URL(fileURLWithPath: key)
                    return "\(url.deletingLastPathComponent().lastPathComponent)/\(url.lastPathComponent)"
                }
            )
        }

        let first = buildOnce(baseSeries)
        #expect(first.series.map(\.key) == [
            "/work/code_video",
            "/work/phone-backstage",
            "/work/app",
            "/personal/app",
            "/work/news",
            "/work/notiheader",
            ChartSeriesBuilder.otherKey,
        ])
        // Duplicate short names are disambiguated so Swift Charts domain stays unique.
        #expect(first.series.map(\.label) == [
            "code_video",
            "phone-backstage",
            "work/app",
            "personal/app",
            "news",
            "notiheader",
            "其他",
        ])
        // Points within h0 follow exact breakdown order with "__other__" last.
        let h0Points = first.points.filter { $0.bucket == h0 }
        #expect(h0Points.map(\.seriesKey) == [
            "/work/app",
            "/personal/app",
            "/work/news",
            "/work/notiheader",
            ChartSeriesBuilder.otherKey,
        ])
        #expect(h0Points.last?.tokens == 75)

        // Repeated runs with reversed/shuffled series inputs must produce the exact same result.
        for _ in 0..<25 {
            let next = buildOnce(baseSeries.shuffled())
            #expect(next == first)
        }
    }

    @Test("TokenStore nestedBreakdown groups project models descending with deterministic tie-breaks")
    func tokenStoreNestedProjectModelBreakdown() throws {
        let tmpDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = TokenStore(url: tmpDir.appendingPathComponent("nested.sqlite"))
        let base = Date(timeIntervalSince1970: 1_765_324_800)

        let records: [UsageRecord] = [
            UsageRecord(id: "p1:1", agent: "claude-code", model: "claude-sonnet-4-5", project: "/work/code_video",
                        timestamp: base, input: 100, output: 50, cacheRead: 200, cacheWrite: 0),
            UsageRecord(id: "p1:2", agent: "claude-code", model: "claude-opus-4-6", project: "/work/code_video",
                        timestamp: base.addingTimeInterval(60), input: 500, output: 200, cacheRead: 1000, cacheWrite: 0),
            UsageRecord(id: "p1:3", agent: "claude-code", model: "claude-opus-4-6", project: "/work/code_video",
                        timestamp: base.addingTimeInterval(120), input: 100, output: 100, cacheRead: 100, cacheWrite: 0),
            UsageRecord(id: "p1:4", agent: "codex", model: "alpha-model", project: "/work/code_video",
                        timestamp: base.addingTimeInterval(180), input: 200, output: 150, cacheRead: 0, cacheWrite: 0),
            UsageRecord(id: "p2:1", agent: "antigravity", model: "gemini-2.5-pro", project: "/work/phone-backstage",
                        timestamp: base.addingTimeInterval(240), input: 300, output: 100, cacheRead: 0, cacheWrite: 0),
            // Out-of-range record should not be included
            UsageRecord(id: "old:1", agent: "codex", model: "gpt-old", project: "/work/code_video",
                        timestamp: base.addingTimeInterval(-3600), input: 9999, output: 0, cacheRead: 0, cacheWrite: 0),
            // Empty/unknown project record
            UsageRecord(id: "u:1", agent: "opencode", model: "gpt-5", project: "",
                        timestamp: base.addingTimeInterval(300), input: 40, output: 10, cacheRead: 0, cacheWrite: 0),
        ]
        #expect(store.upsert(records) == records.count)

        let nested = store.nestedBreakdown(
            from: base.addingTimeInterval(-10),
            to: base.addingTimeInterval(3600),
            by: .project,
            then: .model
        )

        let codeVideoModels = try #require(nested["/work/code_video"])
        // claude-opus-4-6 = 2000 (2 calls), alpha-model = 350, claude-sonnet-4-5 = 350 (tie -> alphabetical)
        #expect(codeVideoModels.map(\.key) == ["claude-opus-4-6", "alpha-model", "claude-sonnet-4-5"])
        #expect(codeVideoModels[0].totals.total == 2000)
        #expect(codeVideoModels[0].totals.calls == 2)
        #expect(codeVideoModels[1].totals.total == 350)
        #expect(codeVideoModels[2].totals.total == 350)

        let phoneModels = try #require(nested["/work/phone-backstage"])
        #expect(phoneModels.map(\.key) == ["gemini-2.5-pro"])
        #expect(phoneModels[0].totals.total == 400)

        let unknownModels = try #require(nested[""])
        #expect(unknownModels.map(\.key) == ["gpt-5"])
        #expect(unknownModels[0].totals.total == 50)
    }

    @Test("LaunchContext.preferredHostAppPath skips LSBackgroundOnly CLI wrapper bundles")
    func launchContextSkipsBackgroundOnlyWrapperApps() throws {
        let tmpDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let fm = FileManager.default
        let claudeApp = tmpDir.appendingPathComponent("claude.app", isDirectory: true)
        let claudeContents = claudeApp.appendingPathComponent("Contents", isDirectory: true)
        try fm.createDirectory(at: claudeContents.appendingPathComponent("MacOS", isDirectory: true), withIntermediateDirectories: true)
        let claudePlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
            <key>CFBundleIdentifier</key><string>com.anthropic.claude-code</string>
            <key>LSBackgroundOnly</key><true/>
        </dict></plist>
        """
        try Data(claudePlist.utf8).write(to: claudeContents.appendingPathComponent("Info.plist"))

        let orcaApp = tmpDir.appendingPathComponent("Orca.app", isDirectory: true)
        let orcaContents = orcaApp.appendingPathComponent("Contents", isDirectory: true)
        try fm.createDirectory(at: orcaContents.appendingPathComponent("MacOS", isDirectory: true), withIntermediateDirectories: true)
        let orcaPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
            <key>CFBundleIdentifier</key><string>com.stablyai.orca</string>
        </dict></plist>
        """
        try Data(orcaPlist.utf8).write(to: orcaContents.appendingPathComponent("Info.plist"))

        var ctx = LaunchContext()
        ctx.ancestry = [
            ProcInfo(pid: 100, ppid: 90, name: "claude", path: claudeApp.appendingPathComponent("Contents/MacOS/claude").path),
            ProcInfo(pid: 90, ppid: 1, name: "orca-provider-exec", path: orcaApp.appendingPathComponent("Contents/MacOS/orca-provider-exec").path),
        ]

        #expect(LaunchContext.isNonHostAppBundle(at: claudeApp.path) == true)
        #expect(LaunchContext.isNonHostAppBundle(at: orcaApp.path) == false)
        #expect(ctx.hostAppPaths == [claudeApp.path, orcaApp.path])
        #expect(ctx.preferredHostAppPath == orcaApp.path)
    }

    @Test("Paths isolates Dev mode directory and port from Production")
    func pathsDevModeIsolation() throws {
        let base = URL(fileURLWithPath: "/Users/test/Library/Application Support", isDirectory: true)

        // Release production build without env overrides -> NotiHeader & 47321
        #expect(Paths.resolveDevMode(environment: [:], infoDictionary: ["CFBundleIdentifier": "io.notiheader.app"], isDebugBuild: false) == false)
        #expect(Paths.resolveAppSupportDirectory(environment: [:], infoDictionary: ["CFBundleIdentifier": "io.notiheader.app"], isDebugBuild: false, baseAppSupport: base).path == "/Users/test/Library/Application Support/NotiHeader")
        #expect(Paths.resolveDefaultPort(environment: [:], infoDictionary: ["CFBundleIdentifier": "io.notiheader.app"], isDebugBuild: false) == 47321)

        // Debug build defaults to isolated Dev mode -> NotiHeader-Dev & 47322
        #expect(Paths.resolveDevMode(environment: [:], infoDictionary: nil, isDebugBuild: true) == true)
        #expect(Paths.resolveAppSupportDirectory(environment: [:], infoDictionary: nil, isDebugBuild: true, baseAppSupport: base).path == "/Users/test/Library/Application Support/NotiHeader-Dev")
        #expect(Paths.resolveDefaultPort(environment: [:], infoDictionary: nil, isDebugBuild: true) == 47322)

        // Dev bundle Info.plist triggers Dev mode even in Release builds
        #expect(Paths.resolveDevMode(environment: [:], infoDictionary: ["CFBundleIdentifier": "io.notiheader.app.dev"], isDebugBuild: false) == true)
        #expect(Paths.resolveDevMode(environment: [:], infoDictionary: ["NotiHeaderDevMode": true], isDebugBuild: false) == true)

        // Explicit NOTIHEADER_DEV=1 / NOTIHEADER_DEV=0 overrides
        #expect(Paths.resolveDevMode(environment: ["NOTIHEADER_DEV": "1"], infoDictionary: nil, isDebugBuild: false) == true)
        #expect(Paths.resolveDevMode(environment: ["NOTIHEADER_DEV": "0"], infoDictionary: nil, isDebugBuild: true) == false)

        // Custom NOTIHEADER_DATA_DIR implies Dev mode and overrides directory path
        let customDir = Paths.resolveAppSupportDirectory(
            environment: ["NOTIHEADER_DATA_DIR": "/tmp/notiheader-sandbox"],
            infoDictionary: nil,
            isDebugBuild: false,
            baseAppSupport: base
        )
        #expect(customDir.path == "/tmp/notiheader-sandbox")
        #expect(Paths.resolveDevMode(environment: ["NOTIHEADER_DATA_DIR": "/tmp/notiheader-sandbox"], infoDictionary: nil, isDebugBuild: false) == true)
    }
}
