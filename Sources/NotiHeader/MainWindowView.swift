import AppKit
import Charts
import SwiftUI
import NotiCore

enum MainNavTab: String, CaseIterable, Identifiable {
    case dashboard
    case notifications
    case hooks
    case reporting

    var id: String { rawValue }

    func title(lang: AppLanguage) -> String {
        switch self {
        case .dashboard:     return L("仪表盘", "Dashboard", lang: lang)
        case .notifications: return L("提醒与音效", "Alerts & Sound", lang: lang)
        case .hooks:         return L("Hook 与扩展", "Hooks & Plugins", lang: lang)
        case .reporting:     return L("采集与设置", "Sync & General", lang: lang)
        }
    }

    var icon: String {
        switch self {
        case .dashboard:     return "square.grid.2x2.fill"
        case .notifications: return "bell.badge.fill"
        case .hooks:         return "puzzlepiece.extension.fill"
        case .reporting:     return "arrow.up.doc.fill"
        }
    }
}

@MainActor
final class MainWindowState: ObservableObject {
    @Published var selectedTab: MainNavTab = .dashboard
    @Published var sidebarCollapsed: Bool = false
}

// MARK: - Design Tokens

private enum BentoTheme {
    static let canvasBg = Color(hex: "#0E0F12")
    static let sidebarBg = Color(hex: "#141519")
    static let cardBg = Color(hex: "#191B20")
    static let cardBgElevated = Color(hex: "#21242B")
    static let cardBorder = Color.white.opacity(0.065)
    static let accentBlue = Color(hex: "#2B7FFF")
    static let accentGreen = Color(hex: "#34C759")
    static let accentOrange = Color(hex: "#FF9F0A")
    static let textPrimary = Color.white.opacity(0.95)
    static let textSecondary = Color.white.opacity(0.58)
    static let textTertiary = Color.white.opacity(0.38)
    static let rowPalette: [Color] = [
        Color(hex: "#2B7FFF"),
        Color(hex: "#34C759"),
        Color(hex: "#FF9F0A"),
        Color(hex: "#A855F7"),
        Color(hex: "#06B6D4"),
        Color(hex: "#EC4899"),
        Color(hex: "#F59E0B"),
        Color(hex: "#6366F1"),
    ]
}

private struct BentoCard<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(BentoTheme.cardBg)
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(BentoTheme.cardBorder, lineWidth: 1)
                    )
            )
    }
}

// MARK: - Unified Main Window

