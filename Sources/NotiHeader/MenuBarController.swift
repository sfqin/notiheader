import AppKit
import Combine
import SwiftUI
import NotiCore

@MainActor
final class MenuBarController: NSObject, NSWindowDelegate {
    private let appState: AppState
    private let statusItem: NSStatusItem
    private var cancellables = Set<AnyCancellable>()
    private var mainWindow: NSWindow?
    private let mainNav = MainWindowState()
    private var statsVM: StatsViewModel?
    private var settingsVM: SettingsViewModel?

    init(appState: AppState) {
        self.appState = appState
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        updateButtonTitle()
        rebuildMenu()

        appState.$todayTotals
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateButtonTitle()
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        appState.$latestRelease
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        appState.$config
            .map(\.language)
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateButtonTitle()
                self?.rebuildMenu()
            }
            .store(in: &cancellables)
    }

    private func updateButtonTitle() {
        let lang = appState.config.language
        let isDev = Paths.isDevMode
        guard let btn = statusItem.button else { return }
        let symbol = isDev ? "hammer.fill" : "sparkles"
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: isDev ? "NotiHeader Dev" : "NotiHeader") {
            img.isTemplate = true
            btn.image = img
            btn.imagePosition = .imageLeading
        }
        let total = appState.todayTotals.total
        if isDev {
            btn.title = total > 0 ? " DEV \(TokenFormat.compact(total))" : " DEV"
            btn.toolTip = L(
                "NotiHeader [DEV] — 端口 \(Paths.currentPort()) · 今日消耗 \(TokenFormat.compact(total)) tokens",
                "NotiHeader [DEV] — Port \(Paths.currentPort()) · Today: \(TokenFormat.compact(total)) tokens",
                lang: lang
            )
        } else {
            btn.title = total > 0 ? " \(TokenFormat.compact(total))" : ""
            btn.toolTip = L(
                "NotiHeader — 今日消耗 \(TokenFormat.compact(total)) tokens",
                "NotiHeader — Today: \(TokenFormat.compact(total)) tokens",
                lang: lang
            )
        }
    }

    private func rebuildMenu() {
        let lang = appState.config.language
        let isDev = Paths.isDevMode
        let menu = NSMenu()

        if isDev {
            let devHeader = NSMenuItem(
                title: L(
                    "DEV 隔离模式 · 端口 \(Paths.currentPort())",
                    "DEV Isolated Mode · Port \(Paths.currentPort())",
                    lang: lang
                ),
                action: nil,
                keyEquivalent: ""
            )
            devHeader.isEnabled = false
            menu.addItem(devHeader)
            menu.addItem(.separator())
        }

        // Today summary item
        let t = appState.todayTotals
        let summaryItem = NSMenuItem(
            title: L(
                "今日消耗：\(TokenFormat.compact(t.total)) tokens（\(t.calls) 次调用）",
                "Today: \(TokenFormat.compact(t.total)) tokens (\(t.calls) calls)",
                lang: lang
            ),
            action: #selector(openStats),
            keyEquivalent: ""
        )
        summaryItem.target = self
        menu.addItem(summaryItem)
        menu.addItem(.separator())

        let statsItem = NSMenuItem(title: L("Token 统计面板…", "Token Dashboard…", lang: lang), action: #selector(openStats), keyEquivalent: "s")
        statsItem.target = self
        menu.addItem(statsItem)

        let settingsItem = NSMenuItem(title: L("设置…", "Settings…", lang: lang), action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let reportItem = NSMenuItem(title: L("立即上报 Token", "Sync Tokens Now", lang: lang), action: #selector(triggerReport), keyEquivalent: "r")
        reportItem.target = self
        menu.addItem(reportItem)

        let installItem = NSMenuItem(title: L("重新检测并安装 Hooks", "Detect & Install Hooks", lang: lang), action: #selector(reinstallHooks), keyEquivalent: "")
        installItem.target = self
        menu.addItem(installItem)

        let updateTitle: String = {
            if let rel = appState.latestRelease {
                return L("检查更新…（发现 v\(rel.version)）", "Check for Updates… (v\(rel.version) available)", lang: lang)
            }
            return L("检查更新…", "Check for Updates…", lang: lang)
        }()
        let updateItem = NSMenuItem(title: updateTitle, action: #selector(checkUpdates), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        menu.addItem(.separator())

        if isDev {
            let devTestItem = NSMenuItem(
                title: L("发送 Dev 测试提醒", "Send Dev Test Alert", lang: lang),
                action: #selector(sendDevTestAlert),
                keyEquivalent: ""
            )
            devTestItem.target = self
            menu.addItem(devTestItem)

            let devTrayItem = NSMenuItem(
                title: L("展开 / 收起 Dev 刘海托盘", "Toggle Dev Notch Tray", lang: lang),
                action: #selector(toggleDevTray),
                keyEquivalent: ""
            )
            devTrayItem.target = self
            menu.addItem(devTrayItem)

            menu.addItem(.separator())
        }

        let quitItem = NSMenuItem(
            title: isDev
                ? L("退出 NotiHeader (DEV)", "Quit NotiHeader (DEV)", lang: lang)
                : L("退出 NotiHeader", "Quit NotiHeader", lang: lang),
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc func openStats() {
        openMainWindow(tab: .dashboard)
    }

    @objc func openSettings() {
        openMainWindow(tab: .notifications)
    }

    func openMainWindow(tab: MainNavTab) {
        mainNav.selectedTab = tab
        if let w = mainWindow {
            settingsVM?.refreshLaunchAtLoginStatus()
            statsVM?.reload()
            showMainWindow(w)
            return
        }
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        w.title = Paths.isDevMode ? "NotiHeader (DEV)" : "NotiHeader"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.backgroundColor = NSColor(srgbRed: 0.055, green: 0.059, blue: 0.071, alpha: 1.0)
        w.appearance = NSAppearance(named: .darkAqua)
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.minSize = NSSize(width: 940, height: 620)
        w.center()

        let sVM = StatsViewModel(appState: appState)
        let cfgVM = SettingsViewModel(appState: appState)
        statsVM = sVM
        settingsVM = cfgVM
        let hosting = NSHostingController(
            rootView: MainWindowView(appState: appState, nav: mainNav, statsVM: sVM, settingsVM: cfgVM)
        )
        hosting.sizingOptions = []
        w.contentViewController = hosting
        mainWindow = w
        showMainWindow(w)
    }

    private func showMainWindow(_ window: NSWindow) {
        // Join another app's full-screen Space as an accessory before showing the Dock icon.
        if !window.occlusionState.contains(.visible) && !window.styleMask.contains(.fullScreen) {
            if !window.isOnActiveSpace {
                NSApp.setActivationPolicy(.accessory)
            }
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        }
        window.makeKeyAndOrderFront(nil)
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        // Once presented, allow the dashboard's own green button to enter full screen.
        guard let window = mainWindow, window.occlusionState.contains(.visible) else { return }
        window.collectionBehavior.remove(.fullScreenAuxiliary)
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === mainWindow else { return }
        // Hide Dock icon when the main window is closed; menu bar & notch stay active.
        DispatchQueue.main.async {
            if self.mainWindow?.isVisible != true {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    @objc private func triggerReport() {
        let hasRemoteURL = !appState.config.reportURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        appState.collectNow(rescan: false) { [weak self] _ in
            guard let self else { return }
            if hasRemoteURL {
                self.appState.reportNow(fullHistory: false)
            }
        }
    }

    @objc private func reinstallHooks() {
        let lang = appState.config.language
        let results = appState.installDetectedHooks()
        let detected = results.filter(\.detected)
        let msg = detected.isEmpty
            ? L("未检测到受支持的 AI 工具目录", "No supported AI agent directories detected", lang: lang)
            : detected.map { "\($0.agentName): \($0.message)" }.joined(separator: lang == .en ? "; " : "；")
        let env = HookEnvelope(agent: "shell", event: "hooks", kind: .info, title: L("Hooks 安装", "Hooks Setup", lang: lang), message: msg, context: LaunchContext())
        appState.handleIncomingEvent(env)
    }

    @objc private func checkUpdates() {
        appState.checkForUpdates(interactive: true) { [weak self] result in
            guard let self else { return }
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            switch result {
            case .updateAvailable(let rel):
                alert.alertStyle = .informational
                alert.messageText = "发现新版本 NotiHeader v\(rel.version)"
                let preview = rel.notes.isEmpty
                    ? "当前版本：v\(UpdateChecker.currentVersion)\n最新版本：v\(rel.version)"
                    : "当前版本：v\(UpdateChecker.currentVersion) → v\(rel.version)\n\n" + String(rel.notes.prefix(600))
                alert.informativeText = preview + "\n\n该公开版本不会自动安装。下载 ZIP 后，请手动替换应用。"
                if rel.downloadURL != nil { alert.addButton(withTitle: "下载通用 ZIP") }
                alert.addButton(withTitle: "查看发布页")
                alert.addButton(withTitle: "稍后再说")
                let choice = alert.runModal()
                if let download = rel.downloadURL, choice == .alertFirstButtonReturn {
                    NSWorkspace.shared.open(download)
                } else if choice == (rel.downloadURL == nil ? .alertFirstButtonReturn : .alertSecondButtonReturn) {
                    NSWorkspace.shared.open(rel.pageURL)
                }
            case .upToDate(let current, _):
                alert.alertStyle = .informational
                alert.messageText = "当前已是最新版本"
                alert.informativeText = "NotiHeader v\(current) 已是最新发布的版本。"
                alert.addButton(withTitle: "好的")
                alert.runModal()
            case .unconfigured:
                alert.alertStyle = .informational
                alert.messageText = "尚未配置更新仓库"
                alert.informativeText = "请先在「设置 → 采集与上报 → 版本与更新」中填写 GitHub 仓库（例如 owner/notiheader），或在打包时设置 GITHUB_REPO 环境变量。"
                alert.addButton(withTitle: "打开设置")
                alert.addButton(withTitle: "取消")
                if alert.runModal() == .alertFirstButtonReturn {
                    self.openMainWindow(tab: .reporting)
                }
            case .failed(let msg):
                alert.alertStyle = .warning
                alert.messageText = "检查更新失败"
                alert.informativeText = msg
                alert.addButton(withTitle: "好的")
                alert.runModal()
            }
        }
    }

    @objc private func sendDevTestAlert() {
        appState.sendTestNotification(kind: .completed)
    }

    @objc private func toggleDevTray() {
        appState.notch.toggleHistoryTray()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
