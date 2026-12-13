import Charts
import Combine
import SwiftUI
import NotiCore

@MainActor
final class StatsViewModel: ObservableObject {
    @Published var period: StatsPeriod = .day {
        didSet { if period != oldValue { offset = 0; reload() } }
    }
    @Published var offset: Int = 0 {
        didSet { if offset != oldValue { reload() } }
    }
    @Published var groupBy: GroupBy = .agent {
        didSet { if groupBy != oldValue { reload() } }
    }
    @Published var totals: TokenTotals = TokenTotals()
    @Published var breakdown: [BreakdownRow] = []
    @Published var chartPoints: [ChartItem] = []
    @Published var rangeStart: Date = Date()
    @Published var rangeEnd: Date = Date()
    @Published var hoveredBucket: Date?
    @Published var hoverPlotRatio: CGFloat = 0.5

    struct ChartItem: Identifiable {
        let id: String
        let bucket: Date
        let seriesKey: String
        let displayKey: String
        let tokens: Int64
    }

    let appState: AppState
    private var cancellables = Set<AnyCancellable>()

    init(appState: AppState) {
        self.appState = appState
        appState.$statsVersion
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reload() }
            .store(in: &cancellables)
        appState.$config
            .map(\.language)
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reload() }
            .store(in: &cancellables)
        reload()
    }

    func displayName(for key: String) -> String {
        let lang = appState.config.language
        switch groupBy {
        case .agent:
            return Self.localizedAgentName(appState.registry.display(key), lang: lang)
        case .project:
            return key.isEmpty ? L("(未知项目)", "(Unknown Project)", lang: lang) : EventProcessor.shortProjectName(key)
        case .model:
            return key.isEmpty ? "unknown" : key
        }
    }

    static func localizedAgentName(_ spec: AgentSpec, lang: AppLanguage) -> String {
        guard lang == .en else { return spec.name }
        switch spec.id {
        case "qwen":   return "Qwen"
        case "doubao": return "DoubaoWork"
        default:       return spec.name
        }
    }

    func reload() {
        let (start, end) = period.range(offset: offset)
        totals = appState.store.totals(from: start, to: end)
        let rows = appState.store.breakdown(from: start, to: end, by: groupBy)
        breakdown = rows

        let rawSeries = appState.store.series(from: start, to: end, bucket: period.bucket, by: groupBy)
        if period == .all, let firstDate = rawSeries.first?.bucketStart, let lastDate = rawSeries.last?.bucketStart {
            rangeStart = firstDate
            rangeEnd = Calendar.current.date(byAdding: .month, value: 1, to: lastDate) ?? lastDate.addingTimeInterval(31 * 86400)
        } else {
            rangeStart = start
            rangeEnd = end
        }
        let topKeys = Set(rows.prefix(6).map(\.key))
        var merged: [String: (Date, String, Int64)] = [:]
        for p in rawSeries {
            let bucketKey = topKeys.contains(p.key) ? p.key : "__other__"
            let id = "\(p.bucketStart.timeIntervalSince1970)|\(bucketKey)"
            if let existing = merged[id] {
                merged[id] = (existing.0, existing.1, existing.2 + p.totals.total)
            } else {
                merged[id] = (p.bucketStart, bucketKey, p.totals.total)
            }
        }
        chartPoints = merged.values
            .sorted { $0.0 < $1.0 }
            .map { bucket, key, value in
                let label = key == "__other__" ? "其他" : displayName(for: key)
                return ChartItem(id: "\(bucket.timeIntervalSince1970)|\(key)", bucket: bucket, seriesKey: key, displayKey: label, tokens: value)
            }
    }
}

struct StatsView: View {
    @ObservedObject var vm: StatsViewModel

    var body: some View {
        VStack(spacing: 14) {
            headerControls
            summaryCards
            chartSection
            breakdownSection
        }
        .padding(18)
        .frame(minWidth: 720, minHeight: 540)
    }