struct MainWindowView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var nav: MainWindowState
    @ObservedObject var statsVM: StatsViewModel
    @ObservedObject var settingsVM: SettingsViewModel

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider().overlay(Color.white.opacity(0.06))
            mainContent
        }
        .background(BentoTheme.canvasBg)
        .tint(BentoTheme.accentBlue)
        .preferredColorScheme(.dark)
        .environment(\.locale, Locale(identifier: lang == .en ? "en_US" : "zh_CN"))
        .frame(minWidth: 940, minHeight: 620)
        .onAppear {
            settingsVM.refreshLaunchAtLoginStatus()
            statsVM.reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            settingsVM.refreshLaunchAtLoginStatus()
        }
    }

    private var lang: AppLanguage { appState.config.language }

    private var sidebarWidth: CGFloat { nav.sidebarCollapsed ? 62 : 214 }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Space for macOS traffic lights + sidebar toggle button
            HStack {
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
                        nav.sidebarCollapsed.toggle()
                    }
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(BentoTheme.textSecondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(nav.sidebarCollapsed ? L("展开侧边栏", "Expand Sidebar", lang: lang) : L("收起侧边栏", "Collapse Sidebar", lang: lang))

                if !nav.sidebarCollapsed {
                    Spacer()
                    HStack(spacing: 6) {
                        Text("NotiHeader")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(BentoTheme.textTertiary)
                        if Paths.isDevMode {
                            Text("DEV")
                                .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                                .foregroundStyle(Color(hex: "#111318"))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(BentoTheme.accentOrange))
                        }
                    }
                }
            }
            .padding(.top, 36)
            .padding(.horizontal, nav.sidebarCollapsed ? 12 : 16)
            .padding(.bottom, 10)

            ForEach(MainNavTab.allCases) { tab in
                sidebarButton(tab)
            }

            Spacer()

            // Bottom version / update indicator
            if !nav.sidebarCollapsed {
                VStack(alignment: .leading, spacing: 6) {
                    if let rel = appState.latestRelease {
                        Button {
                            NSWorkspace.shared.open(rel.pageURL)
                        } label: {
                            HStack(spacing: 6) {
                                Circle().fill(BentoTheme.accentGreen).frame(width: 6, height: 6)
                                Text(L("发现新版本 v\(rel.version)", "Update v\(rel.version)", lang: lang))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(BentoTheme.accentGreen)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8).fill(BentoTheme.accentGreen.opacity(0.12)))
                        }
                        .buttonStyle(.plain)
                    }
                    HStack {
                        Text("v\(UpdateChecker.currentVersion)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(BentoTheme.textTertiary)
                        Spacer()
                        Text(L("今日 \(TokenFormat.compact(appState.todayTotals.total))", "Today \(TokenFormat.compact(appState.todayTotals.total))", lang: lang))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(BentoTheme.textSecondary)
                    }
                    .padding(.horizontal, 4)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 16)
            }
        }
        .frame(minWidth: sidebarWidth, idealWidth: sidebarWidth, maxWidth: sidebarWidth)
        .background(BentoTheme.sidebarBg)
        .layoutPriority(1)
    }

    private func sidebarButton(_ tab: MainNavTab) -> some View {
        let active = nav.selectedTab == tab
        return Button {
            nav.selectedTab = tab
        } label: {
            HStack(spacing: 11) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(active ? BentoTheme.accentBlue : Color.clear)
                    .frame(width: 3, height: 18)

                Image(systemName: tab.icon)
                    .font(.system(size: 14, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? Color.white : BentoTheme.textSecondary)
                    .frame(width: 20)

                if !nav.sidebarCollapsed {
                    Text(tab.title(lang: lang))
                        .font(.system(size: 13.5, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? Color.white : BentoTheme.textSecondary)
                        .lineLimit(1)
                    Spacer()
                }
            }
            .padding(.vertical, 9)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(active ? Color.white.opacity(0.085) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
    }

    // MARK: - Main Content Area

    private var mainContent: some View {
        VStack(spacing: 0) {
            // Top page header
            HStack(spacing: 12) {
                Text(nav.selectedTab.title(lang: lang))
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(BentoTheme.textPrimary)

                Spacer()

                // Status pill (clean single indicator; Hero card holds the primary sync button)
                let isDev = Paths.isDevMode
                let pillAccent = isDev ? BentoTheme.accentOrange : BentoTheme.accentGreen
                HStack(spacing: 6) {
                    Circle()
                        .fill(pillAccent)
                        .frame(width: 7, height: 7)
                    Text(
                        isDev
                            ? L("DEV 运行中 (:\(Paths.currentPort()))", "DEV Running (:\(Paths.currentPort()))", lang: lang)
                            : L("服务运行中", "Running", lang: lang)
                    )
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(pillAccent)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(pillAccent.opacity(0.14)))
                .help(
                    isDev
                        ? L("Dev 隔离模式，数据目录：\(Paths.appSupport.path)", "Dev isolated mode, data dir: \(Paths.appSupport.path)", lang: lang)
                        : L("NotiHeader 本地服务监听正常", "NotiHeader local server is running", lang: lang)
                )
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 14)

            // Scrollable page body
            ScrollView {
                Group {
                    switch nav.selectedTab {
                    case .dashboard:
                        DashboardPageView(appState: appState, vm: statsVM)
                    case .notifications:
                        NotificationsSettingsPageView(appState: appState)
                    case .hooks:
                        HooksSettingsPageView(appState: appState, vm: settingsVM)
                    case .reporting:
                        ReportingSettingsPageView(appState: appState, vm: settingsVM)
                    }
                }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .clipped()
    }
}

// MARK: - Page 1: Dashboard (Bento Token Analytics)

private struct DashboardPageView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var vm: StatsViewModel

    private var lang: AppLanguage { appState.config.language }

    private var activeAgentCount: Int {
        appState.registry.all.filter { spec in
            if let _ = spec.hook?.installer { return HookInstaller.isInstalled(spec: spec) }
            return spec.watch != nil
        }.count
    }

    var body: some View {
        VStack(spacing: 14) {
            // Row 1: Hero Status + Input/Output + Cache Read
            HStack(spacing: 14) {
                heroCard
                metricSparkCard(
                    icon: "arrow.up.right",
                    iconColor: BentoTheme.accentBlue,
                    title: L("输入 / 输出", "Input / Output", lang: lang),
                    mainValue: TokenFormat.compact(vm.totals.input + vm.totals.output),
                    subLeft: L("输入 \(TokenFormat.compact(vm.totals.input))", "In \(TokenFormat.compact(vm.totals.input))", lang: lang),
                    subRight: L("输出 \(TokenFormat.compact(vm.totals.output))", "Out \(TokenFormat.compact(vm.totals.output))", lang: lang),
                    ratio: vm.totals.input + vm.totals.output > 0
                        ? Double(vm.totals.input) / Double(vm.totals.input + vm.totals.output)
                        : 0.5,
                    accent: BentoTheme.accentBlue
                )
                metricSparkCard(
                    icon: "bolt.fill",
                    iconColor: BentoTheme.accentGreen,
                    title: L("缓存命中", "Cache Read", lang: lang),
                    mainValue: TokenFormat.compact(vm.totals.cacheRead),
                    subLeft: L("写缓存 \(TokenFormat.compact(vm.totals.cacheWrite))", "Write \(TokenFormat.compact(vm.totals.cacheWrite))", lang: lang),
                    subRight: cacheHitRateText,
                    ratio: cacheHitRate,
                    accent: BentoTheme.accentGreen
                )
            }
            .frame(height: 158)

            // Row 2: Pill controls bar (Period + Date Stepper + GroupBy)
            HStack(spacing: 8) {
                // Period pill segmented switcher
                HStack(spacing: 2) {
                    ForEach(StatsPeriod.allCases) { p in
                        let selected = vm.period == p
                        Button {
                            vm.period = p
                        } label: {
                            Text(p.title(lang: lang))
                                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? .white : BentoTheme.textSecondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(
                                    Capsule().fill(selected ? BentoTheme.accentBlue : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
                .background(
                    Capsule()
                        .fill(BentoTheme.cardBg)
                        .overlay(Capsule().stroke(BentoTheme.cardBorder, lineWidth: 1))
                )

                // Date range stepper
                HStack(spacing: 6) {
                    Button { vm.offset -= 1 } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.period == .all)
                    .opacity(vm.period == .all ? 0.35 : 0.9)

                    Text(vm.period.label(offset: vm.offset, lang: lang))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(BentoTheme.textPrimary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minWidth: 100)
                        .multilineTextAlignment(.center)

                    Button { vm.offset += 1 } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.period == .all || vm.offset >= 0)
                    .opacity(vm.period == .all || vm.offset >= 0 ? 0.35 : 0.9)

                    if vm.period != .all && vm.offset != 0 {
                        Button(L("回到当前", "Now", lang: lang)) { vm.offset = 0 }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(BentoTheme.accentBlue)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(BentoTheme.cardBg)
                        .overlay(Capsule().stroke(BentoTheme.cardBorder, lineWidth: 1))
                )

                Spacer(minLength: 4)

                // GroupBy pill switcher
                HStack(spacing: 2) {
                    ForEach(GroupBy.allCases) { g in
                        let selected = vm.groupBy == g
                        Button {
                            vm.groupBy = g
                        } label: {
                            Text(lang == .en ? g.title(lang: lang) : "按\(g.title(lang: lang))")
                                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? .white : BentoTheme.textSecondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(
                                    Capsule().fill(selected ? BentoTheme.accentBlue : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
                .background(
                    Capsule()
                        .fill(BentoTheme.cardBg)
                        .overlay(Capsule().stroke(BentoTheme.cardBorder, lineWidth: 1))
                )
            }

            // Row 3: Trend Chart Bento Card with interactive hover tooltip
            BentoCard(padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(chartTitle)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(BentoTheme.textPrimary)
                        Spacer()
                        if let hb = vm.hoveredBucket {
                            let items = itemsForBucket(hb)
                            let sum = items.reduce(Int64(0)) { $0 + $1.tokens }
                            Text("\(bucketLabel(hb)) · \(TokenFormat.compact(sum)) tokens")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(BentoTheme.accentBlue)
                        } else {
                            Text(L("悬停柱状图查看详情 · 共 \(vm.totals.calls) 次调用", "Hover bars for details · \(vm.totals.calls) calls", lang: lang))
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(BentoTheme.textSecondary)
                        }
                    }

                    if vm.chartPoints.isEmpty || vm.totals.total == 0 {
                        VStack(spacing: 8) {
                            Image(systemName: "chart.bar.xaxis")
                                .font(.system(size: 26))
                                .foregroundStyle(BentoTheme.textTertiary)
                            Text(L("该时段暂无 Token 记录", "No token usage in this period", lang: lang))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(BentoTheme.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 195)
                    } else {
                        let unit = chartUnit
                        let seriesDomain = vm.chartSeries.map(\.label)
                        let seriesColors = vm.chartSeries.map { paletteColor(for: $0.key, breakdownIndex: $0.breakdownIndex) }
                        ZStack(alignment: .topLeading) {
                            Chart {
                                ForEach(vm.chartPoints) { item in
                                    BarMark(
                                        x: .value("时间", item.bucket, unit: unit),
                                        y: .value("Tokens", item.tokens)
                                    )
                                    .foregroundStyle(by: .value(vm.groupBy.title, item.displayKey))
                                    .cornerRadius(4)
                                    .opacity(vm.hoveredBucket == nil || vm.hoveredBucket == item.bucket ? 1.0 : 0.42)
                                }
                                if let hb = vm.hoveredBucket {
                                    RuleMark(x: .value("悬停", hb, unit: unit))
                                        .foregroundStyle(Color.white.opacity(0.28))
                                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                }
                            }
                            .chartForegroundStyleScale(domain: seriesDomain, range: seriesColors)
                            .chartXScale(domain: vm.rangeStart...vm.rangeEnd)
                            .chartXAxis {
                                switch vm.period {
                                case .day:
                                    AxisMarks(values: .stride(by: .hour, count: 3)) { _ in
                                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                                            .foregroundStyle(Color.white.opacity(0.08))
                                        AxisValueLabel(format: .dateTime.hour(.twoDigits(amPM: .omitted)))
                                            .foregroundStyle(BentoTheme.textTertiary)
                                    }
                                case .daily:
                                    AxisMarks(values: .automatic(desiredCount: 10)) { _ in
                                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                                            .foregroundStyle(Color.white.opacity(0.08))
                                        AxisValueLabel(format: .dateTime.month(.twoDigits).day(.twoDigits))
                                            .foregroundStyle(BentoTheme.textTertiary)
                                    }
                                case .month:
                                    AxisMarks(values: .stride(by: .month)) { _ in
                                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                                            .foregroundStyle(Color.white.opacity(0.08))
                                        AxisValueLabel(format: .dateTime.month(.abbreviated))
                                            .foregroundStyle(BentoTheme.textTertiary)
                                    }
                                case .all:
                                    AxisMarks(values: .automatic(desiredCount: 8)) { _ in
                                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                                            .foregroundStyle(Color.white.opacity(0.08))
                                        AxisValueLabel(format: .dateTime.year().month(.twoDigits))
                                            .foregroundStyle(BentoTheme.textTertiary)
                                    }
                                }
                            }
                            .chartYAxis {
                                AxisMarks(position: .leading) { val in
                                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                                        .foregroundStyle(Color.white.opacity(0.06))
                                    if let n = val.as(Int64.self) {
                                        AxisValueLabel {
                                            Text(TokenFormat.compact(n))
                                                .foregroundStyle(BentoTheme.textTertiary)
                                        }
                                    }
                                }
                            }
                            .chartOverlay { proxy in
                                GeometryReader { geo in
                                    Rectangle()
                                        .fill(Color.clear)
                                        .contentShape(Rectangle())
                                        .onContinuousHover { phase in
                                            switch phase {
                                            case .active(let loc):
                                                guard let plotFrame = proxy.plotFrame else { return }
                                                let origin = geo[plotFrame].origin
                                                let width = max(1, geo[plotFrame].width)
                                                let relX = loc.x - origin.x
                                                guard relX >= 0, relX <= width,
                                                      let date = proxy.value(atX: relX, as: Date.self) else {
                                                    vm.hoveredBucket = nil
                                                    return
                                                }
                                                vm.hoveredBucket = snapToBucket(date)
                                                vm.hoverPlotRatio = relX / width
                                            case .ended:
                                                vm.hoveredBucket = nil
                                            }
                                        }
                                }
                            }
                            .frame(height: 210)

                            // Floating hover tooltip card
                            if let hb = vm.hoveredBucket {
                                hoverTooltipCard(for: hb)
                                    .frame(maxWidth: .infinity, alignment: vm.hoverPlotRatio > 0.62 ? .topLeading : .topTrailing)
                                    .padding(.horizontal, 12)
                                    .padding(.top, 4)
                                    .allowsHitTesting(false)
                            }
                        }
                    }
                }
            }
            .onChange(of: vm.period) { _, _ in vm.hoveredBucket = nil }
            .onChange(of: vm.offset) { _, _ in vm.hoveredBucket = nil }

            // Row 4: Breakdown Table Bento Card
            BentoCard(padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(lang == .en ? "Breakdown by \(vm.groupBy.title(lang: lang))" : "按\(vm.groupBy.title(lang: lang))明细")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(BentoTheme.textPrimary)
                        Text("\(vm.breakdown.count)")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(BentoTheme.accentBlue)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(BentoTheme.accentBlue.opacity(0.16)))
                        Spacer()
                        if vm.groupBy == .project && !vm.breakdown.isEmpty {
                            Text(L("点击项目展开模型消耗明细", "Click a project to view model breakdown", lang: lang))
                                .font(.system(size: 11.5))
                                .foregroundStyle(BentoTheme.textTertiary)
                        }
                    }

                    if vm.breakdown.isEmpty {
                        Text(L("该时段暂无明细数据", "No breakdown data for this period", lang: lang))
                            .font(.system(size: 13))
                            .foregroundStyle(BentoTheme.textTertiary)
                            .frame(maxWidth: .infinity, minHeight: 72)
                    } else {
                        // Table header
                        HStack(spacing: 6) {
                            Text(vm.groupBy.title(lang: lang))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    GeometryReader { geo in
                                        Color.clear
                                            .onAppear {
                                                let w = geo.size.width
                                                if abs(vm.breakdownNameColumnWidth - w) > 1 {
                                                    vm.breakdownNameColumnWidth = w
                                                }
                                            }
                                            .onChange(of: geo.size.width) { _, w in
                                                if abs(vm.breakdownNameColumnWidth - w) > 1 {
                                                    vm.breakdownNameColumnWidth = w
                                                }
                                            }
                                    }
                                )
                            Text(L("输入", "Input", lang: lang)).frame(width: 56, alignment: .trailing)
                            Text(L("输出", "Output", lang: lang)).frame(width: 56, alignment: .trailing)
                            Text(L("缓存读", "Cache", lang: lang)).frame(width: 62, alignment: .trailing)
                            Text(L("调用", "Calls", lang: lang)).frame(width: 42, alignment: .trailing)
                            Text(L("总计", "Total", lang: lang)).frame(width: 64, alignment: .trailing)
                            Text(L("占比", "Share", lang: lang)).frame(width: 46, alignment: .trailing)
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(BentoTheme.textTertiary)
                        .padding(.horizontal, 10)

                        Divider().overlay(Color.white.opacity(0.06))

                        VStack(spacing: 4) {
                            ForEach(Array(vm.breakdown.enumerated()), id: \.element.id) { idx, row in
                                let rowTooltipPrefix = "row:\(row.key)"
                                let subTooltipPrefix = "sub:\(row.key)|"
                                let rowHasTooltip = vm.hoveredNameTooltipID == rowTooltipPrefix
                                    || (vm.hoveredNameTooltipID?.hasPrefix(subTooltipPrefix) ?? false)
                                BreakdownRowCard(
                                    row: row,
                                    totalTokens: vm.totals.total,
                                    groupBy: vm.groupBy,
                                    displayName: vm.displayName(for: row.key),
                                    dotColor: paletteColor(for: row.key, breakdownIndex: idx),
                                    agentSpec: vm.groupBy == .agent ? appState.registry.display(row.key) : nil,
                                    lang: lang,
                                    models: vm.groupBy == .project ? vm.models(forProject: row.key) : [],
                                    isExpanded: vm.groupBy == .project && vm.expandedProjects.contains(row.key),
                                    isHovered: vm.groupBy == .project && vm.hoveredProjectKey == row.key,
                                    nameColumnWidth: vm.breakdownNameColumnWidth,
                                    hoveredTooltipID: vm.hoveredNameTooltipID,
                                    onHoverTooltipChange: { tooltipID, hovering in
                                        if hovering {
                                            vm.hoveredNameTooltipID = tooltipID
                                        } else if vm.hoveredNameTooltipID == tooltipID {
                                            vm.hoveredNameTooltipID = nil
                                        }
                                    },
                                    onHoverChange: vm.groupBy == .project ? { hovering in
                                        if hovering {
                                            vm.hoveredProjectKey = row.key
                                        } else if vm.hoveredProjectKey == row.key {
                                            vm.hoveredProjectKey = nil
                                        }
                                    } : nil,
                                    onToggleExpand: vm.groupBy == .project ? { vm.toggleProjectExpanded(row.key) } : nil
                                )
                                .zIndex(rowHasTooltip ? 50 : 0)
                            }
                        }
                    }
                }
            }
        }
    }

    private var heroCard: some View {
        BentoCard(padding: 18) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        HStack(spacing: 5) {
                            Image(systemName: "waveform.path.ecg")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(BentoTheme.textSecondary)
                            Text(L("状态", "Status", lang: lang))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(BentoTheme.textSecondary)
                        }
                        HStack(spacing: 5) {
                            Circle().fill(BentoTheme.accentGreen).frame(width: 6, height: 6)
                            Text(L("运行中", "Active", lang: lang))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(BentoTheme.accentGreen)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(BentoTheme.accentGreen.opacity(0.15)))
                    }

                    Text(TokenFormat.compact(vm.totals.total))
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .foregroundStyle(BentoTheme.textPrimary)

                    Spacer()

                    HStack(spacing: 18) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("调用次数", "Calls", lang: lang))
                                .font(.system(size: 10.5))
                                .foregroundStyle(BentoTheme.textTertiary)
                            Text(lang == .en ? "\(vm.totals.calls)" : "\(vm.totals.calls) 次")
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundStyle(BentoTheme.textPrimary)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("已接入工具", "Agents", lang: lang))
                                .font(.system(size: 10.5))
                                .foregroundStyle(BentoTheme.textTertiary)
                            Text(lang == .en ? "\(activeAgentCount)" : "\(activeAgentCount) 个")
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundStyle(BentoTheme.textPrimary)
                        }
                    }
                }

                Spacer()

                // Blue circular hero action button (like screenshot)
                Button {
                    appState.collectNow()
                } label: {
                    ZStack {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [Color(hex: "#3B8BFF"), Color(hex: "#1E6BFF")],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 68, height: 68)
                            .shadow(color: BentoTheme.accentBlue.opacity(0.35), radius: 14, y: 4)
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
                .buttonStyle(.plain)
                .help(L("立即同步本机 AI 工具 Token 日志", "Sync local AI token logs now", lang: lang))
            }
        }
        .frame(minWidth: 260, maxWidth: .infinity)
    }

    private func metricSparkCard(
        icon: String,
        iconColor: Color,
        title: String,
        mainValue: String,
        subLeft: String,
        subRight: String,
        ratio: Double,
        accent: Color
    ) -> some View {
        BentoCard(padding: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(iconColor)
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(BentoTheme.textSecondary)
                    Spacer()
                }

                Text(mainValue)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .foregroundStyle(BentoTheme.textPrimary)

                Spacer()

                // Sleek proportion bar
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.08))
                        Capsule()
                            .fill(accent)
                            .frame(width: max(6, geo.size.width * min(1, max(0, ratio))))
                    }
                }
                .frame(height: 5)

                HStack(spacing: 6) {
                    Text(subLeft)
                        .font(.system(size: 11))
                        .foregroundStyle(BentoTheme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 4)
                    Text(subRight)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(BentoTheme.textTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func paletteColor(for key: String, breakdownIndex: Int?) -> Color {
        if key == ChartSeriesBuilder.otherKey {
            return Color(hex: "#6B7280")
        }
        if key.isEmpty {
            return BentoTheme.textTertiary
        }
        let idx = breakdownIndex ?? 0
        return BentoTheme.rowPalette[idx % BentoTheme.rowPalette.count]
    }

    private func seriesColor(for seriesKey: String) -> Color {
        if let desc = vm.chartSeries.first(where: { $0.key == seriesKey }) {
            return paletteColor(for: desc.key, breakdownIndex: desc.breakdownIndex)
        }
        return paletteColor(for: seriesKey, breakdownIndex: nil)
    }

    private var chartTitle: String {
        switch vm.period {
        case .day:   return L("今日每小时消耗", "Hourly Usage", lang: lang)
        case .daily: return L("每日消耗趋势", "Daily Usage Trend", lang: lang)
        case .month: return L("每月消耗趋势", "Monthly Usage Trend", lang: lang)
        case .all:   return L("历史月度趋势", "All-Time Monthly Trend", lang: lang)
        }
    }

    private var chartUnit: Calendar.Component {
        switch vm.period.bucket {
        case .hour:  return .hour
        case .day:   return .day
        case .month: return .month
        }
    }

    private func snapToBucket(_ date: Date) -> Date {
        let cal = Calendar.current
        switch vm.period.bucket {
        case .hour:
            let comps = cal.dateComponents([.year, .month, .day, .hour], from: date)
            return cal.date(from: comps) ?? date
        case .day:
            return cal.startOfDay(for: date)
        case .month:
            let comps = cal.dateComponents([.year, .month], from: date)
            return cal.date(from: comps) ?? date
        }
    }

    private func itemsForBucket(_ bucket: Date) -> [StatsViewModel.ChartItem] {
        vm.chartPoints
            .filter { $0.bucket == bucket }
            .sorted { a, b in
                if a.tokens != b.tokens { return a.tokens > b.tokens }
                return a.seriesKey < b.seriesKey
            }
    }

    private func bucketLabel(_ bucket: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: lang == .en ? "en_US_POSIX" : "zh_CN")
        switch vm.period.bucket {
        case .hour:
            df.dateFormat = "HH:00"
            let next = Calendar.current.date(byAdding: .hour, value: 1, to: bucket) ?? bucket.addingTimeInterval(3600)
            return "\(df.string(from: bucket)) - \(df.string(from: next))"
        case .day:
            df.dateFormat = "yyyy-MM-dd"
            return df.string(from: bucket)
        case .month:
            df.dateFormat = lang == .en ? "MMM yyyy" : "yyyy 年 MM 月"
            return df.string(from: bucket)
        }
    }

    private func hoverTooltipCard(for bucket: Date) -> some View {
        let items = itemsForBucket(bucket)
        let total = items.reduce(Int64(0)) { $0 + $1.tokens }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(bucketLabel(bucket))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(BentoTheme.textSecondary)
                Spacer(minLength: 10)
                Text(TokenFormat.compact(total))
                    .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
            }
            if items.isEmpty {
                Text(L("该时段无消耗记录", "No usage in this bucket", lang: lang))
                    .font(.system(size: 11))
                    .foregroundStyle(BentoTheme.textTertiary)
            } else {
                Divider().overlay(Color.white.opacity(0.08))
                ForEach(items.prefix(6)) { item in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(seriesColor(for: item.seriesKey))
                            .frame(width: 6, height: 6)
                        Text(item.displayKey)
                            .font(.system(size: 11))
                            .foregroundStyle(BentoTheme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(TokenFormat.compact(item.tokens))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(BentoTheme.textSecondary)
                    }
                }
            }
        }
        .padding(10)
        .frame(width: 210)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(hex: "#111318").opacity(0.95))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
        )
    }

    private var cacheHitRate: Double {
        let denom = vm.totals.input + vm.totals.cacheRead
        guard denom > 0 else { return 0 }
        return Double(vm.totals.cacheRead) / Double(denom)
    }

    private var cacheHitRateText: String {
        lang == .en
            ? String(format: "Hit %.0f%%", cacheHitRate * 100)
            : String(format: "命中率 %.0f%%", cacheHitRate * 100)
    }
}

