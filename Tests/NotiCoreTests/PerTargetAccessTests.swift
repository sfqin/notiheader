import Foundation
import Testing
@testable import NotiCore

struct PerTargetAccessTests {
    private static let id = "qa-01"
    @Test func exactlyThreeTargetsCanUseTheirOwnGrant() {
        #expect(Set(SidebarTarget.allCases.map(\.rawValue)) == Set(["com.google.antigravity", "com.alibaba.tongyi", "com.work.pc.doubao"]))
        for t in SidebarTarget.allCases {
            var seen: [SidebarTarget] = []
            #expect(SidebarTarget.eligible(agent: t.agentID, target: t.rawValue, sessionID: Self.id,
                                         context: LaunchContext(), hostBundle: nil, knownTerminalHost: false,
                                         registeredBundles: [t.rawValue], probe: { seen.append($0); return $0 == t }) == t)
            #expect(seen == [t])
        }
    }
    @Test func grantIsLiveAndUnknownOrRevokedMeansActivateOnly() {
        for t in SidebarTarget.allCases {
            var state: Bool? = true
            func click() -> SidebarTarget? {
                SidebarTarget.eligible(agent: t.agentID, target: t.rawValue, sessionID: Self.id,
                                       context: LaunchContext(), hostBundle: t.rawValue, knownTerminalHost: false,
                                       registeredBundles: [t.rawValue], probe: { _ in state })
            }
            #expect(click() == t); state = false; #expect(click() == nil)
            state = nil; #expect(click() == nil); state = true; #expect(click() == t)
        }
    }
    @Test func invalidOriginsDoNotEvenProbe() {
        let t = SidebarTarget.antigravity
        var count = 0
        func route(_ agent: String = "antigravity", _ bundle: String? = "com.google.antigravity", _ id: String? = "qa-01",
                   context c: LaunchContext = .init(), host: String? = nil, terminal: Bool = false, known: [String]? = nil) -> SidebarTarget? {
            SidebarTarget.eligible(agent: agent, target: bundle, sessionID: id, context: c, hostBundle: host, knownTerminalHost: terminal,
                                   registeredBundles: known ?? [t.rawValue], probe: { _ in count += 1; return true })
        }
        #expect(route("qwen") == nil); #expect(route("doubao", "com.bot.pc.doubao", known: ["com.bot.pc.doubao"]) == nil)
        #expect(route("codex", LaunchRouting.codex, known: [LaunchRouting.codex]) == nil)
        #expect(route(terminal: true) == nil); #expect(route(host: "com.example.wrong") == nil); #expect(route(known: []) == nil)
        for id: String? in [nil, "", "../other", "abc\n", String(repeating:"x", count:129)] {
            #expect(route(t.agentID, t.rawValue, id) == nil)
        }
        var c = LaunchContext(); c.bundleID = "com.example.other"; #expect(route(context:c) == nil)
        c = LaunchContext(); c.tty = "/dev/ttys001"; #expect(route(context:c) == nil)
        c = LaunchContext(); c.remoteOrigin = true; #expect(route(context:c) == nil)
        c = LaunchContext(); c.tmuxPane = "%2"; #expect(route(context:c) == nil)
        c = LaunchContext(); c.itermSessionID = "stale"; #expect(route(context:c) == nil)
        #expect(count == 0)
    }
}
