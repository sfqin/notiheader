import AppKit
import Combine
import Foundation
import NotiCore

@MainActor
final class AppState: ObservableObject {
    @Published var config: AppConfig
    @Published var todayTotals: TokenTotals = TokenTotals()
    @Published var recentNotifications: [NotchNotification] = []
    @Published var lastCollectTime: Date?
    @Published var lastReportMessage: String?
    @Published var isReporting: Bool = false
    @Published var isCheckingUpdate: Bool = false
    @Published var latestRelease: ReleaseInfo?
    @Published var lastUpdateMessage: String?
    @Published var hookResults: [HookInstallResult] = []
    @Published var statsVersion: Int = 0

    let store: TokenStore
    let registry: AgentRegistry
    // Also ignore old user spec overrides for this source. A stale trajectory
    // should never enter the production event path.
    private let logWatcher = LogWatcher(excludingAgentIDs: [DoubaoNativeStop.agentID])
    private(set) var notch: NotchController!
    private var server: LocalHTTPServer?

    private var collectTimer: Timer?
    private var watchTimer: Timer?
    private var reportTimer: Timer?
    private var updateCheckTimer: Timer?
    private var midnightTimer: Timer?
    private var lastNotifiedUpdateVersion: String?
    private var postEventCollectWork: DispatchWorkItem?
    private var dayChangeObserver: NSObjectProtocol?
    private var appNapActivity: NSObjectProtocol?
    /// Tracks active background prediction turns (e.g. Orca Codex composer_predictions) so their follow-up Stop event is also suppressed.
    private var suppressedPredictionSessions: [String: Date] = [:]

    init(store: TokenStore = .shared, registry: AgentRegistry = .shared) {
        self.store = store
        self.registry = registry
        self.config = AppConfig.load()
        self.notch = NotchController(
            configProvider: { [weak self] in self?.config ?? AppConfig() },
            onDelivered: { [weak self] note in
                guard let self else { return }
                self.recentNotifications.insert(note, at: 0)
                if self.recentNotifications.count > 15 {
                    self.recentNotifications.removeLast(self.recentNotifications.count - 15)
                }
            }
        )
    }

    func start() {
        if appNapActivity == nil {
            // Prevent macOS App Nap from throttling local IPC wakeups and log-watcher timers while allowing normal system sleep.
            appNapActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "NotiHeader local notification server and AI log watcher"
            )
        }
        syncHelperFromBundle()
        notch.start()

        // First-launch auto-detect & install hooks (non-destructive, backs up before modifying).
        // Skip in Dev mode so launching a local Dev instance never modifies production AI agent hooks.
        if !Paths.isDevMode && !config.hooksAutoInstalled {
            let results = HookInstaller.installAllDetected(registry: registry)
            hookResults = results
            for r in results {
                Log.info("Auto-install hook [\(r.agentID)]: detected=\(r.detected) changed=\(r.changed) \(r.message)")
            }
            config.hooksAutoInstalled = true
            config.save()
        }

        // Start local IPC HTTP server.
        let srv = LocalHTTPServer(
            onEvent: { [weak self] envelope in
                Task { @MainActor in self?.handleIncomingEvent(envelope) }
            },
            onUsage: { [weak self] records in
                Task { @MainActor in self?.handleIncomingUsage(records) }
            }
        )
        srv.start()
        self.server = srv