private struct BreakdownRowCard: View {
    let row: BreakdownRow
    let totalTokens: Int64
    let groupBy: GroupBy
    let displayName: String
    let dotColor: Color
    let agentSpec: AgentSpec?
    let lang: AppLanguage
    let models: [BreakdownRow]
    let isExpanded: Bool
    let isHovered: Bool
    let nameColumnWidth: CGFloat
    let hoveredTooltipID: String?
    let onHoverTooltipChange: (String, Bool) -> Void
    let onHoverChange: ((Bool) -> Void)?
    let onToggleExpand: (() -> Void)?

    private var isExpandable: Bool {
        groupBy == .project && !models.isEmpty && onToggleExpand != nil
    }

    private var parentTooltipID: String { "row:\(row.key)" }

    private var parentTooltipTitle: String { displayName }

    private var parentTooltipSubtitle: String? {
        guard groupBy == .project, !row.key.isEmpty, row.key != displayName else { return nil }
        return row.key
    }

    private var shouldShowParentTooltip: Bool {
        isParentNameTruncated || parentTooltipSubtitle != nil
    }

    private var parentTooltipBubbleTitle: String {
        if !isParentNameTruncated, let path = parentTooltipSubtitle {
            return path
        }
        return parentTooltipTitle
    }

    private var parentTooltipBubbleSubtitle: String? {
        isParentNameTruncated ? parentTooltipSubtitle : nil
    }

