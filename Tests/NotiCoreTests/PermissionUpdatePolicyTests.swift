import Foundation
import Testing
@testable import NotiCore

struct PermissionUpdatePolicyTests {
    @Test func sessionURLRequiresExplicitSchemeOfTarget() throws {
        let valid = try #require(URL(string: "codex://threads/00000000-0000-4000-8000-000000000001"))
        let wrong = try #require(URL(string: "orca://threads/synthetic"))
        let settings = try #require(URL(string: "x-apple.systempreferences:com.apple.preference.security"))
        let web = try #require(URL(string: "https://example.com/threads/synthetic"))
        #expect(LaunchRouting.canOpenSessionURL(valid, declaredSchemes: ["CoDeX"]))
        #expect(!LaunchRouting.canOpenSessionURL(valid, declaredSchemes: []))
        #expect(!LaunchRouting.canOpenSessionURL(wrong, declaredSchemes: ["codex"]))
        #expect(!LaunchRouting.canOpenSessionURL(settings, declaredSchemes: ["x-apple.systempreferences"]))
        #expect(!LaunchRouting.canOpenSessionURL(web, declaredSchemes: ["https"]))
    }

    @Test func updateMetadataMustBelongToConfiguredRepository() throws {
        let tag = "v1.2.0"
        let page = "https://github.com/alice/notiheader/releases/tag/" + tag
        let valid = "https://github.com/alice/notiheader/releases/download/" + tag + "/NotiHeader-v1.2.0-macos-universal.zip"
        for bad in ["https://example.com/notiheader/releases/tag/" + tag,
                    "https://github.com.evil/alice/notiheader/releases/tag/" + tag,
                    "http://github.com/alice/notiheader/releases/tag/" + tag,
                    "https://github.com/mallory/notiheader/releases/tag/" + tag,
                    "https://github.com/alice/notiheader/releases/tag/v1.3.0",
                    "https://user@github.com/alice/notiheader/releases/tag/" + tag] {
            let payload = try JSONSerialization.data(withJSONObject: ["tag_name": tag, "html_url": bad])
            guard case .failed = UpdateChecker.parseRelease(data: payload, currentVersion: "1.0.0", expectedRepo: "alice/notiheader") else {
                Issue.record("Unsafe release page accepted"); continue
            }
        }
        let payload = try JSONSerialization.data(withJSONObject: [
            "tag_name": tag, "html_url": page,
            "assets": [
                ["name": "unsafe.dmg", "browser_download_url": "https://example.com/unsafe.dmg"],
                ["name": "NotiHeader-v1.2.0-macos-universal.zip", "browser_download_url": valid]
            ]
        ])
        if case .updateAvailable(let info) = UpdateChecker.parseRelease(data: payload, currentVersion: "1.0.0", expectedRepo: "alice/notiheader") {
            #expect(info.pageURL.absoluteString == page)
            #expect(info.downloadURL?.absoluteString == valid)
        } else { Issue.record("Expected valid read-only metadata") }
    }

    @Test func redirectRefusesOtherReposAndRepoTraversal() throws {
        #expect(!UpdateChecker.isValidRepo("alice/.."))
        #expect(!UpdateChecker.isValidRepo("../notiheader"))
        let other = try #require(URL(string: "https://github.com/other/notiheader/releases/tag/v2.0.0"))
        guard case .failed = UpdateChecker.parseRedirectRelease(finalURL: other, currentVersion: "1.0.0", expectedRepo: "alice/notiheader") else {
            Issue.record("Other repository accepted"); return
        }
    }
}
