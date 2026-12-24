import AppKit
import SwiftUI
import NotiCore

@MainActor
final class NotchController: ObservableObject {
    enum Mode: Equatable {
        case idle
        case toast
        case history
    }

    @Published var mode: Mode = .idle
    @Published var current: NotchNotification?
    @Published var workingSessions: [NotchNotification] = []
    @Published var queue: [NotchNotification] = []
    @Published var recent: [NotchNotification] = []
    @Published var isVisible: Bool = false
    @Published var isHovering: Bool = false
    @Published var hoveredRowID: UUID?
    @Published var activeHoverDisplayID: CGDirectDisplayID?

    private static let productionPanelWidth: CGFloat = 456
    private static let devPanelWidth: CGFloat = 356

    private struct ScreenMetrics {
        var displayID: CGDirectDisplayID
        var hasPhysicalNotch: Bool
        var notchHeight: CGFloat
        var hardwareNotchWidth: CGFloat
    }

    private struct ScreenPanel {
        var displayID: CGDirectDisplayID
        var panel: NSPanel
        var metrics: ScreenMetrics
    }

    private var screenPanels: [CGDirectDisplayID: ScreenPanel] = [:]
    private var hideWork: DispatchWorkItem?
    private var hoverOpenWork: DispatchWorkItem?
    private var hoverCloseWork: DispatchWorkItem?
    private var collapseFrameWork: DispatchWorkItem?
    private var staleWorkingTimer: Timer?
    private var screenObserver: NSObjectProtocol?
    private let configProvider: () -> AppConfig
    private let onDelivered: (NotchNotification) -> Void

    private static let maxRecentCount: Int = 5
    private static let workingStaleTTL: TimeInterval = 20 * 60

    init(configProvider: @escaping () -> AppConfig, onDelivered: @escaping (NotchNotification) -> Void = { _ in }) {
        self.configProvider = configProvider
        self.onDelivered = onDelivered
    }

