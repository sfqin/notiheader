import Foundation
import Testing
import NotiCore

@Suite struct OrcaRoutingTests {
    @Test func acceptsOnlyLocalRuntimeHandle() {
        let id = "term_12345678-1234-1234-1234-123456789abc"
        #expect(ProcessTree.orcaTerminalHandle(in: ["ORCA_TERMINAL_HANDLE": id]) == id)
        #expect(ProcessTree.orcaTerminalHandle(in: ["ORCA_TERMINAL_HANDLE": id, "ORCA_ENVIRONMENT": "paired"]) == nil)
        #expect(ProcessTree.orcaTerminalHandle(in: ["ORCA_TERMINAL_HANDLE": id, "SSH_TTY": "x"]) == nil)
        #expect(ProcessTree.orcaTerminalHandle(in: ["ORCA_TERMINAL_HANDLE": "--help"]) == nil)
    }

    @Test func envelopeRoundTrip() throws {
        var context = LaunchContext()
        context.orcaTerminalHandle = "term_12345678-1234-1234-1234-123456789abc"
        context.orcaSessionID = "49a4171a-1c5b-45f9-a4b5-1f910c12db84"
        let event = HookEnvelope(agent: "shell", event: "manual", context: context)
        let data = try JSONEncoder().encode(event)
        let decoded = try JSONDecoder().decode(HookEnvelope.self, from: data)
        #expect(decoded.context.orcaTerminalHandle == context.orcaTerminalHandle)
        #expect(decoded.context.orcaSessionID == context.orcaSessionID)
    }

    @Test func acceptsOnlyLocalSessionID() {
        let id = "49a4171a-1c5b-45f9-a4b5-1f910c12db84"
        // Orca sets these to empty strings for local chats.
        let local = ["ORCA_AGENT_SESSION_ID": id, "ORCA_PAIRING_CODE": "", "ORCA_ENVIRONMENT": ""]
        #expect(ProcessTree.orcaSessionID(in: local) == id)
        #expect(ProcessTree.orcaSessionID(in: ["ORCA_AGENT_SESSION_ID": id.uppercased()]) == id)
        #expect(ProcessTree.orcaSessionID(in: local.merging(["ORCA_PAIRING_CODE": "x"]) { $1 }) == nil)
        #expect(ProcessTree.orcaSessionID(in: local.merging(["ORCA_ENVIRONMENT": "paired"]) { $1 }) == nil)
        #expect(ProcessTree.orcaSessionID(in: local.merging(["SSH_CONNECTION": "x"]) { $1 }) == nil)
        #expect(ProcessTree.orcaSessionID(in: ["ORCA_AGENT_SESSION_ID": "--help"]) == nil)
    }

    @Test func opensChatByWorkspaceKind() {
        let id = "49a4171a-1c5b-45f9-a4b5-1f910c12db84"
        func located(_ worktree: String, workspace: String = "bot", kind: String = "chat", host: String = "local", session: String? = nil) -> Data {
            Data("""
            {"ok":true,"result":{"places":[{"orcaSessionId":"\(session ?? id)","kind":"\(kind)","worktreeId":"\(worktree)","hostId":"\(host)","workspace":"\(workspace)"}]}}
            """.utf8)
        }
        func open(_ data: Data) -> [String]? { OrcaRouting.openArguments(sessionID: id, located: data) }
        #expect(open(located("r1::/tmp/repo")) ==
            ["worktree", "activate", "--worktree", "id:r1::/tmp/repo", "--environment", "local", "--json"])
        #expect(open(located("folder:f1", workspace: "视频机器人")) ==
            ["bot", "chats", "open", id, "--bot", "视频机器人", "--focus", "--environment", "local", "--json"])
        #expect(open(located("folder:f1", workspace: "--help")) == nil)
        #expect(open(located("r1::/tmp/repo", kind: "terminal")) == nil)
        #expect(open(located("r1::/tmp/repo", host: "ssh:x")) == nil)
        #expect(open(located("r1::/tmp/repo", session: "00000000-0000-4000-8000-000000000000")) == nil)
        #expect(open(Data(#"{"ok":true,"result":{"places":[]}}"#.utf8)) == nil)
        #expect(open(Data(#"{"ok":false,"error":{"code":"agent_unknown"}}"#.utf8)) == nil)
    }

    @Test func selectsTabOnlyInRepoWorkspaces() {
        let id = "49a4171a-1c5b-45f9-a4b5-1f910c12db84"
        func title(_ worktree: String, _ field: String) -> String? {
            OrcaRouting.tabTitle(sessionID: id, located: Data("""
            {"ok":true,"result":{"places":[{"orcaSessionId":"\(id)","kind":"chat","worktreeId":"\(worktree)","hostId":"local"\(field)}]}}
            """.utf8))
        }
        #expect(title("r1::/tmp/repo", #","title":"money-ep2""#) == "money-ep2")
        #expect(title("folder:f1", #","title":"money-ep2""#) == nil)
        #expect(title("r1::/tmp/repo", "") == nil)
        #expect(title("r1::/tmp/repo", #","title":"""#) == nil)
    }

    @Test func matchesTabByWholeTitleInAnyLanguage() {
        func tab(_ name: String, _ title: String = "money-ep2") -> Bool { OrcaRouting.isTab(named: name, titled: title) }
        for name in ["money-ep2 关闭选项卡 money-ep2", "工作中 money-ep2 关闭选项卡 money-ep2", "Working money-ep2 Close tab money-ep2",
                     "money-ep2 タブ money-ep2 を閉じる", "money-ep2 Tab money-ep2 schließen", "money-ep2 money-ep2 sekmesini kapat"] {
            #expect(tab(name))
        }
        #expect(tab("NH Orca  QA A 关闭选项卡 NH Orca QA A", "NH Orca QA A"))
        #expect(!tab("phone-backstage 关闭选项卡 phone-backstage"))
        #expect(!tab("money-ep20 关闭选项卡 money-ep20"))
        #expect(!tab("old-money-ep2 关闭选项卡 old-money-ep2"))
        #expect(!tab("关闭选项卡 money-ep2"))
        #expect(!tab("money-ep2", ""))
        #expect(!tab("money-ep2", "   "))
    }
}
