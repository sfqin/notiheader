import Foundation

public struct ReleaseInfo: Sendable, Equatable {
    public var version: String
    public var title: String
    public var notes: String
    public var pageURL: URL
    public var downloadURL: URL?
    public var publishedAt: String?

    public init(version: String, title: String, notes: String, pageURL: URL, downloadURL: URL? = nil, publishedAt: String? = nil) {
        self.version = version
        self.title = title
        self.notes = notes
        self.pageURL = pageURL
        self.downloadURL = downloadURL
        self.publishedAt = publishedAt
    }
}

public enum UpdateCheckResult: Sendable, Equatable {
    case upToDate(current: String, latest: String)
    case updateAvailable(ReleaseInfo)
    case unconfigured
    case failed(String)
}

/// Zero-dependency update checker backed by the GitHub Releases API.
public enum UpdateChecker {
    public static var currentVersion: String {
        if let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String, !v.isEmpty {
            return v
        }
        return "0.1.26"
    }

    /// Default official GitHub repository used when neither user config nor Info.plist overrides it.
    public static let defaultRepo = "sfqin/notiheader"

    /// Optional repository baked into Info.plist at build time (e.g. "owner/notiheader").
    public static var bundledRepo: String {
        (Bundle.main.infoDictionary?["NotiHeaderGitHubRepo"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func resolvedRepo(configRepo: String) -> String {
        let trimmed = configRepo.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if !bundledRepo.isEmpty { return bundledRepo }
        return defaultRepo
    }

    public static func isValidRepo(_ repo: String) -> Bool {
        repo.range(of: #"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil
            && !repo.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
    }

    private static func releasePath(_ url: URL, expectedRepo: String?) -> [String]? {
        guard url.scheme?.lowercased() == "https", url.host?.lowercased() == "github.com",
              url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil else { return nil }
        let parts = Array(url.pathComponents.dropFirst())
        guard parts.count >= 3, parts[2] == "releases" else { return nil }
        let candidateRepo = parts[0] + "/" + parts[1]
        guard isValidRepo(candidateRepo),
              expectedRepo.map({ $0.caseInsensitiveCompare(candidateRepo) == .orderedSame }) ?? true else { return nil }
        return parts
    }

    private static func isVersionTag(_ tag: String) -> Bool {
        tag.range(of: #"^[vV]?[0-9]+(?:\.[0-9]+){1,2}(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$"#, options: .regularExpression) != nil
    }

    /// Compares two semantic version strings (e.g. "v0.2.0" vs "0.1.9", "1.0.0" vs "1.0.0-beta.1").
    public static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = parseSemver(lhs)
        let b = parseSemver(rhs)
        let count = max(a.core.count, b.core.count)
        for i in 0..<count {
            let av = i < a.core.count ? a.core[i] : 0
            let bv = i < b.core.count ? b.core[i] : 0
            if av < bv { return .orderedAscending }
            if av > bv { return .orderedDescending }
        }
        // Stable release > pre-release (e.g. 1.0.0 > 1.0.0-beta.1)
        switch (a.prerelease, b.prerelease) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedDescending
        case (_, nil): return .orderedAscending
        case (let ap?, let bp?): return ap.compare(bp, options: .numeric)
        }
    }

    private static func parseSemver(_ raw: String) -> (core: [Int], prerelease: String?) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") { s = String(s.dropFirst()) }
        if let plus = s.firstIndex(of: "+") { s = String(s[..<plus]) }
        let parts = s.split(separator: "-", maxSplits: 1)
        let coreStr = String(parts.first ?? "")
        let pre = parts.count > 1 ? String(parts[1]) : nil
        let core = coreStr.split(separator: ".").map { Int($0) ?? 0 }
        return (core.isEmpty ? [0] : core, pre)
    }

    /// Parses a GitHub `/releases/latest` JSON payload and compares it against `currentVersion`.
    public static func parseRelease(data: Data, currentVersion: String, expectedRepo: String? = nil) -> UpdateCheckResult {
        guard let json = JSONValue.parse(data) else {
            return .failed("无法解析更新信息")
        }
        guard let rawTag = json.string(at: "tag_name"), isVersionTag(rawTag),
              let htmlStr = json.string(at: "html_url"), let pageURL = URL(string: htmlStr),
              let page = releasePath(pageURL, expectedRepo: expectedRepo),
              page.count == 5, page[3] == "tag", page[4] == rawTag else {
            if let msg = json.string(at: "message"), !msg.isEmpty {
                return .failed("GitHub API 返回：\(msg)")
            }
            return .failed("未找到有效的 Release 版本信息")
        }

        let cleanLatest = rawTag.hasPrefix("v") || rawTag.hasPrefix("V") ? String(rawTag.dropFirst()) : rawTag
        let cleanCurrent = currentVersion.hasPrefix("v") || currentVersion.hasPrefix("V") ? String(currentVersion.dropFirst()) : currentVersion

        if compareVersions(cleanLatest, cleanCurrent) != .orderedDescending {
            return .upToDate(current: cleanCurrent, latest: cleanLatest)
        }

        // Only the canonical, version-matched Universal ZIP is safe for all supported Macs.
        // For older releases and third-party naming, open the verified release page instead.
        let universalName = "NotiHeader-\(rawTag)-macos-universal.zip"
        var universalURL: URL?
        if case .array(let assets) = json["assets"] {
            for asset in assets {
                guard let name = asset.string(at: "name"),
                      let dl = asset.string(at: "browser_download_url"), let url = URL(string: dl),
                      let path = releasePath(url, expectedRepo: page[0] + "/" + page[1]),
                      path.count == 6, path[3] == "download", path[4] == rawTag, path[5] == name else { continue }
                if name == universalName { universalURL = url; break }
            }
        }

        let title = json.string(at: "name").flatMap { $0.isEmpty ? nil : $0 } ?? "v\(cleanLatest)"
        let notes = (json.string(at: "body") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let published = json.string(at: "published_at")
        return .updateAvailable(ReleaseInfo(
            version: cleanLatest,
            title: title,
            notes: notes,
            pageURL: pageURL,
            downloadURL: universalURL,
            publishedAt: published
        ))
    }

    /// Queries GitHub Releases for the latest release of `repo` ("owner/repo").
    public static func check(repo rawRepo: String, currentVersion: String = currentVersion) async -> UpdateCheckResult {
        let repo = rawRepo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !repo.isEmpty else { return .unconfigured }
        guard isValidRepo(repo) else { return .failed("仓库格式无效，请使用 owner/repo 格式") }
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            return .failed("无效的检查更新地址")
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 15
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("NotiHeader/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if status == 404 {
                return .failed("仓库 \(repo) 尚未发布任何 Release")
            }
            if status == 403 || status == 429 {
                // Fallback to github.com web redirect (not subject to the 60/hr unauthenticated API limit).
                return await checkViaWebRedirect(repo: repo, currentVersion: currentVersion)
            }
            guard (200..<300).contains(status) else {
                return .failed("检查更新失败（HTTP \(status)）")
            }
            return parseRelease(data: data, currentVersion: currentVersion, expectedRepo: repo)
        } catch {
            return .failed("网络请求失败：\(error.localizedDescription)")
        }
    }

    /// Parses the redirected web URL `https://github.com/<owner>/<repo>/releases/tag/<tag>`
    /// returned by `https://github.com/<owner>/<repo>/releases/latest` when API rate limits hit.
    public static func parseRedirectRelease(finalURL: URL, currentVersion: String, expectedRepo: String? = nil) -> UpdateCheckResult {
        guard let path = releasePath(finalURL, expectedRepo: expectedRepo),
              path.count == 5, path[3] == "tag", isVersionTag(path[4]) else {
            return .failed("未找到有效的 Release 版本信息")
        }
        let rawTag = path[4]
        let cleanLatest = rawTag.hasPrefix("v") || rawTag.hasPrefix("V") ? String(rawTag.dropFirst()) : rawTag
        let cleanCurrent = currentVersion.hasPrefix("v") || currentVersion.hasPrefix("V") ? String(currentVersion.dropFirst()) : currentVersion
        if compareVersions(cleanLatest, cleanCurrent) != .orderedDescending {
            return .upToDate(current: cleanCurrent, latest: cleanLatest)
        }
        return .updateAvailable(ReleaseInfo(
            version: cleanLatest,
            title: "v\(cleanLatest)",
            notes: "",
            pageURL: finalURL,
            downloadURL: nil,
            publishedAt: nil
        ))
    }

    private static func checkViaWebRedirect(repo: String, currentVersion: String) async -> UpdateCheckResult {
        guard let url = URL(string: "https://github.com/\(repo)/releases/latest") else {
            return .failed("无效的检查更新地址")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 15
        req.setValue("NotiHeader/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse,
                  (200..<400).contains(http.statusCode),
                  let finalURL = http.url else {
                return .failed("GitHub 请求频率受限，请稍后再试")
            }
            return parseRedirectRelease(finalURL: finalURL, currentVersion: currentVersion, expectedRepo: repo)
        } catch {
            return .failed("网络请求失败：\(error.localizedDescription)")
        }
    }
}