    func start() {
        syncScreenPanels()
        positionIdleSensor()
        orderAllPanelsFront()

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.syncScreenPanels()
                self?.repositionForCurrentMode()
            }
        }

        staleWorkingTimer?.invalidate()
        staleWorkingTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pruneStaleWorkingSessions() }
        }
    }

    func stop() {
        cancelAllTimers()
        staleWorkingTimer?.invalidate()
        staleWorkingTimer = nil
        if let obs = screenObserver { NotificationCenter.default.removeObserver(obs) }
        for sp in screenPanels.values { sp.panel.orderOut(nil) }
        screenPanels.removeAll()
    }

    // MARK: - Incoming notifications

    var language: AppLanguage { configProvider().language }
    let isDevMode: Bool = Paths.isDevMode

    func enqueue(_ note: NotchNotification) {
        pruneStaleWorkingSessions(reposition: false)

        if note.kind == .cancelled {
            clearWorkingSessions(matching: note)
            queue.removeAll { matchesSessionForRemoval($0, note) }
            if let cur = current, matchesSessionForRemoval(cur, note) {
                dismissCurrentToast()
            } else if mode == .history {
                if workingSessions.isEmpty && recent.isEmpty {
                    collapseToIdle()
                } else {
                    repositionForCurrentMode()
                }
            }
            return
        }

        if note.kind == .working {
            handleWorkingNotification(note)
            return
        }

        // Terminal states clear any active working spinner for the same session/agent,
        // and inherit its rich LaunchContext (e.g. Orca / iTerm2 / Warp) if the terminal event came from LogWatcher.
        var note = note
        let clearedWorking = clearWorkingSessions(matching: note)
        // Official Stop is already authenticated and keyed by a durable turn ID.
        // Do not inherit unkeyed trajectory context, or merge distinct fast turns.
        let officialDoubao = note.context.officialDoubaoStop == true
        if !officialDoubao, !hasRichContext(note.context),
           let rich = clearedWorking.first(where: { hasRichContext($0.context) }) {
            // Never discard stricter host or account hints when merging a watcher and a hook.
            let original = note.context
            note.context = rich.context
            if original.remoteOrigin == true || (original.accountScope != nil && rich.context.accountScope != nil && original.accountScope != rich.context.accountScope)
                || (original.userScope != nil && rich.context.userScope != nil && original.userScope != rich.context.userScope)
                || (original.spaceScope != nil && rich.context.spaceScope != nil && original.spaceScope != rich.context.spaceScope) { note.context.remoteOrigin = true }
            note.context.accountScope = original.accountScope ?? rich.context.accountScope
            note.context.userScope = original.userScope ?? rich.context.userScope
            note.context.spaceScope = original.spaceScope ?? rich.context.spaceScope
            if note.projectName.isEmpty && !rich.projectName.isEmpty {
                note.projectName = rich.projectName
                note.projectPath = rich.projectPath
            }
        }

        // Deduplicate hook + log-watcher dual delivery for the same session within 5 seconds
        // (e.g. Codex trusted workspaces firing both hooks.json and rollout-*.jsonl).
        // Only suppress when it's a dual-channel delivery (one rich, one context-less) or identical summary,
        // so two fast distinct turns from the same session are never dropped.
        if !officialDoubao, let sid = note.sessionID, !sid.isEmpty,
           let dupIdx = recent.firstIndex(where: {
               guard $0.context.officialDoubaoStop != true, $0.agentID == note.agentID,
                     $0.sessionID == sid,
                     $0.kind == note.kind,
                     abs(note.timestamp.timeIntervalSince($0.timestamp)) < 5.0 else { return false }
               let sameSummary = ($0.summary == note.summary)
               let dualChannel = (hasRichContext($0.context) != hasRichContext(note.context))
               return sameSummary || dualChannel
           }) {
            let existing = recent[dupIdx]
            let incomingHasRichContext = hasRichContext(note.context)
            let existingHasRichContext = hasRichContext(existing.context)
            if incomingHasRichContext && !existingHasRichContext {
                var merged = existing
                merged.context = note.context
                if !note.projectName.isEmpty { merged.projectName = note.projectName; merged.projectPath = note.projectPath }
                if merged.model == nil, let m = note.model { merged.model = m }
                recent[dupIdx] = merged
                if current?.id == existing.id { current = merged }
            }
            return
        }

        recordInHistory(note)
        onDelivered(note)
        SoundPlayer.play(for: note.kind, config: configProvider())

        // If user is already inspecting history tray, keep it updated without jarring jump.
        if mode == .history && isVisible {
            repositionForCurrentMode()
            return
        }

        // Only unkeyed sources use session-level coalescing. Official turns
        // each have a unique claim and remain distinct in the cue and history.
        if !officialDoubao, let sid = note.sessionID, !sid.isEmpty {
            if isVisible, current?.context.officialDoubaoStop != true, current?.agentID == note.agentID, current?.sessionID == sid {
                collapseFrameWork?.cancel()
                current = note
                if !isHovering { scheduleAutoHide(delay: configProvider().displaySeconds) }
                return
            }
            if let idx = queue.firstIndex(where: { $0.context.officialDoubaoStop != true && $0.agentID == note.agentID && $0.sessionID == sid }) {
                queue[idx] = note
                return
            }
        }

        if current == nil || !isVisible {
            presentToast(note)
        } else {
            if queue.count >= 10 { queue.removeFirst() }
            queue.append(note)
        }
    }

    private func hasRichContext(_ ctx: LaunchContext) -> Bool {
        ctx.orcaTerminalHandle != nil
            || ctx.orcaSessionID != nil
            || ctx.tty != nil
            || !ctx.hostAppPaths.isEmpty
            || (ctx.bundleID?.isEmpty == false)
            || (ctx.termProgram?.isEmpty == false)
    }

    private func handleWorkingNotification(_ note: NotchNotification) {
        var updated = note
        let existingIdx = workingSessions.firstIndex { isSameWorkingSession($0, note) }
        let wasAlreadyWorking = existingIdx != nil
        if let idx = existingIdx {
            let existing = workingSessions.remove(at: idx)
            if (updated.summary == "正在处理中..." || updated.summary.isEmpty),
               !existing.summary.isEmpty, existing.summary != "正在处理中..." {
                updated.summary = existing.summary
            }
            // Never let a context-less LogWatcher event overwrite a rich hook LaunchContext (e.g. Orca / Warp / iTerm2).
            if !hasRichContext(updated.context) && hasRichContext(existing.context) {
                updated.context = existing.context
                if updated.projectName.isEmpty && !existing.projectName.isEmpty {
                    updated.projectName = existing.projectName
                    updated.projectPath = existing.projectPath
                }
            }
            if updated.model == nil, let m = existing.model {
                updated.model = m
            }
        }
        workingSessions.insert(updated, at: 0)
        if workingSessions.count > Self.maxRecentCount {
            workingSessions.removeLast(workingSessions.count - Self.maxRecentCount)
        }

        // Only play the soft start ding once per session transition into working state.
        // Stay collapsed in idle unless the user explicitly hovers the notch (history tray).
        if !wasAlreadyWorking {
            SoundPlayer.play(for: .working, config: configProvider())
        }

        if mode == .history {
            repositionForCurrentMode()
        }
    }

    private func isSameWorkingSession(_ existing: NotchNotification, _ incoming: NotchNotification) -> Bool {
        guard existing.agentID == incoming.agentID else { return false }
        let es = existing.sessionID ?? ""
        let ins = incoming.sessionID ?? ""
        if !es.isEmpty && !ins.isEmpty { return es == ins }
        return es.isEmpty && ins.isEmpty
    }

    private func matchesSessionForRemoval(_ existing: NotchNotification, _ incoming: NotchNotification) -> Bool {
        guard existing.agentID == incoming.agentID else { return false }
        let ins = incoming.sessionID ?? ""
        let es = existing.sessionID ?? ""
        if !es.isEmpty && !ins.isEmpty { return es == ins }
        return true
    }

    @discardableResult
    private func clearWorkingSessions(matching incoming: NotchNotification) -> [NotchNotification] {
        let removed = workingSessions.filter { matchesSessionForRemoval($0, incoming) }
        workingSessions.removeAll { matchesSessionForRemoval($0, incoming) }
        return removed
    }

    private func pruneStaleWorkingSessions(reposition: Bool = true) {
        let cutoff = Date().addingTimeInterval(-Self.workingStaleTTL)
        let before = workingSessions.count
        workingSessions.removeAll { $0.timestamp < cutoff }
        guard reposition, workingSessions.count != before else { return }
        if mode == .history {
            repositionForCurrentMode()
        }
    }

    private func recordInHistory(_ note: NotchNotification) {
        if note.context.officialDoubaoStop != true, let sid = note.sessionID, !sid.isEmpty {
            recent.removeAll { $0.context.officialDoubaoStop != true && $0.agentID == note.agentID && $0.sessionID == sid }
        }
        recent.insert(note, at: 0)
        if recent.count > Self.maxRecentCount {
            recent.removeLast(recent.count - Self.maxRecentCount)
        }
    }

    func clearHistory() {
        recent.removeAll()
        if mode == .history {
            if workingSessions.isEmpty {
                collapseToIdle()
            } else {
                repositionForCurrentMode()
            }
        }
    }

    // MARK: - User actions

    func handleToastClick() {
        guard let note = current else { return }
        markAsRead(note)
        FocusJumper.focus(note)
        dismissCurrentToast()
    }

    func handleWorkingClick(_ note: NotchNotification) {
        FocusJumper.focus(note)
        collapseToIdle()
    }

    func dismissWorking(_ note: NotchNotification) {
        workingSessions.removeAll { $0.id == note.id }
        if mode == .history {
            if workingSessions.isEmpty && recent.isEmpty {
                collapseToIdle()
            } else {
                repositionForCurrentMode()
            }
        }
    }

    func handleHistoryClick(_ note: NotchNotification) {
        markAsRead(note)
        FocusJumper.focus(note)
        collapseToIdle()
    }

    private func markAsRead(_ note: NotchNotification) {
        if current?.id == note.id {
            current?.isRead = true
        }
        if let idx = recent.firstIndex(where: { $0.id == note.id }) {
            recent[idx].isRead = true
        }
    }

    func switchToHistory() {
        cancelAutoHide()
        current = nil
        queue.removeAll()
        presentHistory()
    }

    func toggleHistoryTray() {
        if mode == .history && isVisible {
            collapseToIdle()
        } else {
            activeHoverDisplayID = nil
            switchToHistory()
        }
    }

    func dismissCurrentToast() {
        cancelAutoHide()
        if !queue.isEmpty {
            let next = queue.removeFirst()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                current = next
            }
            scheduleAutoHide(delay: configProvider().displaySeconds)
            return
        }
        collapseToIdle()
    }

    // MARK: - Pointer hover handling (from NotchTrackingView)

    func pointerEnteredPanel(displayID: CGDirectDisplayID) {
        activeHoverDisplayID = displayID
        isHovering = true
        hoverCloseWork?.cancel()
        hoverCloseWork = nil
        cancelAutoHide()

        if mode == .idle {
            hoverOpenWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.isHovering, self.mode == .idle, self.activeHoverDisplayID == displayID else { return }
                self.presentHistory()
            }
            hoverOpenWork = work
            // Brief 110ms dwell avoids accidental flashes when brushing the top bezel.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.11, execute: work)
        }
    }

    func pointerExitedPanel(displayID: CGDirectDisplayID) {
        guard activeHoverDisplayID == displayID || activeHoverDisplayID == nil else { return }
        isHovering = false
        hoveredRowID = nil
        hoverOpenWork?.cancel()
        hoverOpenWork = nil

        switch mode {
        case .history:
            hoverCloseWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.isHovering, self.mode == .history else { return }
                // Double-check cursor is really outside the active panel frame.
                let mouseLoc = NSEvent.mouseLocation
                if let sp = self.screenPanels[displayID], sp.panel.frame.contains(mouseLoc) {
                    self.isHovering = true
                    return
                }
                self.collapseToIdle()
            }
            hoverCloseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)

        case .toast:
            scheduleAutoHide(delay: max(1.8, configProvider().displaySeconds * 0.5))

        case .idle:
            break
        }
    }

    // MARK: - Transitions

    private func presentToast(_ note: NotchNotification) {
        collapseFrameWork?.cancel()
        syncScreenPanels()
        current = note
        mode = .toast
        positionExpandedForAllScreens(isHistory: false)
        orderAllPanelsFront()
        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
            isVisible = true
        }
        if !isHovering {
            scheduleAutoHide(delay: configProvider().displaySeconds)
        }
    }

    private func presentHistory() {
        collapseFrameWork?.cancel()
        syncScreenPanels()
        mode = .history
        positionExpandedForAllScreens(isHistory: true)
        orderAllPanelsFront()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
            isVisible = true
        }
    }

    private func collapseToIdle() {
        cancelAutoHide()
        hoverOpenWork?.cancel()
        hoverCloseWork?.cancel()
        withAnimation(.spring(response: 0.24, dampingFraction: 0.9)) {
            isVisible = false
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isVisible else { return }
            self.current = nil
            self.hoveredRowID = nil
            self.activeHoverDisplayID = nil
            if !self.queue.isEmpty {
                let next = self.queue.removeFirst()
                self.presentToast(next)
                return
            }
            self.mode = .idle
            self.positionIdleSensor()
            self.orderAllPanelsFront()
        }
        collapseFrameWork?.cancel()
        collapseFrameWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: work)
    }

    private func scheduleAutoHide(delay: Double) {
        cancelAutoHide()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isHovering, self.mode == .toast else { return }
            self.dismissCurrentToast()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(1.5, delay), execute: work)
    }

    private func cancelAutoHide() {
        hideWork?.cancel()
        hideWork = nil
    }

    private func cancelAllTimers() {
        cancelAutoHide()
        hoverOpenWork?.cancel(); hoverOpenWork = nil
        hoverCloseWork?.cancel(); hoverCloseWork = nil
        collapseFrameWork?.cancel(); collapseFrameWork = nil
    }

    // MARK: - Multi-display panel geometry

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    private static func metrics(for screen: NSScreen) -> ScreenMetrics {
        let did = displayID(for: screen)
        let safeTop = screen.safeAreaInsets.top
        let hasNotch = safeTop > 0
        let hwWidth: CGFloat
        if hasNotch,
           let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea {
            let w = screen.frame.width - left.width - right.width
            hwWidth = max(160, min(260, w))
        } else {
            hwWidth = 180
        }
        return ScreenMetrics(displayID: did, hasPhysicalNotch: hasNotch, notchHeight: safeTop, hardwareNotchWidth: hwWidth)
    }

    private var isProductionRunning: Bool {
        isDevMode && !NSRunningApplication.runningApplications(withBundleIdentifier: "io.notiheader.app").isEmpty
    }

    private var activeExpandedWidth: CGFloat {
        isDevMode ? Self.devPanelWidth : Self.productionPanelWidth
    }

    private func toastHeight(for m: ScreenMetrics) -> CGFloat {
        m.hasPhysicalNotch ? (m.notchHeight + 54) : 64
    }

    private func historyHeight(for m: ScreenMetrics) -> CGFloat {
        let workingRows = workingSessions.count
        let recentRows = recent.count
        let body: CGFloat
        if workingRows == 0 && recentRows == 0 {
            body = 56
        } else {
            var h: CGFloat = 14
            if workingRows > 0 {
                h += 46 + CGFloat(workingRows) * 40
            }
            if recentRows > 0 {
                h += 46 + CGFloat(recentRows) * 40
            }
            body = min(h, 520)
        }
        return m.hasPhysicalNotch ? (m.notchHeight + body) : (body + 16)
    }

    private func syncScreenPanels() {
        // Only show notch notifications on the primary display (NSScreen.screens.first); do not render on external/secondary displays.
        let screens = NSScreen.screens.first.map { [$0] } ?? []
        let liveIDs = Set(screens.map { Self.displayID(for: $0) })

        // Remove panels for non-primary or disconnected displays.
        for (did, sp) in screenPanels where !liveIDs.contains(did) {
            sp.panel.orderOut(nil)
            screenPanels.removeValue(forKey: did)
        }

        // Create or refresh the panel for the primary display.
        for screen in screens {
            let m = Self.metrics(for: screen)
            if var existing = screenPanels[m.displayID] {
                if existing.metrics.hasPhysicalNotch != m.hasPhysicalNotch
                    || existing.metrics.notchHeight != m.notchHeight {
                    // Rebuild hosting view if notch metrics changed (e.g. resolution scaling change).
                    existing.panel.contentView = makeTrackingContent(displayID: m.displayID, metrics: m)
                }
                existing.metrics = m
                screenPanels[m.displayID] = existing
            } else {
                let p = makePanel(displayID: m.displayID, metrics: m)
                screenPanels[m.displayID] = ScreenPanel(displayID: m.displayID, panel: p, metrics: m)
            }
        }
    }

    private func makePanel(displayID: CGDirectDisplayID, metrics: ScreenMetrics) -> NSPanel {
        let p = NotchPanel(
            contentRect: NSRect(x: 0, y: 0, width: 190, height: 34),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + (isDevMode ? 4 : 3))
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.ignoresMouseEvents = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.contentView = makeTrackingContent(displayID: displayID, metrics: metrics)
        return p
    }

    private func makeTrackingContent(displayID: CGDirectDisplayID, metrics: ScreenMetrics) -> NSView {
        let trackingContainer = NotchTrackingView(
            onEnter: { [weak self] in Task { @MainActor in self?.pointerEnteredPanel(displayID: displayID) } },
            onExit:  { [weak self] in Task { @MainActor in self?.pointerExitedPanel(displayID: displayID) } }
        )
        let host = NSHostingView(rootView: NotchOverlayView(
            controller: self,
            displayID: displayID,
            hasPhysicalNotch: metrics.hasPhysicalNotch,
            notchHeight: metrics.notchHeight
        ))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        host.translatesAutoresizingMaskIntoConstraints = false
        trackingContainer.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: trackingContainer.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trackingContainer.trailingAnchor),
            host.topAnchor.constraint(equalTo: trackingContainer.topAnchor),
            host.bottomAnchor.constraint(equalTo: trackingContainer.bottomAnchor),
        ])
        return trackingContainer
    }

    private func orderAllPanelsFront() {
        for sp in screenPanels.values {
            sp.panel.orderFrontRegardless()
        }
    }

    private func positionIdleSensor(for screen: NSScreen, sp: ScreenPanel) {
        let m = sp.metrics
        // Strictly inside the physical camera notch, or a 160×10pt top-center sensor strip on external displays.
        let w: CGFloat = m.hasPhysicalNotch ? m.hardwareNotchWidth : 160
        let h: CGFloat = m.hasPhysicalNotch ? max(m.notchHeight, 28) : 10
        let x = screen.frame.midX - w / 2
        let y = screen.frame.maxY - h
        sp.panel.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
        // When running Dev alongside Production, yield the idle notch hover strip to Production
        // so Production hover stays uninterrupted; Dev alerts and menu bar tray toggle still show normally.
        sp.panel.ignoresMouseEvents = isProductionRunning
    }

    private func positionIdleSensor() {
        for screen in NSScreen.screens {
            let did = Self.displayID(for: screen)
            guard let sp = screenPanels[did] else { continue }
            positionIdleSensor(for: screen, sp: sp)
        }
    }

    private func positionExpandedForAllScreens(isHistory: Bool) {
        for screen in NSScreen.screens {
            let did = Self.displayID(for: screen)
            guard let sp = screenPanels[did] else { continue }
            // In history mode, expand only the hovered display (or all if opened programmatically).
            if isHistory, let hoverID = activeHoverDisplayID, hoverID != did {
                positionIdleSensor(for: screen, sp: sp)
                continue
            }
            sp.panel.ignoresMouseEvents = false
            let m = sp.metrics
            let height = isHistory ? historyHeight(for: m) : toastHeight(for: m)
            let w = activeExpandedWidth
            let topMargin: CGFloat = m.hasPhysicalNotch ? 0 : 10
            let x = screen.frame.midX - w / 2
            let y = screen.frame.maxY - height - topMargin
            sp.panel.setFrame(NSRect(x: x, y: y, width: w, height: height), display: true)
        }
    }

    private func repositionForCurrentMode() {
        switch mode {
        case .idle:    positionIdleSensor()
        case .toast:   positionExpandedForAllScreens(isHistory: false)
        case .history: positionExpandedForAllScreens(isHistory: true)
        }
    }
}

