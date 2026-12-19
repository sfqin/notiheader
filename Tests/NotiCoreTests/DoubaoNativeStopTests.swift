import Foundation
import Testing
@testable import NotiCore

struct DoubaoNativeStopTests {
    @Test func freshKnownTurnOnly() throws {
        let now = Date()
        let s = "12345678901234567"
        let ev = try #require(DoubaoNativeStop.make(session:s,turn:"turn-1",timestamp:now))
        #expect(ev.message == "豆包工作已结束，请查看结果")
        #expect(ev.sessionID == s)
        #expect(DoubaoNativeStop.make(session:s,turn:nil) == nil)
        #expect(DoubaoNativeStop.make(session:"https://bad.invalid/",turn:"1") == nil)
        #expect(DoubaoNativeStop.key(for:ev,now:now.addingTimeInterval(91)) == nil)
        #expect(DoubaoNativeStop.key(for:ev,now:now) != nil)
    }

    @Test("Legacy Doubao start, response, cancellation and untyped hooks never drive alerts")
    func noLegacyLifecycleOnAnyBuild() {
        for available in [true, false] {
            for (event, kind): (String, EventKind?) in [
                ("watch", .working), ("watch", .completed), ("watch", .cancelled), ("ordinaryHook", nil),
                ("wrapper", .attention),
            ] {
                let old = HookEnvelope(agent:"doubao", event:event, kind:kind, context:LaunchContext())
                #expect(!DoubaoNativeStop.acceptsForAlert(old, officialAvailable:available, doubaoMuted:false))
            }
        }
    }

    @Test("Built-in Doubao keeps app identity without watching old trajectory data")
    func officialOnlyBuiltinConfiguration() throws {
        let specs = try BuiltinAgents.json.map { try JSONDecoder().decode(AgentSpec.self, from:Data($0.utf8)) }
        let spec = try #require(specs.first { $0.id == "doubao" })
        #expect(spec.watch == nil)
        #expect(spec.bundleIDs?.contains("com.work.pc.doubao") == true)
    }

    @Test("Valid Stop has no legacy-toggle dependency, respects source mute, and is unavailable on unsupported builds")
    func officialRoutingAndSourceMute() throws {
        // These events are synthetic. The actual IPC origin check is separate.
        let env = try #require(DoubaoNativeStop.make(session:"12345678901234567",turn:"1"))
        #expect(DoubaoNativeStop.acceptsForAlert(env, officialAvailable:true, doubaoMuted:false))
        #expect(!DoubaoNativeStop.acceptsForAlert(env, officialAvailable:true, doubaoMuted:true))
        #expect(!DoubaoNativeStop.acceptsForAlert(env, officialAvailable:false, doubaoMuted:false))
        var misplaced = env
        misplaced.agent = "codex"
        #expect(!DoubaoNativeStop.acceptsForAlert(misplaced, officialAvailable:true, doubaoMuted:false))
        let other = HookEnvelope(agent:"qwen",event:"watch",kind:.working,context:LaunchContext())
        #expect(DoubaoNativeStop.acceptsForAlert(other, officialAvailable:false, doubaoMuted:true))
    }

    @Test func exactAuthoritativeIDAndSourceGuards() {
        let doc = "chrome://doubaowork-chat/chat/12345678901234567"
        let sid = "12345678901234568"
        let u = "chrome://doubaowork-chat/chat/" + sid
        #expect(SidebarEvidence.row(.doubao,role:"AXLink",names:[],title:"",rowURL:u,document:doc,sessionID:sid))
        #expect(!SidebarEvidence.row(.doubao,role:"AXLink",names:[],title:"",rowURL:u+"?action=share",document:doc,sessionID:sid))
        #expect(!SidebarEvidence.row(.doubao,role:"AXLink",names:[],title:"",rowURL:doc,document:doc,sessionID:sid))
        #expect(!SidebarEvidence.row(.doubao,role:"AXButton",names:[],title:"",rowURL:u,document:doc,sessionID:sid))
        #expect(!SidebarEvidence.row(.doubao,role:"AXLink",names:[],title:"",rowURL:u,document:"https://example.invalid",sessionID:sid))
        #expect(!DoubaoStopOrigin.verify(1,fingerprint:nil))
    }

    @Test func claimAcrossRestartAndSeparateTurns() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let url = dir.appendingPathComponent("usage.sqlite")
        let s = "12345678901234567"
        let a = try #require(DoubaoNativeStop.make(session:s,turn:"1"))
        let b = try #require(DoubaoNativeStop.make(session:s,turn:"2"))
        let k1 = try #require(DoubaoNativeStop.key(for:a,now:Date()))
        let k2 = try #require(DoubaoNativeStop.key(for:b,now:Date()))
        #expect(k1 != k2)
        let store = TokenStore(url:url)
        #expect(store.claimDoubaoStop(k1))
        #expect(!store.claimDoubaoStop(k1))
        let second = TokenStore(url:url)
        #expect(!second.claimDoubaoStop(k1))
        #expect(second.claimDoubaoStop(k2))
        #expect(!second.claimDoubaoStop("invalid"))
    }
}