    private var modelBadgeText: String {
        lang == .en ? "\(models.count) \(models.count == 1 ? "model" : "models")" : "\(models.count) 模型"
    }

    private var isParentNameTruncated: Bool {
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let textW = ceil((displayName as NSString).size(withAttributes: [.font: font]).width)
        var reserved: CGFloat = 0
        if isExpandable {
            let badgeFont = NSFont.systemFont(ofSize: 9.5, weight: .medium)
            let badgeW = ceil((modelBadgeText as NSString).size(withAttributes: [.font: badgeFont]).width) + 10
            reserved = 11 + 6 + 7.5 + 6 + 6 + badgeW
        } else if groupBy == .agent {
            reserved = 20 + 6
        } else {
            reserved = 7.5 + 6
        }
        return textW > max(20, nameColumnWidth - reserved - 2)
    }

    private func isModelNameTruncated(_ modelName: String) -> Bool {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let textW = ceil((modelName as NSString).size(withAttributes: [.font: font]).width)
        let reserved: CGFloat = 11 + 6 + 7 + 6
        return textW > max(20, nameColumnWidth - reserved - 2)
    }

    private var hasHoveredSubTooltip: Bool {
        guard let hovered = hoveredTooltipID else { return false }
        return hovered.hasPrefix("sub:\(row.key)|")
    }

