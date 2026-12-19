import Foundation
import Testing
@testable import NotiCore

struct UniversalReleaseTests {
    private func check(_ names: [String]) throws -> ReleaseInfo {
        let base = "https://github.com/example/notiheader/releases/"
        let tag = "v1.2.3"
        let payload = try JSONSerialization.data(withJSONObject: [
            "tag_name": tag, "html_url": base + "tag/" + tag,
            "assets": names.map { ["name": $0, "browser_download_url": base + "download/" + tag + "/" + $0] }
        ])
        guard case .updateAvailable(let info) = UpdateChecker.parseRelease(data: payload, currentVersion: "1.2.2", expectedRepo: "example/notiheader") else {
            throw NSError(domain: "ReleaseFixture", code: 1)
        }
        return info
    }

    @Test func selectsCanonicalUniversalRegardlessOfListOrder() throws {
        let pkg = "NotiHeader-v1.2.3-macos-universal.zip"
        let others = ["NotiHeader-v1.2.3-macos-x86_64.dmg", "NotiHeader-v1.2.3-macos-arm64.zip"]
        #expect(try check(others + [pkg]).downloadURL?.lastPathComponent == pkg)
        #expect(try check([pkg] + others).downloadURL?.lastPathComponent == pkg)
    }

    @Test func fallsBackToReleasePageWhenUniversalIsAbsentOrAmbiguous() throws {
        for files in [["NotiHeader-v1.2.3-macos-x86_64.zip"], ["NotiHeader-v1.2.3-macos-arm64.zip"],
                      ["NotiHeader-v1.2.2-macos-universal.zip"], ["NotiHeader.zip"], ["Tools-v1.2.3-macos-universal.zip"]] {
            let info = try check(files)
            #expect(info.downloadURL == nil)
            #expect(info.pageURL.lastPathComponent == "v1.2.3")
        }
    }
}