// MARK: - AppKit Window & Mouse Tracking

private final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class NotchTrackingView: NSView {
    private let onEnter: () -> Void
    private let onExit: () -> Void
    private var trackingArea: NSTrackingArea?

    init(onEnter: @escaping () -> Void, onExit: @escaping () -> Void) {
        self.onEnter = onEnter
        self.onExit = onExit
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onEnter()
    }

    override func mouseExited(with event: NSEvent) {
        onExit()
    }
}

// MARK: - SwiftUI Overlay

private struct NotchOverlayView: View {
    @ObservedObject var controller: NotchController
    let displayID: CGDirectDisplayID
    let hasPhysicalNotch: Bool
    let notchHeight: CGFloat

    private var shouldShowHistoryOnThisScreen: Bool {
        controller.activeHoverDisplayID == nil || controller.activeHoverDisplayID == displayID
    }

    private var effectiveCardWidth: CGFloat {
        if controller.isDevMode {
            return 330
        }
        return hasPhysicalNotch ? 430 : 420
    }

    var body: some View {
        ZStack(alignment: .top) {
            switch controller.mode {
            case .idle:
                // Near-transparent fill guarantees WindowServer delivers mouseEntered events
                // strictly within the top-center sensor rect while staying completely invisible.
                Color.black.opacity(0.01)
                    .contentShape(Rectangle())

            case .toast:
                if let note = controller.current {
                    NotchToastCard(
                        note: note,
                        queuedCount: controller.queue.count,
                        historyCount: controller.recent.count,
                        hasNotch: hasPhysicalNotch,
                        cardWidth: effectiveCardWidth,
                        notchHeight: notchHeight,
                        isHovered: controller.isHovering,
                        isDevMode: controller.isDevMode,
                        onClick: { controller.handleToastClick() },
                        onOpenHistory: { controller.switchToHistory() },
                        onDismiss: { controller.dismissCurrentToast() }
                    )
                    .scaleEffect(
                        x: controller.isVisible ? 1.0 : 0.72,
                        y: controller.isVisible ? 1.0 : 0.35,
                        anchor: .top
                    )
                    .opacity(controller.isVisible ? 1.0 : 0.0)
                    .animation(.spring(response: 0.32, dampingFraction: 0.84), value: controller.isVisible)
                }

            case .history:
                if shouldShowHistoryOnThisScreen {
                    NotchHistoryTray(
                        controller: controller,
                        hasNotch: hasPhysicalNotch,
                        cardWidth: effectiveCardWidth,
                        notchHeight: notchHeight
                    )
                    .scaleEffect(
                        x: controller.isVisible ? 1.0 : 0.76,
                        y: controller.isVisible ? 1.0 : 0.28,
                        anchor: .top
                    )
                    .opacity(controller.isVisible ? 1.0 : 0.0)
                    .animation(.spring(response: 0.30, dampingFraction: 0.84), value: controller.isVisible)
                } else {
                    Color.black.opacity(0.01)
                        .contentShape(Rectangle())
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - Toast Card (Single live alert)

private struct NotchToastCard: View {
    let note: NotchNotification
    let queuedCount: Int
    let historyCount: Int
    let hasNotch: Bool
    let cardWidth: CGFloat
    let notchHeight: CGFloat
    let isHovered: Bool
    let isDevMode: Bool
    let onClick: () -> Void
    let onOpenHistory: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if hasNotch {
                Spacer().frame(height: max(notchHeight - 4, 24))
            }
            HStack(spacing: 10) {
                RealAppIconBadge(note: note, size: 28)

                if isDevMode {
                    DevModePill()
                }

                Text(note.summary)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(.white.opacity(0.94))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if queuedCount > 0 {
                    Text("+\(queuedCount)")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.white.opacity(0.16)))
                } else if historyCount > 1 && isHovered {
                    Button(action: onOpenHistory) {
                        Text("历史(\(historyCount))")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                }

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(isHovered ? 0.78 : 0.42))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.white.opacity(isHovered ? 0.14 : 0.06)))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(width: cardWidth)
        .background(NotchSurface(hasNotch: hasNotch, isHovered: isHovered, isDevMode: isDevMode))
        .contentShape(Rectangle())
        .onTapGesture(perform: onClick)
        .accessibilityAction(named: Text("打开来源 / Open source")) { onClick() }
    }
}

// MARK: - History Tray (Hover over notch to peek recent reminders)

private struct NotchHistoryTray: View {
    @ObservedObject var controller: NotchController
    let hasNotch: Bool
    let cardWidth: CGFloat
    let notchHeight: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            if hasNotch {
                Spacer().frame(height: max(notchHeight - 4, 24))
            }

