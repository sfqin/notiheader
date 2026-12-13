import AppKit
import ServiceManagement
import SwiftUI
import NotiCore

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var reportURL: String
    @Published var reportToken: String
    @Published var reportMinutes: Double
    @Published var collectSeconds: Double
    @Published var updateRepo: String
    @Published var launchAtLogin: Bool
    @Published var launchAtLoginError: String?
    @Published var hookStatusBanner: String = ""
    @Published var hookCheckVersion: Int = 0
    @Published var axTrusted: Bool

    let appState: AppState

    init(appState: AppState) {
        self.appState = appState
        self.reportURL = appState.config.reportURL
        self.reportToken = appState.config.reportToken
        self.reportMinutes = appState.config.reportIntervalMinutes
        self.collectSeconds = appState.config.collectIntervalSeconds
        self.updateRepo = appState.config.updateRepo
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        self.axTrusted = AXSidebarNavigator.isTrusted
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            launchAtLoginError = "开机自启动设置失败（需从应用程序包运行）：\(error.localizedDescription)"
        }
    }

    func refreshAXStatus() {
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
        let nowTrusted = AXSidebarNavigator.isTrusted
        let becameTrusted = !axTrusted && nowTrusted
        axTrusted = nowTrusted
        if becameTrusted {
            let desktopBundleIDs = appState.registry.all.flatMap { $0.bundleIDs ?? [] }
            AXSidebarNavigator.primeRunningApps(bundleIDs: desktopBundleIDs)
        }
    }
}
