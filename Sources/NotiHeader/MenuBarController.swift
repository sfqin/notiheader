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
    }

    private func updateButtonTitle() {
        guard let btn = statusItem.button else { return }
        if let img = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "NotiHeader") {
            img.isTemplate = true
            btn.image = img
            btn.imagePosition = .imageLeading
        }
        let total = appState.todayTotals.total
        btn.title = total > 0 ? " \(TokenFormat.compact(total))" : ""
        btn.toolTip = "NotiHeader — 今日消耗 \(TokenFormat.compact(total)) tokens"
    }

    private func rebuildMenu() {
        let menu = NSMenu()

        // Today summary item
        let t = appState.todayTotals
        let summaryItem = NSMenuItem(
            title: "今日消耗：\(TokenFormat.compact(t.total)) tokens（\(t.calls) 次调用）",
            action: #selector(openStats),
            keyEquivalent: ""
        )
        summaryItem.target = self
        menu.addItem(summaryItem)
        menu.addItem(.separator())

        let statsItem = NSMenuItem(title: "Token 统计面板…", action: #selector(openStats), keyEquivalent: "s")
        statsItem.target = self
        menu.addItem(statsItem)

        let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let reportItem = NSMenuItem(title: "立即上报 Token", action: #selector(triggerReport), keyEquivalent: "r")
        reportItem.target = self
        menu.addItem(reportItem)

        let installItem = NSMenuItem(title: "重新检测并安装 Hooks", action: #selector(reinstallHooks), keyEquivalent: "")
        installItem.target = self
        menu.addItem(installItem)

        let updateTitle: String = {
            if let rel = appState.latestRelease {
                return "检查更新…（发现 v\(rel.version)）"
            }
            return "检查更新…"
        }()
        let updateItem = NSMenuItem(title: updateTitle, action: #selector(checkUpdates), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 NotiHeader", action: #selector(quitApp), keyEquivalent: "q")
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
        // Show Dock icon while the main window is open.
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        if let w = mainWindow {
            settingsVM?.refreshAXStatus()
            statsVM?.reload()
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        w.title = "NotiHeader"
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
        w.contentViewController = NSHostingController(
            rootView: MainWindowView(appState: appState, nav: mainNav, statsVM: sVM, settingsVM: cfgVM)
        )
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        mainWindow = w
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
        let results = appState.installDetectedHooks()
        let detected = results.filter(\.detected)
        let msg = detected.isEmpty
            ? "未检测到 Claude Code / Codex / Antigravity 目录"
            : detected.map { "\($0.agentName): \($0.message)" }.joined(separator: "；")
        let env = HookEnvelope(agent: "shell", event: "hooks", kind: .info, title: "Hooks 安装", message: msg, context: LaunchContext())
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
                alert.informativeText = preview
                alert.addButton(withTitle: "前往下载")
                alert.addButton(withTitle: "查看发布页")
                alert.addButton(withTitle: "稍后再说")
                let resp = alert.runModal()
                if resp == .alertFirstButtonReturn {
                    NSWorkspace.shared.open(rel.downloadURL ?? rel.pageURL)
                } else if resp == .alertSecondButtonReturn {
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

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
