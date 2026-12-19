import Foundation
import Testing
@testable import NotiCore

struct NativeFocusRoutingTests {
    let id = "00000000-0000-4000-8000-000000000abc"
    let codex = "com.openai.codex", wb = "com.tencent.workbuddy.mac", it = "com.googlecode.iterm2"
    private func url(_ agent: String, _ target: String, _ id: String?, in ctx: LaunchContext, exists: Bool = true) -> URL? {
        LaunchRouting.nativeURL(agent: agent, target: target, id: id, context: ctx,
                                hostBundle: ctx.bundleID, localSession: { _, _ in exists },
                                existingPanel: { _ in exists })
    }
    @Test func desktopOnlyUsesFixedAppAndExistingLocalSession() {
        var c = LaunchContext(); c.bundleID = codex
        #expect(url("codex", codex, id, in: c)?.absoluteString == "codex://threads/" + id)
        #expect(url("codex", wb, id, in: c) == nil)
        #expect(url("workbuddy", codex, id, in: c) == nil)
        #expect(url("codex", codex, nil, in: c) == nil)
        #expect(url("codex", codex, id, in: c, exists: false) == nil)
        #expect(url("codex", codex, id + "/new?x=1", in: c) == nil)
        c.bundleID = "com.openai.chat"; #expect(url("codex", codex, id, in: c) == nil)
        c.bundleID = wb; #expect(url("workbuddy", wb, id, in: c)?.absoluteString == "workbuddy://chat/" + id)
        c.tty = "/dev/ttys099"; #expect(url("workbuddy", wb, id, in: c) == nil)
    }
    @Test func knownPanelOnlyNeverShellOrAnotherHost() {
        var c = LaunchContext(); c.bundleID = it; c.termProgram = "iTerm.app"
        c.tty = "/dev/ttys099"; c.itermSessionID = "w1t2p3:" + id
        let good = url("codex", it, id, in: c)
        #expect(good?.absoluteString == "iterm2:reveal?sessionid=w1t2p3%3A" + id)
        #expect(url("codex", it, id, in: c, exists: false) == nil)
        #expect(url("codex", wb, id, in: c) == nil)
        c.termProgram = "Apple_Terminal"; #expect(url("codex", it, id, in: c) == nil)
        c.termProgram = "iTerm.app"; c.tmuxPane = "%1"; #expect(url("codex", it, id, in: c) == nil)
        c.tmuxPane = nil; c.itermSessionID = "w0t0p0:" + id + "&c=ignored"; #expect(url("codex", it, id, in: c) == nil)
        c.itermSessionID = id; #expect(url("codex", it, id, in: c) == nil)
    }
    @Test func refusesUnsafeActionEvenForDeclaredScheme() throws {
        for s in ["codex://other/" + id, "workbuddy://chat/" + id + "?other=1", "iterm2:/command?c=noop"] {
            let u = try #require(URL(string: s)); #expect(!LaunchRouting.canOpenSessionURL(u, declaredSchemes: [u.scheme!]))
        }
    }
    @Test func oldBuild16SwitchesAreNotASecondPermissionOrRewritten() throws {
        // Empty and selected build 16 switches must be ignored, whether a grant exists or not.
        for old in ["{}", #"{"sidebarEnhancements":[],"soundEnabled":false}"#,
                    #"{"sidebarEnhancements":["com.google.antigravity","com.example.other"],"soundEnabled":false}"#] {
            let c = try JSONDecoder().decode(AppConfig.self, from: Data(old.utf8))
            let encoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(c)) as? [String:Any])
            #expect(encoded["sidebarEnhancements"] == nil)
            if old.contains("soundEnabled") { #expect(!c.soundEnabled) }
        }
    }
}

import SQLite3
extension NativeFocusRoutingTests {
    @Test func sidebarDoesNotGuess() {
        #expect(LaunchRouting.exactSidebarTitle("验证  A", "验证 A"))
        #expect(!LaunchRouting.exactSidebarTitle("验证 A 补充", "验证 A"))
        #expect(!LaunchRouting.exactSidebarTitle("验证…", "验证结果 A"))
        #expect(!LaunchRouting.exactSidebarTitle("…", "…"))
        #expect(!LaunchRouting.exactSidebarTitle("", ""))
    }
    @Test func localMetadataRejectsArchivedWrongOwnerWrongSpaceAndCLI() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("qa.db").path
        var db: OpaquePointer?; try #require(sqlite3_open(path,&db) == SQLITE_OK); defer { sqlite3_close(db) }
        func exec(_ s: String) throws { try #require(sqlite3_exec(db,s,nil,nil,nil) == SQLITE_OK) }
        try exec("CREATE TABLE threads(id,archived,source,originator,creator_account_id,creator_user_id); CREATE TABLE sessions(id,deleted_at,transport,user_id,space_id)")
        try exec("INSERT INTO threads VALUES('\(id)',0,'vscode','Codex Desktop','qa-account','qa-user'); INSERT INTO sessions VALUES('\(id)',NULL,'local','qa-user',NULL)")
        var c = LaunchContext()
        func exists(_ a: String) -> Bool { LaunchRouting.localSessionExists(agent: a, id: id, context: c, dbPath: path) }
        #expect(exists("codex")); #expect(exists("workbuddy"))
        c.userScope = "other"; #expect(!exists("workbuddy")); #expect(!exists("codex")); c.userScope = nil
        c.accountScope = "other"; #expect(!exists("codex")); c.accountScope = nil
        try exec("UPDATE threads SET archived=1"); #expect(!exists("codex"))
        try exec("UPDATE threads SET archived=0,source='cli'"); #expect(!exists("codex"))
        try exec("UPDATE threads SET source='vscode',originator='generic Work'"); #expect(!exists("codex"))
        try exec("UPDATE sessions SET space_id='team'"); #expect(!exists("workbuddy"))
        c.spaceScope = "team"; #expect(exists("workbuddy")); c.spaceScope = nil
        try exec("UPDATE sessions SET space_id=NULL,deleted_at=42"); #expect(!exists("workbuddy"))
        try exec("UPDATE sessions SET deleted_at=NULL,transport='remote'"); #expect(!exists("workbuddy"))
        try exec("UPDATE sessions SET transport='local'; INSERT INTO sessions VALUES('other',NULL,'local','other-user',NULL)")
        #expect(!exists("workbuddy"))
        try exec("UPDATE threads SET originator='Codex Desktop'; INSERT INTO threads VALUES('other',0,'vscode','Codex Desktop','another','another')")
        #expect(!exists("codex"))
    }
    @Test func remoteOrOtherBundleIsNeverInferredAsLocal() {
        var c = LaunchContext(); c.remoteOrigin = true
        #expect(url("codex", codex, id, in: c) == nil); c.remoteOrigin = false; c.bundleID = wb
        #expect(LaunchRouting.nativeURL(agent: "workbuddy", target: wb, id: id, context:c, hostBundle: "com.example.other",
                                         localSession: { _,_ in true }, existingPanel: {_ in true}) == nil)
    }
}