    var body: some View {
        let share = totalTokens > 0 ? Double(row.totals.total) / Double(totalTokens) : 0
        VStack(spacing: 0) {
            Group {
                if isExpandable {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            onToggleExpand?()
                        }
                    } label: {
                        parentRowContent(share: share)
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        onHoverChange?(hovering)
                    }
                } else {
                    parentRowContent(share: share)
                }
            }
            .overlay(alignment: .topLeading) {
                if hoveredTooltipID == parentTooltipID && shouldShowParentTooltip {
                    FullNameTooltipBubble(title: parentTooltipBubbleTitle, subtitle: parentTooltipBubbleSubtitle)
                        .padding(.leading, isExpandable ? 24 : 18)
                        .padding(.bottom, 6)
                        .alignmentGuide(.top) { d in d[.bottom] }
                        .allowsHitTesting(false)
                }
            }
            .zIndex(hoveredTooltipID == parentTooltipID ? 40 : 0)

            if isExpanded && !models.isEmpty {
                Divider()
                    .overlay(Color.white.opacity(0.06))
                    .padding(.horizontal, 10)

                VStack(spacing: 2) {
                    ForEach(models) { modelRow in
                        modelSubRow(modelRow)
                    }
                }
                .padding(.vertical, 4)
                .background(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 10,
                        bottomTrailingRadius: 10,
                        topTrailingRadius: 0,
                        style: .continuous
                    )
                    .fill(Color.black.opacity(0.16))
                )
                .zIndex(hasHoveredSubTooltip ? 50 : 0)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    isExpanded
                        ? Color.white.opacity(0.05)
                        : (isHovered ? Color.white.opacity(0.065) : Color.white.opacity(0.03))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isExpanded ? Color.white.opacity(0.08) : Color.clear, lineWidth: 1)
        )
    }

    private func parentRowContent(share: Double) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                if isExpandable {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isExpanded || isHovered ? BentoTheme.textPrimary : BentoTheme.textTertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 11)
                }
                if groupBy == .agent, let spec = agentSpec {
                    AgentBrandIconView(spec: spec, size: 20)
                } else {
                    Circle().fill(dotColor).frame(width: 7.5, height: 7.5)
                }
                Text(displayName)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(BentoTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)

                if isExpandable {
                    Text(modelBadgeText)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(isExpanded ? BentoTheme.accentBlue : BentoTheme.textTertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule().fill(isExpanded ? BentoTheme.accentBlue.opacity(0.14) : Color.white.opacity(0.055))
                        )
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .help(parentTooltipSubtitle.map { "\(parentTooltipTitle)\n\($0)" } ?? parentTooltipTitle)
            .onHover { hovering in
                onHoverTooltipChange(parentTooltipID, hovering)
            }

            Text(TokenFormat.compact(row.totals.input))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(BentoTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 56, alignment: .trailing)

            Text(TokenFormat.compact(row.totals.output))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(BentoTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 56, alignment: .trailing)

            Text(TokenFormat.compact(row.totals.cacheRead))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(BentoTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 62, alignment: .trailing)

            Text("\(row.totals.calls)")
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(BentoTheme.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 42, alignment: .trailing)

            Text(TokenFormat.compact(row.totals.total))
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(BentoTheme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 64, alignment: .trailing)

            Text(Self.shareText(share))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(BentoTheme.accentBlue)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 46, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private func modelSubRow(_ modelRow: BreakdownRow) -> some View {
        let modelName = modelRow.key.isEmpty ? "unknown" : modelRow.key
        let subTooltipID = "sub:\(row.key)|\(modelRow.key)"
        let modelShare = row.totals.total > 0
            ? Double(modelRow.totals.total) / Double(row.totals.total)
            : 0
        return HStack(spacing: 6) {
            HStack(spacing: 6) {
                Color.clear.frame(width: 11)
                RoundedRectangle(cornerRadius: 1)
                    .fill(dotColor.opacity(0.5))
                    .frame(width: 2, height: 14)
                    .padding(.horizontal, 2.5)

                Text(modelName)
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .foregroundStyle(BentoTheme.textPrimary.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(modelName)
                    .onHover { hovering in
                        onHoverTooltipChange(subTooltipID, hovering)
                    }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(TokenFormat.compact(modelRow.totals.input))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(BentoTheme.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 56, alignment: .trailing)

            Text(TokenFormat.compact(modelRow.totals.output))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(BentoTheme.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 56, alignment: .trailing)

            Text(TokenFormat.compact(modelRow.totals.cacheRead))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(BentoTheme.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 62, alignment: .trailing)

            Text("\(modelRow.totals.calls)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(BentoTheme.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 42, alignment: .trailing)

            Text(TokenFormat.compact(modelRow.totals.total))
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundStyle(BentoTheme.textPrimary.opacity(0.9))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 64, alignment: .trailing)

            Text(Self.shareText(modelShare))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(BentoTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 46, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5.5)
        .overlay(alignment: .topLeading) {
            if hoveredTooltipID == subTooltipID && isModelNameTruncated(modelName) {
                FullNameTooltipBubble(title: modelName, subtitle: nil)
                    .padding(.leading, 24)
                    .padding(.bottom, 6)
                    .alignmentGuide(.top) { d in d[.bottom] }
                    .allowsHitTesting(false)
            }
        }
        .zIndex(hoveredTooltipID == subTooltipID ? 50 : 0)
    }

    private static func shareText(_ share: Double) -> String {
        let pct = share * 100
        return pct < 0.1 && share > 0 ? "<0.1%" : String(format: "%.1f%%", pct)
    }
}

private struct FullNameTooltipBubble: View {
    let title: String
    let subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(BentoTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(hex: "#0F1116").opacity(0.97))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.white.opacity(0.18), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.55), radius: 10, y: 4)
        )
    }
}

// MARK: - Page 2: Notifications & Sound Settings

private struct NotificationsSettingsPageView: View {
    @ObservedObject var appState: AppState

    private var lang: AppLanguage { appState.config.language }