            if controller.workingSessions.isEmpty && controller.recent.isEmpty {
                HStack(spacing: 8) {
                    if controller.isDevMode {
                        DevModePill()
                    }
                    Image(systemName: "bell.slash")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.45))
                    Text(L("暂无最近提醒", "No recent alerts", lang: controller.language))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.55))
                    Spacer()
                    if controller.isDevMode {
                        Button {
                            controller.toggleHistoryTray()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white.opacity(0.65))
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(Color.white.opacity(0.12)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            } else {
                VStack(spacing: 0) {
                    if !controller.workingSessions.isEmpty {
                        HStack {
                            if controller.isDevMode {
                                DevModePill()
                            }
                            Text(L("进行中", "Working", lang: controller.language))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Color(hex: "#38BDF8").opacity(0.9))
                            Text("\(controller.workingSessions.count)")
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .foregroundStyle(Color(hex: "#38BDF8"))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color(hex: "#38BDF8").opacity(0.18)))
                            Spacer()
                        }
                        .padding(.horizontal, 18)
                        .padding(.top, 10)
                        .padding(.bottom, 6)

                        Divider().overlay(Color.white.opacity(0.10)).padding(.horizontal, 14)

                        VStack(spacing: 2) {
                            ForEach(controller.workingSessions) { note in
                                HistoryRow(
                                    note: note,
                                    lang: controller.language,
                                    isHovered: controller.hoveredRowID == note.id,
                                    onHover: { hovering in
                                        controller.hoveredRowID = hovering ? note.id : (controller.hoveredRowID == note.id ? nil : controller.hoveredRowID)
                                    },
                                    onClick: { controller.handleWorkingClick(note) },
                                    onDismiss: { controller.dismissWorking(note) }
                                )
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                    }

                    if !controller.recent.isEmpty {
                        // Header
                        HStack {
                            if controller.isDevMode && controller.workingSessions.isEmpty {
                                DevModePill()
                            }
                            Text(L("最近提醒", "Recent Alerts", lang: controller.language))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.68))
                            Text("\(controller.recent.count)")
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.75))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.white.opacity(0.14)))
                            Spacer()
                            Button(L("清空", "Clear", lang: controller.language)) {
                                controller.clearHistory()
                            }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                            .buttonStyle(.plain)
                            if controller.isDevMode {
                                Button {
                                    controller.toggleHistoryTray()
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.65))
                                        .frame(width: 18, height: 18)
                                        .background(Circle().fill(Color.white.opacity(0.12)))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.top, controller.workingSessions.isEmpty ? 10 : 6)
                        .padding(.bottom, 6)

                        Divider().overlay(Color.white.opacity(0.10)).padding(.horizontal, 14)

                        VStack(spacing: 2) {
                            ForEach(controller.recent) { note in
                                HistoryRow(
                                    note: note,
                                    lang: controller.language,
                                    isHovered: controller.hoveredRowID == note.id,
                                    onHover: { hovering in
                                        controller.hoveredRowID = hovering ? note.id : (controller.hoveredRowID == note.id ? nil : controller.hoveredRowID)
                                    },
                                    onClick: { controller.handleHistoryClick(note) }
                                )
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                    }
                }
                .padding(.bottom, 4)
            }
        }
        .frame(width: cardWidth)
        .background(NotchSurface(hasNotch: hasNotch, isHovered: controller.isHovering, isDevMode: controller.isDevMode))
    }
}