        // Midnight & system day-change refresh.
        dayChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleMidnightRollover() }
        }
        scheduleMidnightTimer()

        // Periodic collection, log-watcher & optional reporting.
        let watcher = logWatcher
        let reg = registry
        DispatchQueue.global(qos: .utility).async { watcher.seed(registry: reg) }
        rescheduleTimers()
        collectNow()

        if !Paths.isDevMode && config.autoCheckUpdates && !UpdateChecker.resolvedRepo(configRepo: config.updateRepo).isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) { [weak self] in
                self?.checkForUpdates(interactive: false)
            }
        }
    }

    func stop() {
        if let tok = appNapActivity {
            ProcessInfo.processInfo.endActivity(tok)
            appNapActivity = nil
        }
        notch.stop()
        server?.stop()
        collectTimer?.invalidate()
        watchTimer?.invalidate()
        reportTimer?.invalidate()
        updateCheckTimer?.invalidate()
        midnightTimer?.invalidate()
        if let obs = dayChangeObserver { NotificationCenter.default.removeObserver(obs) }
    }

    // MARK: - Config updates

    func updateConfig(_ mutate: (inout AppConfig) -> Void) {
        var next = config
        mutate(&next)
        if next != config {
            config = next
            config.save()
            rescheduleTimers()
        }
    }

    func reloadPlugins() {
        registry.reload()
        let watcher = logWatcher
        let reg = registry
        DispatchQueue.global(qos: .utility).async { watcher.seed(registry: reg) }
        collectNow()
    }

    // MARK: - Hooks

    @discardableResult
    func installDetectedHooks() -> [HookInstallResult] {
        syncHelperFromBundle()
        let results = HookInstaller.installAllDetected(registry: registry)
        hookResults = results
        return results
    }

    @discardableResult
    func uninstallAllHooks() -> [HookInstallResult] {
        let results = HookInstaller.uninstallAll(registry: registry)
        hookResults = results
        return results
    }

    private func syncHelperFromBundle() {
        let fm = FileManager.default
        let candidates: [URL?] = [
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("nh"),
            Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/nh"),
        ]
        for case let url? in candidates where fm.fileExists(atPath: url.path) {
            HookInstaller.syncHelperBinary(from: url)
            return
        }
    }

    // MARK: - Events & Usage

    static var doubaoStopAvailable: Bool { doubaoStopFingerprint != nil }
    nonisolated static var doubaoStopFingerprint: String? {
        guard let pin = Bundle.main.object(forInfoDictionaryKey:"NotiHeaderLocalUpdateSigningFingerprint") as? String,
              pin.range(of:#"^[0-9A-Fa-f]{40}$"#,options:.regularExpression) != nil else { return nil }
        return pin
    }

    func handleIncomingEvent(_ incoming: HookEnvelope) {
        let now = Date()
        let muted = Set(config.mutedAgents)
        guard DoubaoNativeStop.acceptsForAlert(incoming, officialAvailable: Self.doubaoStopAvailable,
                                              doubaoMuted: muted.contains(DoubaoNativeStop.agentID)) else { return }
        var envelope = incoming
        if envelope.event == DoubaoNativeStop.event {
            // LocalHTTPServer has independently verified the official desktop origin.
            guard let key = DoubaoNativeStop.key(for:envelope,now:now),
                  let canonical = DoubaoNativeStop.make(session:envelope.sessionID,turn:envelope.payload?.string(at:"turn_id"),timestamp:envelope.timestamp),
                  store.claimDoubaoStop(key) else { return }
            envelope = canonical
            Log.info("DoubaoOfficialStop accepted (desktop origin verified)")
        }
        suppressedPredictionSessions = suppressedPredictionSessions.filter { $0.value > now }

        if let predKey = EventProcessor.backgroundPredictionSessionKey(for: envelope, registry: registry) {
            suppressedPredictionSessions[predKey] = now.addingTimeInterval(60)
            return
        }

        if let note = EventProcessor.process(envelope, registry: registry, mutedAgents: muted) {
            let sessionKey = (note.sessionID?.isEmpty == false) ? "\(note.agentID):\(note.sessionID!)" : nil
            if let key = sessionKey, let expiry = suppressedPredictionSessions[key], expiry > now {
                if note.kind == .working {
                    // User started a real turn on this session -> lift suppression immediately.
                    suppressedPredictionSessions.removeValue(forKey: key)
                } else if note.kind == .completed || note.kind == .cancelled {
                    // Suppress the completion of the background prediction turn (keep a 5s window to absorb LogWatcher duplicates).
                    suppressedPredictionSessions[key] = min(expiry, now.addingTimeInterval(5))
                    return
                }
            }
            notch.enqueue(note)
            if note.kind == .completed {
                schedulePostEventCollect()
            }
        }
    }

    func handleIncomingUsage(_ records: [UsageRecord]) {
        store.upsert(records)
        refreshTodayTotals()
    }

    func sendTestNotification(kind: EventKind = .completed) {
        let message: String
        switch kind {
        case .working:
            message = "正在思考与处理任务中（轻声 ding + loading）..."
        case .completed:
            message = "任务已完成！点击刘海卡片将跳回对应会话"
        default:
            message = "测试提醒：Agent 正在等待你的授权确认"
        }
        let env = HookEnvelope(
            agent: "antigravity",
            event: "test",
            kind: kind,
            message: message,
            context: ProcessTree.captureContext()
        )
        handleIncomingEvent(env)
    }

    // MARK: - Collection, Midnight Rollover & Reporting

    func collectNow(rescan: Bool = false, completion: (@MainActor (Int) -> Void)? = nil) {
        let st = store
        let reg = registry
        DispatchQueue.global(qos: .utility).async { [weak self] in
            if rescan { st.resetCollectorState() }
            let added = CollectorEngine.shared.runAll(store: st, registry: reg)
            Task { @MainActor [weak self] in
                self?.lastCollectTime = Date()
                self?.refreshTodayTotals()
                completion?(added)
            }
        }
    }

    func refreshTodayTotals() {
        let (start, end) = StatsPeriod.day.range(offset: 0)
        todayTotals = store.totals(from: start, to: end)
        statsVersion += 1
    }

    func reportNow(fullHistory: Bool = false) {
        guard !isReporting else { return }
        isReporting = true
        lastReportMessage = fullHistory ? "正在采集并上报全部历史数据..." : "正在上报..."
        let cfg = config
        let st = store
        Task {
            let res = await UsageReporter.reportNow(config: cfg, store: st, fullHistory: fullHistory)
            await MainActor.run {
                self.isReporting = false
                self.lastReportMessage = res.message
                if fullHistory {
                    self.lastCollectTime = Date()
                    self.refreshTodayTotals()
                }
            }
        }
    }

    var usesTrustedUpdater: Bool { TrustedUpdater.shared.isManaged }

    func checkForUpdates(interactive: Bool = false, completion: (@MainActor (UpdateCheckResult) -> Void)? = nil) {
        if usesTrustedUpdater {
            guard interactive, !isCheckingUpdate else { return }
            isCheckingUpdate = true
            TrustedUpdater.shared.checkForUpdates { [weak self] message in
                guard let self else { return }
                self.isCheckingUpdate = false
                self.lastUpdateMessage = message
                if let message { completion?(.failed(message)) }
            }
            return
        }
        guard !isCheckingUpdate else { return }
        let repo = UpdateChecker.resolvedRepo(configRepo: config.updateRepo)
        if repo.isEmpty {
            let res: UpdateCheckResult = .unconfigured
            if interactive {
                lastUpdateMessage = "未配置 GitHub 仓库（owner/repo），请在设置中填写"
                completion?(res)
            }
            return
        }
        isCheckingUpdate = true
        if interactive { lastUpdateMessage = "正在检查更新..." }
        Task {
            let res = await UpdateChecker.check(repo: repo)
            await MainActor.run {
                self.isCheckingUpdate = false
                switch res {
                case .updateAvailable(let rel):
                    self.latestRelease = rel
                    self.lastUpdateMessage = "发现新版本 v\(rel.version)（当前 v\(UpdateChecker.currentVersion)）"
                    if !interactive && self.lastNotifiedUpdateVersion != rel.version {
                        self.lastNotifiedUpdateVersion = rel.version
                        let env = HookEnvelope(
                            agent: "shell",
                            event: "update",
                            kind: .info,
                            title: "NotiHeader 更新",
                            message: "发现新版本 v\(rel.version)，可在菜单栏「检查更新」下载",
                            context: LaunchContext()
                        )
                        self.handleIncomingEvent(env)
                    }
                case .upToDate(let cur, _):
                    self.latestRelease = nil
                    self.lastUpdateMessage = "当前已是最新版本（v\(cur)）"
                case .unconfigured:
                    self.lastUpdateMessage = "未配置 GitHub 仓库（owner/repo）"
                case .failed(let msg):
                    if interactive {
                        self.lastUpdateMessage = msg
                    }
                }
                completion?(res)
            }
        }
    }

    private func schedulePostEventCollect() {
        postEventCollectWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.collectNow()
        }
        postEventCollectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
    }

    private func rescheduleTimers() {
        collectTimer?.invalidate()
        let collectSec = max(15, config.collectIntervalSeconds)
        collectTimer = Timer.scheduledTimer(withTimeInterval: collectSec, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.collectNow() }
        }

        watchTimer?.invalidate()
        watchTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let watcher = self.logWatcher
                let reg = self.registry
                let now = Date()
                let activeAgyIDs = self.notch.workingSessions.compactMap { note -> String? in
                    guard note.agentID == "antigravity",
                          let sid = note.sessionID, !sid.isEmpty,
                          now.timeIntervalSince(note.timestamp) >= 2.5 else { return nil }
                    return sid
                }
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    var events = watcher.poll(registry: reg)
                    if !activeAgyIDs.isEmpty {
                        let stoppedIDs = LogWatcher.stoppedAntigravitySessions(sessionIDs: activeAgyIDs)
                        for sid in stoppedIDs {
                            events.append(HookEnvelope(
                                agent: "antigravity",
                                event: "reconcile_stopped",
                                kind: .cancelled,
                                message: "",
                                sessionID: sid,
                                context: LaunchContext()
                            ))
                        }
                    }
                    guard !events.isEmpty else { return }
                    Task { @MainActor [weak self] in
                        for ev in events { self?.handleIncomingEvent(ev) }
                    }
                }
            }
        }

        reportTimer?.invalidate()
        let trimmedURL = config.reportURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedURL.isEmpty {
            let reportSec = max(60, config.reportIntervalMinutes * 60)
            reportTimer = Timer.scheduledTimer(withTimeInterval: reportSec, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.reportNow() }
            }
        }

        // Background update check every 1 hour when auto-check is enabled (production only).
        updateCheckTimer?.invalidate()
        updateCheckTimer = nil
        if !Paths.isDevMode && config.autoCheckUpdates && !UpdateChecker.resolvedRepo(configRepo: config.updateRepo).isEmpty {
            updateCheckTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.checkForUpdates(interactive: false) }
            }
        }
    }

    private func scheduleMidnightTimer() {
        midnightTimer?.invalidate()
        let cal = Calendar.current
        let now = Date()
        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now.addingTimeInterval(86400)
        let fireDate = tomorrow.addingTimeInterval(1.0)
        let timer = Timer(fireAt: fireDate, interval: 0, target: self, selector: #selector(midnightTimerFired), userInfo: nil, repeats: false)
        RunLoop.main.add(timer, forMode: .common)
        midnightTimer = timer
    }

    @objc private func midnightTimerFired() {
        handleMidnightRollover()
    }

    private func handleMidnightRollover() {
        let cal = Calendar.current
        if let yesterday = cal.date(byAdding: .day, value: -1, to: Date()) {
            let st = store
            DispatchQueue.global(qos: .utility).async {
                st.rollup(day: yesterday)
                Log.info("Midnight daily_rollup completed for \(yesterday)")
            }
        }
        refreshTodayTotals()
        scheduleMidnightTimer()
    }
}