    var body: some View {
        VStack(spacing: 14) {
            // Quick toggles row (like the screenshot's System Proxy / TUN cards)
            HStack(spacing: 14) {
                BentoCard(padding: 16) {
                    HStack {
                        ZStack {
                            Circle().fill(BentoTheme.accentBlue.opacity(0.18)).frame(width: 36, height: 36)
                            Image(systemName: "speaker.wave.2.fill").foregroundStyle(BentoTheme.accentBlue)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("启用提示音", "Enable Sounds", lang: lang))
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(appState.config.soundEnabled ? L("已开启", "Enabled", lang: lang) : L("已静音", "Muted", lang: lang))
                                .font(.system(size: 11.5))
                                .foregroundStyle(BentoTheme.textSecondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { appState.config.soundEnabled },
                            set: { v in appState.updateConfig { $0.soundEnabled = v } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(BentoTheme.accentBlue)
                    }
                }

                BentoCard(padding: 16) {
                    HStack {
                        ZStack {
                            Circle().fill(BentoTheme.accentGreen.opacity(0.18)).frame(width: 36, height: 36)
                            Image(systemName: "sparkles").foregroundStyle(BentoTheme.accentGreen)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("开始工作轻音", "Start Working Chime", lang: lang))
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(appState.config.workingSoundEnabled ? L("开始任务时轻声提示", "Soft ding when a task starts", lang: lang) : L("已关闭", "Disabled", lang: lang))
                                .font(.system(size: 11.5))
                                .foregroundStyle(BentoTheme.textSecondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { appState.config.workingSoundEnabled },
                            set: { v in appState.updateConfig { $0.workingSoundEnabled = v } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(BentoTheme.accentBlue)
                        .disabled(!appState.config.soundEnabled)
                    }
                }
            }

            // Sound & Notch Behavior Bento Card
            BentoCard(padding: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(L("提示音与刘海收起", "Sound & Notch Behavior", lang: lang))
                        .font(.system(size: 14, weight: .semibold))

                    HStack {
                        Text(L("开始工作轻音", "Start Sound", lang: lang)).frame(width: 110, alignment: .leading).foregroundStyle(BentoTheme.textSecondary)
                        Picker("", selection: Binding(
                            get: { appState.config.workingSoundName },
                            set: { v in appState.updateConfig { $0.workingSoundName = v } }
                        )) {
                            ForEach(SoundPlayer.systemSounds, id: \.self) { Text(SoundPlayer.displayName(for: $0, lang: lang)).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 180)
                        Button(L("试听", "Preview", lang: lang)) {
                            SoundPlayer.play(named: appState.config.workingSoundName, volume: Float(appState.config.workingSoundVolume))
                        }
                        .buttonStyle(.bordered)
                        Spacer()
                        Text(L("音量 \(Int((appState.config.workingSoundVolume * 100).rounded()))%", "Vol \(Int((appState.config.workingSoundVolume * 100).rounded()))%", lang: lang))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(BentoTheme.textSecondary)
                        Slider(
                            value: Binding(
                                get: { appState.config.workingSoundVolume },
                                set: { v in appState.updateConfig { $0.workingSoundVolume = (v * 20).rounded() / 20 } }
                            ),
                            in: 0.05...1.0
                        )
                        .frame(width: 140)
                        .tint(BentoTheme.accentBlue)
                    }
                    .disabled(!appState.config.soundEnabled || !appState.config.workingSoundEnabled)

                    Divider().overlay(Color.white.opacity(0.06))

                    HStack {
                        Text(L("完成强提醒音", "Done Sound", lang: lang)).frame(width: 110, alignment: .leading).foregroundStyle(BentoTheme.textSecondary)
                        Picker("", selection: Binding(
                            get: { appState.config.soundName },
                            set: { v in appState.updateConfig { $0.soundName = v } }
                        )) {
                            ForEach(SoundPlayer.systemSounds, id: \.self) { Text(SoundPlayer.displayName(for: $0, lang: lang)).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 180)
                        Button(L("试听", "Preview", lang: lang)) {
                            SoundPlayer.play(
                                named: appState.config.soundName,
                                volume: Float(appState.config.completedSoundVolume),
                                duration: appState.config.completedSoundDuration,
                                repeatCount: 1
                            )
                        }
                        .buttonStyle(.bordered)
                        Spacer()
                        Text(L("音量 \(Int((appState.config.completedSoundVolume * 100).rounded()))%", "Vol \(Int((appState.config.completedSoundVolume * 100).rounded()))%", lang: lang))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(BentoTheme.textSecondary)
                        Slider(
                            value: Binding(
                                get: { appState.config.completedSoundVolume },
                                set: { v in appState.updateConfig { $0.completedSoundVolume = (v * 20).rounded() / 20 } }
                            ),
                            in: 0.2...1.0
                        )
                        .frame(width: 140)
                        .tint(BentoTheme.accentBlue)
                    }
                    .disabled(!appState.config.soundEnabled)

                    HStack(spacing: 6) {
                        Text(L("内置铃声速听", "Built-in Chimes", lang: lang)).frame(width: 110, alignment: .leading).foregroundStyle(BentoTheme.textTertiary)
                        ForEach(SoundPlayer.customChimes, id: \.id) { sample in
                            let selected = appState.config.soundName == sample.id
                            Button(SoundPlayer.shortLabel(for: sample.id, lang: lang)) {
                                appState.updateConfig { $0.soundName = sample.id }
                                SoundPlayer.play(
                                    named: sample.id,
                                    volume: Float(appState.config.completedSoundVolume),
                                    duration: appState.config.completedSoundDuration,
                                    repeatCount: 1
                                )
                            }
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(selected ? .white : BentoTheme.textSecondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(selected ? BentoTheme.accentBlue : BentoTheme.cardBgElevated))
                            .buttonStyle(.plain)
                        }
                        Spacer(minLength: 4)
                        if SoundPlayer.isCustomChime(appState.config.soundName) {
                            Text(lang == .en ? String(format: "Len %.1fs", appState.config.completedSoundDuration) : String(format: "时长 %.1fs", appState.config.completedSoundDuration))
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(BentoTheme.textSecondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Slider(
                                value: Binding(
                                    get: { appState.config.completedSoundDuration },
                                    set: { v in appState.updateConfig { $0.completedSoundDuration = (v * 5).rounded() / 5 } }
                                ),
                                in: 0.8...3.4
                            )
                            .frame(width: 100)
                            .tint(BentoTheme.accentBlue)
                        }
                    }
                    .disabled(!appState.config.soundEnabled)

                    Divider().overlay(Color.white.opacity(0.06))

                    HStack {
                        Text(L("需操作提示音", "Attention Sound", lang: lang)).frame(width: 110, alignment: .leading).foregroundStyle(BentoTheme.textSecondary)
                        Picker("", selection: Binding(
                            get: { appState.config.attentionSoundName },
                            set: { v in appState.updateConfig { $0.attentionSoundName = v } }
                        )) {
                            ForEach(SoundPlayer.systemSounds, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 180)
                        Button(L("试听", "Preview", lang: lang)) {
                            SoundPlayer.play(named: appState.config.attentionSoundName, volume: Float(appState.config.completedSoundVolume))
                        }
                        .buttonStyle(.bordered)
                        Spacer()
                        Text(L("自动收起 \(Int(appState.config.displaySeconds)) 秒", "Auto-hide \(Int(appState.config.displaySeconds))s", lang: lang))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(BentoTheme.textSecondary)
                        Slider(
                            value: Binding(
                                get: { appState.config.displaySeconds },
                                set: { v in appState.updateConfig { $0.displaySeconds = v.rounded() } }
                            ),
                            in: 2...15
                        )
                        .frame(width: 140)
                        .tint(BentoTheme.accentBlue)
                    }
                    .disabled(!appState.config.soundEnabled)
                }
            }

            if AXSidebarNavigator.usesPerTargetPermission {
                BentoCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                permissionGuideTitle.fixedSize(horizontal: true, vertical: false)
                                Spacer(minLength: 0)
                                permissionSettingsLink.fixedSize(horizontal: true, vertical: false)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                permissionGuideTitle
                                permissionSettingsLink
                            }
                        }

                        permissionStep(1, title: L("打开系统设置", "Find the permission panel", lang: lang),
                                       detail: L("进入「隐私与安全 → 系统与 App 保护覆盖」。",
                                                 "Go to Privacy & Security → System & App Protection Override.", lang: lang))
                        permissionStep(2, title: L("找到 NotiHeader", "Find NotiHeader", lang: lang),
                                       detail: L("若未列出，先添加 NotiHeader，再点右侧 ⓘ。",
                                                 "Add NotiHeader if it isn’t listed, then click ⓘ.", lang: lang))
                        permissionStep(3, title: L("添加目标应用", "Add the target apps", lang: lang),
                                       detail: L("只添加需要精准定位的 Antigravity、千问或 Orca，设为「始终」。",
                                                 "Add only the Antigravity, Qianwen or Orca app you need and choose At Any Time.", lang: lang))
                        Text(L("已有授权自动识别，未授权仍可接收提醒并打开来源应用。",
                               "Existing permissions apply automatically. Without permission, alerts still open the source app.", lang: lang))
                            .font(.system(size: 11.5))
                            .foregroundStyle(BentoTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var permissionGuideTitle: some View {
        Text(L("精准跳转权限（可选）", "Precise jump permissions (optional)", lang: lang))
            .font(.system(size: 13, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }

    private var permissionSettingsLink: some View {
        Button {
            AXSidebarNavigator.openPermissionSettings()
        } label: {
            HStack(spacing: 4) {
                Text(L("打开系统设置", "Open System Settings", lang: lang))
                Image(systemName: "arrow.up.right").accessibilityHidden(true)
            }
        }
        .buttonStyle(.link)
        .font(.system(size: 12))
    }

    private func permissionStep(_ number: Int, title: String, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number).")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(BentoTheme.textSecondary)
                .frame(width: 18, alignment: .leading)
            (Text(title).fontWeight(.semibold) + Text(lang == .en ? ": " : "：") + Text(detail))
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Page 3: Hooks & Plugins

private struct HooksSettingsPageView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var vm: SettingsViewModel

    private var lang: AppLanguage { appState.config.language }

    var body: some View {
        VStack(spacing: 14) {
            // Connected Agents Bento Card
            BentoCard(padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(L("自动 Hook 与日志监听接入", "Automatic Hooks & Log Watchers", lang: lang))
                            .font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Button(L("检测并安装全部", "Detect & Install All", lang: lang)) {
                            let res = appState.installDetectedHooks()
                            let installed = res.filter(\.detected).map { "\($0.agentName): \($0.message)" }
                            vm.hookStatusBanner = installed.isEmpty
                                ? L("未检测到受支持的 AI 工具目录", "No supported AI agent directories detected", lang: lang)
                                : installed.joined(separator: lang == .en ? "; " : "；")
                            vm.hookCheckVersion += 1
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(BentoTheme.accentBlue)

                        Button(L("卸载全部 Hook", "Uninstall All", lang: lang)) {
                            let res = appState.uninstallAllHooks()
                            let removed = res.filter(\.changed).map(\.agentName)
                            vm.hookStatusBanner = removed.isEmpty
                                ? L("没有可卸载的 NotiHeader Hook", "No NotiHeader hooks found to uninstall", lang: lang)
                                : L("已卸载: \(removed.joined(separator: ", "))", "Uninstalled: \(removed.joined(separator: ", "))", lang: lang)
                            vm.hookCheckVersion += 1
                        }
                        .buttonStyle(.bordered)
                    }

                    let _ = vm.hookCheckVersion
                    let hookable = appState.registry.all.filter {
                        $0.id == DoubaoNativeStop.agentID || $0.hook?.installer != nil || $0.watch != nil
                    }
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(hookable) { spec in
                            let isDoubao = spec.id == DoubaoNativeStop.agentID
                            let isWatch = !isDoubao && spec.hook?.installer == nil && spec.watch != nil
                            let installed = !isDoubao && (isWatch || HookInstaller.isInstalled(spec: spec))
                            let status = isDoubao
                                ? (AppState.doubaoStopAvailable
                                   ? L("官方 Stop（需个人插件）", "Official Stop (personal plugin required)", lang: lang)
                                   : L("此构建不支持豆包提醒", "Alerts unavailable in this build", lang: lang))
                                : (isWatch ? L("日志监听中", "Watching logs", lang: lang)
                                   : (installed ? L("Hook 已安装", "Hook installed", lang: lang)
                                      : L("未安装", "Not installed", lang: lang)))
                            let muted = appState.config.mutedAgents.contains(spec.id)
                            HStack(spacing: 10) {
                                AgentBrandIconView(spec: spec, size: 36, showCLIBadge: spec.id == "codebuddy")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(StatsViewModel.localizedAgentName(spec, lang: lang))
                                        .font(.system(size: 13, weight: .semibold))
                                    Text(status)
                                        .font(.system(size: 11))
                                        .foregroundStyle(installed ? BentoTheme.accentGreen : BentoTheme.textTertiary)
                                }
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { !muted },
                                    set: { enabled in
                                        appState.updateConfig { cfg in
                                            cfg.mutedAgents.removeAll { $0 == spec.id }
                                            if !enabled { cfg.mutedAgents.append(spec.id) }
                                        }
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .tint(BentoTheme.accentBlue)
                                .help(muted ? L("已静音，点击开启提醒", "Muted — click to enable", lang: lang) : L("提醒已开启", "Alerts enabled", lang: lang))
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 12).fill(BentoTheme.cardBgElevated))
                        }
                    }

                    if !vm.hookStatusBanner.isEmpty {
                        Text(vm.hookStatusBanner)
                            .font(.system(size: 12))
                            .foregroundStyle(BentoTheme.textSecondary)
                    }
                }
            }
        }
    }
}

// MARK: - Page 4: Collection, Reporting & General Settings

private struct ReportingSettingsPageView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var vm: SettingsViewModel

    private var lang: AppLanguage { appState.config.language }

    var body: some View {
        VStack(spacing: 14) {
            // Local collection card
            BentoCard(padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(L("本地定时采集", "Local Token Collection", lang: lang))
                            .font(.system(size: 14, weight: .semibold))
                        Spacer()
                        if let t = appState.lastCollectTime {
                            Text(L("上次同步：\(t.formatted(date: .omitted, time: .standard))", "Last sync: \(t.formatted(date: .omitted, time: .standard))", lang: lang))
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(BentoTheme.textSecondary)
                        }
                    }
                    HStack(spacing: 10) {
                        Text(L("采集周期（秒）", "Interval (sec)", lang: lang)).foregroundStyle(BentoTheme.textSecondary)
                        TextField("", value: $vm.collectSeconds, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 80)
                        Button(L("应用", "Apply", lang: lang)) {
                            appState.updateConfig { $0.collectIntervalSeconds = max(15, vm.collectSeconds) }
                        }
                        .buttonStyle(.bordered)
                        Spacer()
                        Button(L("立即采集", "Sync Now", lang: lang)) { appState.collectNow(rescan: false) }
                            .buttonStyle(.borderedProminent)
                            .tint(BentoTheme.accentBlue)
                        Button(L("全量重扫", "Full Rescan", lang: lang)) { appState.collectNow(rescan: true) }
                            .buttonStyle(.bordered)
                    }
                }
            }

            // Optional Remote HTTP Reporting Card
            BentoCard(padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L("可选：远端定时 HTTP 上报（留空即纯本地运行）", "Optional: Remote HTTP Reporting (leave blank for local-only)", lang: lang))
                        .font(.system(size: 14, weight: .semibold))

                    VStack(spacing: 10) {
                        HStack {
                            Text(L("上报 URL", "Endpoint URL", lang: lang)).frame(width: 96, alignment: .leading).foregroundStyle(BentoTheme.textSecondary)
                            TextField(L("https://example.com/api/tokens（非本机需 HTTPS）", "https://example.com/api/tokens (HTTPS required for remote)", lang: lang), text: $vm.reportURL)
                                .textFieldStyle(.roundedBorder)
                        }
                        HStack {
                            Text("Bearer Token").frame(width: 96, alignment: .leading).foregroundStyle(BentoTheme.textSecondary)
                            SecureField(L("可选，独立 0600 文件存储", "Optional, stored in a 0600 local secret file", lang: lang), text: $vm.reportToken)
                                .textFieldStyle(.roundedBorder)
                        }
                        HStack {
                            Text(L("上报间隔", "Interval", lang: lang)).frame(width: 96, alignment: .leading).foregroundStyle(BentoTheme.textSecondary)
                            TextField("", value: $vm.reportMinutes, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 80)
                            Text(L("分钟", "min", lang: lang)).foregroundStyle(BentoTheme.textSecondary)
                            Spacer()
                            Toggle(L("仅上报项目目录名（隐藏本机路径）", "Send project basename only (hide local path)", lang: lang), isOn: Binding(
                                get: { appState.config.reportAnonymizeProject },
                                set: { v in appState.updateConfig { $0.reportAnonymizeProject = v } }
                            ))
                            .toggleStyle(.switch)
                            .tint(BentoTheme.accentBlue)
                        }
                    }

                    HStack(spacing: 10) {
                        Button(L("保存配置", "Save", lang: lang)) { saveReportConfig() }
                            .buttonStyle(.bordered)
                        Button(L("立即上报增量", "Report Delta Now", lang: lang)) {
                            saveReportConfig()
                            appState.reportNow(fullHistory: false)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(BentoTheme.accentBlue)
                        .disabled(vm.reportURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || appState.isReporting)

                        Button(L("一次性上报全部历史", "Report All History", lang: lang)) {
                            saveReportConfig()
                            appState.reportNow(fullHistory: true)
                        }
                        .buttonStyle(.bordered)
                        .disabled(vm.reportURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || appState.isReporting)
                    }

                    if let msg = appState.lastReportMessage {
                        Text(msg).font(.system(size: 12)).foregroundStyle(BentoTheme.textSecondary)
                    }
                }
            }

            // General: Language, Launch at Login & Updates Card
            BentoCard(padding: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(L("通用与更新", "General & Updates", lang: lang))
                            .font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Text(L("当前版本 v\(UpdateChecker.currentVersion)", "Version v\(UpdateChecker.currentVersion)", lang: lang))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(BentoTheme.textSecondary)
                    }

                    // Language switcher row
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("界面语言", "Language", lang: lang))
                                .font(.system(size: 13, weight: .medium))
                            Text(L("切换中文或英文界面，立即生效", "Switch between Chinese and English immediately", lang: lang))
                                .font(.system(size: 11))
                                .foregroundStyle(BentoTheme.textTertiary)
                        }
                        Spacer()
                        HStack(spacing: 4) {
                            ForEach(AppLanguage.allCases) { option in
                                let selected = appState.config.language == option
                                Button {
                                    appState.updateConfig { $0.language = option }
                                } label: {
                                    Text(option.displayName)
                                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                        .foregroundStyle(selected ? .white : BentoTheme.textSecondary)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 6)
                                        .background(Capsule().fill(selected ? BentoTheme.accentBlue : Color.clear))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(3)
                        .background(
                            Capsule()
                                .fill(BentoTheme.cardBg)
                                .overlay(Capsule().stroke(BentoTheme.cardBorder, lineWidth: 1))
                        )
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12).fill(BentoTheme.cardBgElevated))

                    HStack(spacing: 16) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("开机自启动", "Launch at Login", lang: lang))
                                    .font(.system(size: 13, weight: .medium))
                                Text(
                                    Paths.isDevMode
                                        ? L("Dev 模式下禁用，避免影响线上版开机自启", "Disabled in Dev mode to avoid conflicting with production", lang: lang)
                                        : L("登录 macOS 时自动在后台运行", "Start automatically when you log in", lang: lang)
                                )
                                .font(.system(size: 11))
                                .foregroundStyle(BentoTheme.textTertiary)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { Paths.isDevMode ? false : vm.launchAtLogin },
                                set: { vm.setLaunchAtLogin($0) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .tint(BentoTheme.accentBlue)
                            .disabled(Paths.isDevMode)
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(BentoTheme.cardBgElevated))

                        if !appState.usesTrustedUpdater {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L("自动检查更新", "Auto-Check Updates", lang: lang))
                                        .font(.system(size: 13, weight: .medium))
                                    Text(L("启动时仅检查版本；下载后须手动安装", "Checks on launch; downloaded updates must be installed manually", lang: lang))
                                        .font(.system(size: 11))
                                        .foregroundStyle(BentoTheme.textTertiary)
                                }
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { appState.config.autoCheckUpdates },
                                    set: { v in appState.updateConfig { $0.autoCheckUpdates = v } }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .tint(BentoTheme.accentBlue)
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 12).fill(BentoTheme.cardBgElevated))
                        }
                    }

                    HStack(spacing: 10) {
                        Button(appState.isCheckingUpdate ? L("检查中...", "Checking...", lang: lang) : L("立即检查更新", "Check for Updates", lang: lang)) {
                            appState.checkForUpdates(interactive: true)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(BentoTheme.accentBlue)
                        .disabled(appState.isCheckingUpdate)

                        if let rel = appState.latestRelease {
                            if !appState.usesTrustedUpdater, let download = rel.downloadURL {
                                Button(L("下载通用 ZIP（手动安装）", "Download Universal ZIP (manual install)", lang: lang)) {
                                    NSWorkspace.shared.open(download)
                                }
                                .buttonStyle(.bordered)
                            }
                            Button(L("查看发布说明 v\(rel.version)", "Release Notes v\(rel.version)", lang: lang)) {
                                NSWorkspace.shared.open(rel.pageURL)
                            }
                            .buttonStyle(.bordered)
                        }

                        if let msg = appState.lastUpdateMessage {
                            Text(msg)
                                .font(.system(size: 12))
                                .foregroundStyle(appState.latestRelease != nil ? BentoTheme.accentGreen : BentoTheme.textSecondary)
                        }
                    }

                    if let err = vm.launchAtLoginError {
                        Text(err)
                            .font(.system(size: 11.5))
                            .foregroundStyle(BentoTheme.accentOrange)
                    }
                }
            }
        }
    }

    private func saveReportConfig() {
        appState.updateConfig {
            $0.reportURL = vm.reportURL.trimmingCharacters(in: .whitespacesAndNewlines)
            $0.reportToken = vm.reportToken
            $0.reportIntervalMinutes = max(1, vm.reportMinutes)
        }
    }
}