private struct HistoryRow: View {
    let note: NotchNotification
    let lang: AppLanguage
    let isHovered: Bool
    let onHover: (Bool) -> Void
    let onClick: () -> Void
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 10) {
            RealAppIconBadge(note: note, size: 24)

            Text(note.summary)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            if note.kind == .working {
                Text("工作中")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color(hex: "#38BDF8").opacity(0.9))
            } else {
                Text(relativeTime(note.timestamp))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.45))
            }

            if isHovered, let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
            } else if isHovered {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(isHovered ? 0.12 : 0.0))
        )
        .contentShape(Rectangle())
        .help(note.projectName.isEmpty ? "\(note.agentName)\n\(note.summary)" : "\(note.agentName) · \(note.projectName)\n\(note.summary)")
        .onHover(perform: onHover)
        .onTapGesture(perform: onClick)
        .accessibilityAction(named: Text("打开来源 / Open source")) { onClick() }
    }

    private func relativeTime(_ date: Date) -> String {
        let diff = Int(Date().timeIntervalSince(date))
        if diff < 60 { return L("刚刚", "Just now", lang: lang) }
        if diff < 3600 { return lang == .en ? "\(diff / 60)m ago" : "\(diff / 60)m 前" }
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df.string(from: date)
    }
}

// MARK: - Shared visual components

