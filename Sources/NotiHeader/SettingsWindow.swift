import AppKit
import Combine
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
    @Published var launchAtLogin: Bool = false
    @Published var launchAtLoginError: String?
    @Published var hookStatusBanner: String = ""
    @Published var hookCheckVersion: Int = 0
    @Published var axTrusted: Bool = AXSidebarNavigator.isTrusted

    let appState: AppState

    init(appState: AppState) {
        self.appState = appState
        self.reportURL = appState.config.reportURL
        self.reportToken = appState.config.reportToken
        self.reportMinutes = appState.config.reportIntervalMinutes
        self.collectSeconds = appState.config.collectIntervalSeconds
        self.updateRepo = appState.config.updateRepo
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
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
            launchAtLoginError = "开机自启设置失败：\(error.localizedDescription)"
            Log.info("SMAppService.mainApp \(enabled ? "register" : "unregister") failed: \(error)")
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

struct SettingsView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var vm: SettingsViewModel

    var body: some View {
        TabView {
            notificationTab
                .tabItem { Label("提醒", systemImage: "bell.badge") }
            hooksTab
                .tabItem { Label("Hook 与扩展", systemImage: "puzzlepiece.extension") }
            reportingTab
                .tabItem { Label("采集与上报", systemImage: "arrow.up.doc") }
        }
        .padding(16)
        .frame(width: 540, height: 480)
        .onAppear {
            vm.refreshAXStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            vm.refreshAXStatus()
        }
    }

    // MARK: - Tab 1: Notifications

    private var notificationTab: some View {
        Form {
            Section("刘海提示与音效") {
                Toggle("启用提示音", isOn: Binding(
                    get: { appState.config.soundEnabled },
                    set: { v in appState.updateConfig { $0.soundEnabled = v } }
                ))

                Toggle("开始工作时播放轻提示音", isOn: Binding(
                    get: { appState.config.workingSoundEnabled },
                    set: { v in appState.updateConfig { $0.workingSoundEnabled = v } }
                ))
                .disabled(!appState.config.soundEnabled)

                HStack {
                    Picker("开始工作轻音", selection: Binding(
                        get: { appState.config.workingSoundName },
                        set: { v in appState.updateConfig { $0.workingSoundName = v } }
                    )) {
                        ForEach(SoundPlayer.systemSounds, id: \.self) { Text(SoundPlayer.displayName(for: $0)).tag($0) }
                    }
                    Button("试听") {
                        SoundPlayer.play(
                            named: appState.config.workingSoundName,
                            volume: Float(appState.config.workingSoundVolume)
                        )
                    }
                }
                .disabled(!appState.config.soundEnabled || !appState.config.workingSoundEnabled)

                HStack {
                    Text("轻音音量: \(Int((appState.config.workingSoundVolume * 100).rounded()))%")
                    Slider(
                        value: Binding(
                            get: { appState.config.workingSoundVolume },
                            set: { v in appState.updateConfig { $0.workingSoundVolume = v } }
                        ),
                        in: 0.05...1.0,
                        step: 0.05
                    )
                }
                .disabled(!appState.config.soundEnabled || !appState.config.workingSoundEnabled)

                HStack {
                    Picker("完成强提醒音", selection: Binding(
                        get: { appState.config.soundName },
                        set: { v in appState.updateConfig { $0.soundName = v } }
                    )) {
                        ForEach(SoundPlayer.systemSounds, id: \.self) { Text(SoundPlayer.displayName(for: $0)).tag($0) }
                    }
                    Button("试听") {
                        SoundPlayer.play(
                            named: appState.config.soundName,
                            volume: Float(appState.config.completedSoundVolume),
                            duration: appState.config.completedSoundDuration,
                            repeatCount: 1
                        )
                    }
                }
                .disabled(!appState.config.soundEnabled)

                HStack(spacing: 6) {
                    Text("样例速听")
                        .foregroundStyle(.secondary)
                    Spacer()
                    ForEach(SoundPlayer.customChimes, id: \.id) { sample in
                        Button(sample.label) {
                            appState.updateConfig { $0.soundName = sample.id }
                            SoundPlayer.play(
                                named: sample.id,
                                volume: Float(appState.config.completedSoundVolume),
                                duration: appState.config.completedSoundDuration,
                                repeatCount: 1
                            )
                        }
                        .controlSize(.small)
                    }
                }
                .disabled(!appState.config.soundEnabled)

                HStack {
                    Text(String(format: "完成音时长: %.1f 秒", appState.config.completedSoundDuration))
                    Slider(
                        value: Binding(
                            get: { appState.config.completedSoundDuration },
                            set: { v in appState.updateConfig { $0.completedSoundDuration = (v * 5).rounded() / 5 } }
                        ),
                        in: 0.8...3.4,
                        step: 0.2
                    )
                }
                .disabled(!appState.config.soundEnabled || !SoundPlayer.isCustomChime(appState.config.soundName))

                HStack {
                    Text("完成音量: \(Int((appState.config.completedSoundVolume * 100).rounded()))%")
                    Slider(
                        value: Binding(
                            get: { appState.config.completedSoundVolume },
                            set: { v in appState.updateConfig { $0.completedSoundVolume = v } }
                        ),
                        in: 0.2...1.0,
                        step: 0.05
                    )
                }
                .disabled(!appState.config.soundEnabled)

                HStack {
                    Picker("需操作提示音", selection: Binding(
                        get: { appState.config.attentionSoundName },
                        set: { v in appState.updateConfig { $0.attentionSoundName = v } }
                    )) {
                        ForEach(SoundPlayer.systemSounds, id: \.self) { Text($0).tag($0) }
                    }
                    Button("试听") {
                        SoundPlayer.play(
                            named: appState.config.attentionSoundName,
                            volume: Float(appState.config.completedSoundVolume)
                        )
                    }
                }
                .disabled(!appState.config.soundEnabled)

                HStack {
                    Text("自动收起时间: \(Int(appState.config.displaySeconds)) 秒")
                    Slider(
                        value: Binding(
                            get: { appState.config.displaySeconds },
                            set: { v in appState.updateConfig { $0.displaySeconds = v.rounded() } }
                        ),
                        in: 2...15,
                        step: 1
                    )
                }

                HStack {
                    Button("测试工作中 (轻音+悬停看)") { appState.sendTestNotification(kind: .working) }
                    Button("测试完成 (强提醒)") { appState.sendTestNotification(kind: .completed) }
                    Button("测试需操作") { appState.sendTestNotification(kind: .attention) }
                }
            }

            Section("侧边栏具体会话定位（辅助功能 / 设备控制和数据访问）") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(vm.axTrusted ? "已授权：可定位 Antigravity / 千问 / 豆包工作 侧边栏具体会话" : "未授权：开启后点击刘海可直接切换侧边栏具体会话")
                            .font(.caption)
                            .foregroundStyle(vm.axTrusted ? .green : .orange)
                        Spacer()
                        if !vm.axTrusted {
                            Button("前往授权") {
                                AXSidebarNavigator.requestPermission()
                            }
                            Button("定位 App") {
                                AXSidebarNavigator.revealAppInFinder()
                            }
                            .help("在 Finder 中选中 NotiHeader.app，可直接拖入系统设置列表")
                        }
                        Button("刷新") {
                            vm.refreshAXStatus()
                        }
                    }
                    if !vm.axTrusted {
                        Text("提示：若系统设置里已勾选但仍显示未授权（签名证书变更时会出现），请先选中列表中旧的 NotiHeader 点「-」删除，再重新添加。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Tab 2: Hooks & Plugins

    private var hooksTab: some View {
        Form {
            Section("自动 Hook 接入（保留第三方已有 Hook）") {
                let _ = vm.hookCheckVersion
                let hookable = appState.registry.all.filter { $0.hook?.installer != nil || $0.watch != nil }
                ForEach(hookable) { spec in
                    let isWatch = spec.hook?.installer == nil && spec.watch != nil
                    let installed = isWatch ? true : HookInstaller.isInstalled(spec: spec)
                    HStack {
                        Image(systemName: spec.icon ?? "terminal")
                            .foregroundStyle(Color(hex: spec.color ?? "#8E8E93"))
                            .frame(width: 20)
                        Text(spec.name)
                        Spacer()
                        Text(isWatch ? "日志监听中" : (installed ? "已安装" : "未安装"))
                            .font(.caption)
                            .foregroundStyle(installed ? .green : .secondary)
                    }
                }

                HStack {
                    Button("检测并安装全部") {
                        let res = appState.installDetectedHooks()
                        let installed = res.filter { $0.detected }.map { "\($0.agentName): \($0.message)" }
                        vm.hookStatusBanner = installed.isEmpty ? "未检测到受支持的 AI 工具目录" : installed.joined(separator: "；")
                        vm.hookCheckVersion += 1
                    }
                    Button("全部卸载", role: .destructive) {
                        let res = appState.uninstallAllHooks()
                        let removed = res.filter { $0.changed }.map(\.agentName)
                        vm.hookStatusBanner = removed.isEmpty ? "没有可卸载的 NotiHeader Hook" : "已卸载: \(removed.joined(separator: ", "))"
                        vm.hookCheckVersion += 1
                    }
                }

                if !vm.hookStatusBanner.isEmpty {
                    Text(vm.hookStatusBanner).font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("自定义插件扩展") {
                Text("将自定义 JSON 插件放入插件目录即可扩展新工具（如 Grok、豆包等）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("打开插件目录") {
                        NSWorkspace.shared.open(Paths.agentsDir)
                    }
                    Button("重新加载插件") {
                        appState.reloadPlugins()
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Tab 3: Collection & Remote Reporting

    private var reportingTab: some View {
        Form {
            Section("本地定时采集") {
                HStack {
                    Text("采集周期（秒）")
                    Spacer()
                    TextField("", value: $vm.collectSeconds, format: .number)
                        .frame(width: 80)
                        .multilineTextAlignment(.trailing)
                    Button("应用") {
                        appState.updateConfig { $0.collectIntervalSeconds = max(15, vm.collectSeconds) }
                    }
                }
                HStack {
                    Button("立即采集") { appState.collectNow(rescan: false) }
                    Button("全量重扫") { appState.collectNow(rescan: true) }
                    Spacer()
                    if let t = appState.lastCollectTime {
                        Text("上次采集: \(t.formatted(date: .omitted, time: .standard))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("可选：定时 HTTP 上报（留空即禁用）") {
                TextField("上报 URL (POST JSON，非本机需 HTTPS)", text: $vm.reportURL, prompt: Text("https://example.com/api/tokens"))
                SecureField("Bearer Token (可选，0600 独立存储)", text: $vm.reportToken)
                Toggle("仅上报项目目录名（隐藏本机完整路径）", isOn: Binding(
                    get: { appState.config.reportAnonymizeProject },
                    set: { v in appState.updateConfig { $0.reportAnonymizeProject = v } }
                ))
                HStack {
                    Text("上报间隔（分钟）")
                    Spacer()
                    TextField("", value: $vm.reportMinutes, format: .number)
                        .frame(width: 80)
                        .multilineTextAlignment(.trailing)
                }
                HStack {
                    Button("保存上报配置") {
                        saveReportConfig()
                    }
                    Button("立即上报增量") {
                        saveReportConfig()
                        appState.reportNow(fullHistory: false)
                    }
                    .disabled(vm.reportURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || appState.isReporting)
                    Button("一次性上报全部历史") {
                        saveReportConfig()
                        appState.reportNow(fullHistory: true)
                    }
                    .disabled(vm.reportURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || appState.isReporting)
                }
                Text(historySummaryText)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                if let msg = appState.lastReportMessage {
                    Text(msg).font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("版本与检查更新") {
                HStack {
                    Text("当前版本")
                    Spacer()
                    Text("v\(UpdateChecker.currentVersion)")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Toggle("启动时自动检查更新", isOn: Binding(
                    get: { appState.config.autoCheckUpdates },
                    set: { v in appState.updateConfig { $0.autoCheckUpdates = v } }
                ))
                TextField(
                    "GitHub 仓库 (owner/repo)",
                    text: $vm.updateRepo,
                    prompt: Text(UpdateChecker.bundledRepo.isEmpty ? "owner/notiheader" : UpdateChecker.bundledRepo)
                )
                HStack {
                    Button("保存仓库") {
                        appState.updateConfig { $0.updateRepo = vm.updateRepo.trimmingCharacters(in: .whitespacesAndNewlines) }
                    }
                    Button(appState.isCheckingUpdate ? "检查中..." : "立即检查更新") {
                        appState.updateConfig { $0.updateRepo = vm.updateRepo.trimmingCharacters(in: .whitespacesAndNewlines) }
                        appState.checkForUpdates(interactive: true)
                    }
                    .disabled(appState.isCheckingUpdate)
                    if let rel = appState.latestRelease {
                        Button("前往下载 v\(rel.version)") {
                            NSWorkspace.shared.open(rel.downloadURL ?? rel.pageURL)
                        }
                    }
                }
                if let msg = appState.lastUpdateMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(appState.latestRelease != nil ? .green : .secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func saveReportConfig() {
        appState.updateConfig {
            $0.reportURL = vm.reportURL.trimmingCharacters(in: .whitespacesAndNewlines)
            $0.reportToken = vm.reportToken
            $0.reportIntervalMinutes = max(1, vm.reportMinutes)
        }
    }

    private var historySummaryText: String {
        let count = appState.store.recordCount()
        if let earliest = appState.store.earliestTimestamp() {
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd"
            return "本地共 \(count) 条历史记录（最早 \(df.string(from: earliest))），全量上报会按小时聚合分批 POST（每批最多 500 条）。"
        }
        return "本地暂无历史记录。"
    }
}
