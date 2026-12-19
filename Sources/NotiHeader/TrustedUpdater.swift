import AppKit
import NotiCore
#if NOTIHEADER_SPARKLE
import Sparkle
import Security
#endif

@MainActor
final class TrustedUpdater: NSObject {
    static let shared = TrustedUpdater()
    private override init() { super.init() }

    var isManaged: Bool {
        #if NOTIHEADER_SPARKLE
        true
        #else
        false
        #endif
    }

    #if NOTIHEADER_SPARKLE
    private var controller: SPUStandardUpdaterController?
    private var signedFeedURL: String?
    private var localFeed: LocalUpdateFeed?
    #endif

    func start() {
        #if NOTIHEADER_SPARKLE
        let plist = Bundle.main.infoDictionary ?? [:]
        guard let feed = plist["SUFeedURL"] as? String,
              let url = URLComponents(string: feed),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              Self.isAllowedFeed(url, localFingerprint: plist["NotiHeaderLocalUpdateSigningFingerprint"] as? String),
              let key = plist["SUPublicEDKey"] as? String,
              let data = Data(base64Encoded: key), data.count == 32,
              data.base64EncodedString() == key,
              plist["SURequireSignedFeed"] as? Bool == true,
              plist["SUVerifyUpdateBeforeExtraction"] as? Bool == true,
              plist["SURequireFeedBundleIdentifier"] as? Bool == true,
              plist["SUAllowsPackageUpdates"] as? Bool == false,
              plist["SUAllowsKeyRotationBeforeExtraction"] as? Bool == false,
              plist["SUEnableAutomaticChecks"] as? Bool == false,
              plist["SUAllowsAutomaticUpdates"] as? Bool == false else {
            NSLog("NotiHeader trusted updater disabled: invalid bundled update configuration")
            return
        }
        if plist["NotiHeaderLocalUpdateSigningFingerprint"] != nil {
            let folder = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/NotiHeaderLocalUpdateV2/feed", isDirectory: true)
            localFeed = LocalUpdateFeed(folder: folder)
        }
        signedFeedURL = feed
        let candidate = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        candidate.startUpdater()
        candidate.updater.automaticallyChecksForUpdates = false
        controller = candidate
        #endif
    }

    func checkForUpdates(completion: @escaping @MainActor (String?) -> Void) {
        #if NOTIHEADER_SPARKLE
        guard let controller, controller.updater.canCheckForUpdates else {
            completion("可信更新当前不可用或正在检查。请稍后重试。"); return
        }
        guard let localFeed else {
            controller.checkForUpdates(nil)
            completion(nil)
            return
        }
        localFeed.prepare { [weak self] result in
            Task { @MainActor in
                guard let self, let controller = self.controller else { return }
                switch result {
                case .ready:
                    guard controller.updater.canCheckForUpdates else { completion("更新检查已在进行。"); return }
                    controller.checkForUpdates(nil)
                    completion(nil)
                case .portOccupied:
                    completion("本机更新端口 18745 已被其他程序占用。请关闭占用程序后重试。未使用其他服务。")
                case .timedOut:
                    completion("本机更新服务启动超时，请重试。")
                case .unavailable:
                    completion("本机更新服务无法启动。请检查本地更新目录，再重试。")
                }
            }
        }
        #else
        completion("此构建不支持可信安装。")
        #endif
    }

    func stop() {
        #if NOTIHEADER_SPARKLE
        localFeed?.stop()
        #endif
    }
}

#if NOTIHEADER_SPARKLE
extension TrustedUpdater: SPUUpdaterDelegate {
    func feedURLString(for updater: SPUUpdater) -> String? { signedFeedURL }

    private static func isAllowedFeed(_ components: URLComponents, localFingerprint: String?) -> Bool {
        guard let fingerprint = localFingerprint else {
            return components.scheme == "https" && !(components.host ?? "").isEmpty
        }
        guard components.scheme == "http", components.host == "localhost", components.port == 18745,
              components.path == "/appcast.xml",
              fingerprint.count == 40, fingerprint.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) })
        else { return false }
        let app = Bundle.main.bundleURL
        let helper = app.appendingPathComponent("Contents/MacOS/nh")
        return self.matches(app, id: "io.notiheader.app", fingerprint: fingerprint)
            && self.matches(helper, id: "io.notiheader.app.nh", fingerprint: fingerprint)
    }

    private static func matches(_ url: URL, id: String, fingerprint: String) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let expression = "identifier \"\(id)\" and certificate leaf = H\"\(fingerprint)\""
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
              SecRequirementCreateWithString(expression as CFString, [], &requirement) == errSecSuccess,
              let code, let requirement else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess
    }
}
#endif