@MainActor
private enum AppIconCache {
    private static var cache: [String: NSImage] = [:]
    private static var providerCache: [String: NSImage] = [:]

    private static let termProgramToBundleID: [String: String] = [
        "iTerm.app":      "com.googlecode.iterm2",
        "Apple_Terminal": "com.apple.Terminal",
        "WarpTerminal":   "dev.warp.Warp-Stable",
        "ghostty":        "com.mitchellh.ghostty",
        "WezTerm":        "com.github.wez.wezterm",
        "vscode":         "com.microsoft.VSCode",
        "cursor":         "com.todesktop.230313mzl4w4u92",
        "Hyper":          "co.zeit.hyper",
    ]

    static func icon(for note: NotchNotification) -> NSImage? {
        if let appPath = resolveAppPath(for: note) {
            if let hit = cache[appPath] { return hit }
            let img = NSWorkspace.shared.icon(forFile: appPath)
            img.size = NSSize(width: 64, height: 64)
            cache[appPath] = img
            return img
        }
        return nil
    }

    /// Returns true when the notification was triggered from a host app (e.g. Orca, Warp, iTerm2, Cursor)
    /// that is different from the agent's own standalone desktop app.
    static func isHostedInDifferentApp(for note: NotchNotification) -> Bool {
        guard note.agentID != "shell" else { return false }
        guard let host = resolveLaunchingHostApp(for: note) else { return false }
        if let bid = host.bundleID, note.bundleIDs.contains(bid) {
            return false
        }
        if host.bundleID == nil && note.agentID == "antigravity" && host.path.hasSuffix("/Antigravity.app") {
            return false
        }
        return true
    }