    private var headerControls: some View {
        HStack(spacing: 12) {
            Picker("周期", selection: $vm.period) {
                ForEach(StatsPeriod.allCases) { p in
                    Text(p.title).tag(p)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 180)

            HStack(spacing: 6) {
                Button { vm.offset -= 1 } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.bordered)
                    .disabled(vm.period == .all)
                Text(vm.period.label(offset: vm.offset))
                    .font(.system(size: 13, weight: .semibold))
                    .frame(minWidth: 140)
                    .multilineTextAlignment(.center)
                Button { vm.offset += 1 } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.bordered)
                    .disabled(vm.period == .all || vm.offset >= 0)
                if vm.period != .all && vm.offset != 0 {
                    Button("当前") { vm.offset = 0 }
                        .buttonStyle(.bordered)
                }
            }

            Spacer()

            Picker("维度", selection: $vm.groupBy) {
                ForEach(GroupBy.allCases) { g in
                    Text("按\(g.title)").tag(g)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 200)

            Button {
                vm.appState.collectNow()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("立即重新采集本地日志")
        }
    }

    private var summaryCards: some View {
        HStack(spacing: 10) {
            MetricCard(title: "总消耗", value: TokenFormat.compact(vm.totals.total), sub: "\(vm.totals.calls) 次调用", accent: .accentColor)
            MetricCard(title: "输入 (不含缓存)", value: TokenFormat.compact(vm.totals.input), sub: TokenFormat.exact(vm.totals.input), accent: Color(hex: "#4C8DF6"))
            MetricCard(title: "输出", value: TokenFormat.compact(vm.totals.output), sub: TokenFormat.exact(vm.totals.output), accent: Color(hex: "#34C759"))
            MetricCard(title: "缓存读取", value: TokenFormat.compact(vm.totals.cacheRead), sub: "写缓存 \(TokenFormat.compact(vm.totals.cacheWrite))", accent: Color(hex: "#FF9F0A"))
        }
    }

    private var chartSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(vm.period == .day ? "今日每小时消耗" : (vm.period == .daily ? "每日消耗趋势" : "每月消耗趋势"))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)

            if vm.chartPoints.isEmpty || vm.totals.total == 0 {
                ContentUnavailableView("该时段暂无 Token 记录", systemImage: "chart.bar", description: Text("使用 AI 工具后会自动采集并展示"))
                    .frame(height: 190)
            } else {
                let unit: Calendar.Component = vm.period.bucket == .hour ? .hour : (vm.period.bucket == .day ? .day : .month)
                Chart(vm.chartPoints) { item in
                    BarMark(
                        x: .value("时间", item.bucket, unit: unit),
                        y: .value("Tokens", item.tokens)
                    )
                    .foregroundStyle(by: .value(vm.groupBy.title, item.displayKey))
                    .cornerRadius(3)
                }
                .chartXScale(domain: vm.rangeStart...vm.rangeEnd)
                .chartXAxis {
                    if vm.period == .day {
                        AxisMarks(values: .stride(by: .hour, count: 3)) { _ in
                            AxisGridLine()
                            AxisValueLabel(format: .dateTime.hour(.twoDigits(amPM: .omitted)))
                        }
                    } else {
                        AxisMarks(values: .automatic(desiredCount: 7)) { _ in
                            AxisGridLine()
                            AxisValueLabel(format: .dateTime.month(.twoDigits).day(.twoDigits))
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { val in
                        AxisGridLine()
                        if let n = val.as(Int64.self) {
                            AxisValueLabel { Text(TokenFormat.compact(n)) }
                        }
                    }
                }
                .frame(height: 195)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var breakdownSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("按\(vm.groupBy.title)明细")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)

            if vm.breakdown.isEmpty {
                Text("暂无数据").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 80)
            } else {
                List(vm.breakdown) { row in
                    HStack(spacing: 10) {
                        Text(vm.displayName(for: row.key))
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(row.key)
                        Spacer()
                        statCol("输入", TokenFormat.compact(row.totals.input), width: 66)
                        statCol("输出", TokenFormat.compact(row.totals.output), width: 66)
                        statCol("缓存读", TokenFormat.compact(row.totals.cacheRead), width: 70)
                        statCol("调用", "\(row.totals.calls)", width: 48)
                        Text(TokenFormat.compact(row.totals.total))
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            .frame(width: 72, alignment: .trailing)
                        Text(shareText(row.totals.total))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func statCol(_ label: String, _ value: String, width: CGFloat) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(value).font(.system(size: 11.5, design: .monospaced))
            Text(label).font(.system(size: 9.5)).foregroundStyle(.tertiary)
        }
        .frame(width: width, alignment: .trailing)
    }

    private func shareText(_ value: Int64) -> String {
        guard vm.totals.total > 0 else { return "0%" }
        let pct = Double(value) * 100.0 / Double(vm.totals.total)
        return pct < 0.1 && value > 0 ? "<0.1%" : String(format: "%.1f%%", pct)
    }
}

private struct MetricCard: View {
    let title: String
    let value: String
    let sub: String
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(accent)
            Text(sub)
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }
}