// MARK: - Official Agent Brand Icon Loader

@MainActor
private enum AgentBrandIconCache {
    private static var cache: [String: NSImage] = [:]

    static func image(for spec: AgentSpec) -> NSImage? {
        if let hit = cache[spec.id] { return hit }

        // 1. Prefer bundled official PNG icon inside NotiHeader.app/Contents/Resources/AgentIcons/<id>.png.
        if let resURL = Bundle.main.resourceURL?
            .appendingPathComponent("AgentIcons", isDirectory: true)
            .appendingPathComponent("\(spec.id).png"),
           let img = NSImage(contentsOf: resURL) {
            cache[spec.id] = img
            return img
        }

        // 2. Fallback to the installed macOS app icon for any bundleID in the spec (covers user JSON plugins too).
        for bid in spec.bundleIDs ?? [] {
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                let img = NSWorkspace.shared.icon(forFile: appURL.path)
                img.size = NSSize(width: 128, height: 128)
                cache[spec.id] = img
                return img
            }
        }
        return nil
    }
}

private struct AgentBrandIconView: View {
    let spec: AgentSpec
    let size: CGFloat
    var showCLIBadge: Bool = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let nsImage = AgentBrandIconCache.image(for: spec) {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                        .fill(Color(hex: spec.color ?? "#2B7FFF").opacity(0.18))
                        .frame(width: size, height: size)
                    Image(systemName: spec.icon ?? "terminal")
                        .font(.system(size: size * 0.48, weight: .semibold))
                        .foregroundStyle(Color(hex: spec.color ?? "#2B7FFF"))
                }
            }

            if showCLIBadge {
                Text("CLI")
                    .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color(hex: "#0F172A")))
                    .overlay(Capsule().stroke(Color.white.opacity(0.35), lineWidth: 0.7))
                    .offset(x: 3, y: 2)
            }
        }
        .frame(width: size, height: size)
    }
}