    /// Loads the small model/provider brand icon (OpenAI/Codex, Claude, Gemini/Antigravity, etc.)
    /// to overlay in the bottom-left corner when an agent runs inside a host app like Orca or Warp.
    static func providerBadgeIcon(for note: NotchNotification) -> NSImage? {
        let key = providerIconKey(for: note)
        if let hit = providerCache[key] { return hit }
        if let resURL = Bundle.main.resourceURL?
            .appendingPathComponent("AgentIcons", isDirectory: true)
            .appendingPathComponent("\(key).png"),
           let img = NSImage(contentsOf: resURL) {
            providerCache[key] = img
            return img
        }
        return nil
    }

    private static func providerIconKey(for note: NotchNotification) -> String {
        if let model = note.model?.lowercased(), !model.isEmpty {
            if model.contains("claude") { return "claude-code" }
            if model.contains("gpt") || model.contains("o1") || model.contains("o3") || model.contains("o4") || model.contains("codex") {
                return "codex"
            }
            if model.contains("gemini") { return "gemini" }
            if model.contains("qwen") { return "qwen" }
            if model.contains("doubao") { return "doubao" }
        }
        switch note.agentID {
        case "gemini-cli", "antigravity": return "gemini"
        default:                          return note.agentID
        }
    }

    /// Returns true only when the notification is for Antigravity / Gemini CLI AND is NOT hosted
    /// inside another desktop app (such as Orca, iTerm2, Terminal, Warp, Cursor, VS Code).
    static func shouldUseGeminiSparkle(for note: NotchNotification) -> Bool {
        guard note.agentID == "antigravity" || note.agentID == "gemini-cli" else { return false }
        if let host = resolveLaunchingHostApp(for: note) {
            // If launched from a different host app (e.g. Orca, iTerm2, Cursor), show that host app's icon.
            if let bid = host.bundleID, !note.bundleIDs.contains(bid) {
                return false
            }
            if host.bundleID == nil && !host.path.hasSuffix("/Antigravity.app") {
                return false
            }
        }
        return true
    }

    private static func resolveLaunchingHostApp(for note: NotchNotification) -> (path: String, bundleID: String?)? {
        let fm = FileManager.default
        let ctx = note.context

        // 1. Host app from process ancestry (e.g. Orca.app, iTerm.app, Warp.app, Cursor.app, Antigravity.app),
        //    skipping background-only CLI wrapper bundles such as Claude Code's `claude.app`.
        if let host = ctx.preferredHostAppPath {
            let bid = Bundle(path: host)?.bundleIdentifier
            return (host, bid)
        }

        // 2. Launching bundle ID (__CFBundleIdentifier, e.g. com.stablyai.orca).
        if let bid = ctx.bundleID, !bid.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid),
           fm.fileExists(atPath: url.path) {
            return (url.path, bid)
        }

        // 3. TERM_PROGRAM mapping.
        if let tp = ctx.termProgram, let bid = termProgramToBundleID[tp],
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid),
           fm.fileExists(atPath: url.path) {
            return (url.path, bid)
        }

        return nil
    }

    private static func resolveAppPath(for note: NotchNotification) -> String? {
        // 1. Prefer the actual launching host software (Orca, iTerm2, Terminal, Cursor, Antigravity, etc.).
        if let host = resolveLaunchingHostApp(for: note) {
            return host.path
        }

        // 2. Fallback to the agent's own desktop app bundle ID (e.g. LogWatcher events with empty context).
        let fm = FileManager.default
        for bid in note.bundleIDs {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid),
               fm.fileExists(atPath: url.path) {
                return url.path
            }
        }
        return nil
    }
}

private struct RealAppIconBadge: View {
    let note: NotchNotification
    let size: CGFloat

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if AppIconCache.shouldUseGeminiSparkle(for: note) {
                GeminiSparkleIcon(size: size)
            } else if let nsImage = AppIconCache.icon(for: note) {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                        .fill(Color(hex: note.colorHex).opacity(0.22))
                        .frame(width: size, height: size)
                    Image(systemName: note.icon)
                        .font(.system(size: size * 0.48, weight: .semibold))
                        .foregroundStyle(Color(hex: note.colorHex))
                }
            }

            if AppIconCache.isHostedInDifferentApp(for: note),
               let providerImg = AppIconCache.providerBadgeIcon(for: note) {
                let badgeSize: CGFloat = size >= 26 ? 16 : 14
                Image(nsImage: providerImg)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .padding(1.5)
                    .frame(width: badgeSize, height: badgeSize)
                    .background(Color(hex: "#111318"))
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color.black, lineWidth: 1.2))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .offset(x: -3.5, y: 3.5)
            }

            if note.kind == .working {
                MiniLoadingSpinner(size: size >= 26 ? 11 : 10)
                    .offset(x: 2.5, y: 2.5)
            } else if !note.isRead {
                Circle()
                    .fill(statusColor(for: note.kind))
                    .frame(width: 7, height: 7)
                    .overlay(Circle().stroke(Color.black, lineWidth: 1.5))
                    .offset(x: 1.5, y: 1.5)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Compact rotating loading ring badge shown on the app icon while a session is actively working.
/// Uses TimelineView so it requires zero @State macros (compatible with CommandLineTools SwiftUI).
private struct MiniLoadingSpinner: View {
    let size: CGFloat

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let angle = (t * 340.0).truncatingRemainder(dividingBy: 360.0)
            ZStack {
                Circle()
                    .fill(Color.black)
                    .frame(width: size + 2, height: size + 2)
                Circle()
                    .stroke(Color.white.opacity(0.22), lineWidth: 1.6)
                    .frame(width: size - 1.5, height: size - 1.5)
                Circle()
                    .trim(from: 0.0, to: 0.62)
                    .stroke(
                        Color(hex: "#38BDF8"),
                        style: StrokeStyle(lineWidth: 1.8, lineCap: .round)
                    )
                    .frame(width: size - 1.5, height: size - 1.5)
                    .rotationEffect(.degrees(angle))
            }
        }
        .frame(width: size + 2, height: size + 2)
    }
}

/// Colorful 4-point Google Gemini sparkle icon for Antigravity / Gemini CLI.
private struct GeminiSparkleIcon: View {
    let size: CGFloat

    private static let geminiGradient = AngularGradient(
        gradient: Gradient(colors: [
            Color(hex: "#4285F4"), // Google Blue
            Color(hex: "#34A853"), // Emerald
            Color(hex: "#FBBC05"), // Gold
            Color(hex: "#EA4335"), // Coral Red
            Color(hex: "#A855F7"), // Violet
            Color(hex: "#4285F4"), // Google Blue
        ]),
        center: .center,
        startAngle: .degrees(-45),
        endAngle: .degrees(315)
    )

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(Color(hex: "#151924"))
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 0.6)
                )

            GeminiStarShape()
                .fill(Self.geminiGradient)
                .frame(width: size * 0.72, height: size * 0.72)
                .shadow(color: Color(hex: "#4285F4").opacity(0.45), radius: 2.5)
        }
        .frame(width: size, height: size)
    }
}

private struct GeminiStarShape: Shape {
    func path(in rect: CGRect) -> Path {
        let midX = rect.midX
        let midY = rect.midY
        var p = Path()
        p.move(to: CGPoint(x: midX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: midY), control: CGPoint(x: midX, y: midY))
        p.addQuadCurve(to: CGPoint(x: midX, y: rect.maxY), control: CGPoint(x: midX, y: midY))
        p.addQuadCurve(to: CGPoint(x: rect.minX, y: midY), control: CGPoint(x: midX, y: midY))
        p.addQuadCurve(to: CGPoint(x: midX, y: rect.minY), control: CGPoint(x: midX, y: midY))
        p.closeSubpath()
        return p
    }
}

private struct DevModePill: View {
    var body: some View {
        Text("DEV")
            .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
            .foregroundStyle(Color(hex: "#111318"))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(Color(hex: "#FF9F0A")))
            .fixedSize()
    }
}

private struct NotchSurface: View {
    let hasNotch: Bool
    let isHovered: Bool
    var isDevMode: Bool = false

    private var strokeColor: Color {
        if isDevMode {
            return Color(hex: "#FF9F0A").opacity(isHovered ? 0.92 : 0.72)
        }
        return Color.white.opacity(hasNotch ? (isHovered ? 0.18 : 0.10) : (isHovered ? 0.22 : 0.12))
    }

    private var strokeWidth: CGFloat {
        isDevMode ? 1.5 : 0.75
    }

    var body: some View {
        Group {
            if hasNotch {
                NotchShape(topEarRadius: 10, bottomRadius: 20)
                    .fill(Color.black)
                    .overlay(
                        NotchShape(topEarRadius: 10, bottomRadius: 20)
                            .stroke(strokeColor, lineWidth: strokeWidth)
                    )
            } else {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.black.opacity(0.94))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(strokeColor, lineWidth: strokeWidth)
                    )
                    .shadow(color: isDevMode ? Color(hex: "#FF9F0A").opacity(0.28) : .black.opacity(0.45), radius: 14, y: 6)
            }
        }
    }
}

private func statusColor(for kind: EventKind) -> Color {
    switch kind {
    case .working:   return Color(hex: "#38BDF8")
    case .completed: return Color(hex: "#34C759")
    case .attention: return Color(hex: "#FF9F0A")
    case .error:     return Color(hex: "#FF453A")
    case .info:      return Color(hex: "#64D2FF")
    case .cancelled, .ignore: return .gray
    }
}

private func statusIcon(for kind: EventKind) -> String {
    switch kind {
    case .working:   return "arrow.triangle.2.circlepath"
    case .completed: return "checkmark.circle.fill"
    case .attention: return "bell.badge.fill"
    case .error:     return "exclamationmark.triangle.fill"
    case .info:      return "info.circle.fill"
    case .cancelled, .ignore: return "circle"
    }
}

/// Dynamic Island / hardware notch silhouette: curved top ears flush with top bezel, rounded bottom.
private struct NotchShape: Shape {
    var topEarRadius: CGFloat
    var bottomRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let ear = min(topEarRadius, rect.width / 8)
        let br = min(bottomRadius, rect.height / 2)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + ear, y: rect.minY + ear),
            control: CGPoint(x: rect.minX + ear, y: rect.minY)
        )
        p.addLine(to: CGPoint(x: rect.minX + ear, y: rect.maxY - br))
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + ear + br, y: rect.maxY),
            control: CGPoint(x: rect.minX + ear, y: rect.maxY)
        )
        p.addLine(to: CGPoint(x: rect.maxX - ear - br, y: rect.maxY))
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX - ear, y: rect.maxY - br),
            control: CGPoint(x: rect.maxX - ear, y: rect.maxY)
        )
        p.addLine(to: CGPoint(x: rect.maxX - ear, y: rect.minY + ear))
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.maxX - ear, y: rect.minY)
        )
        p.closeSubpath()
        return p
    }
}
