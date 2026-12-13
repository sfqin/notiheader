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
        let lang = appState.config.language
        chartPoints = merged.values
            .sorted { $0.0 < $1.0 }
            .map { bucket, key, value in
                let label = key == "__other__" ? L("其他", "Other", lang: lang) : displayName(for: key)
                return ChartItem(id: "\(bucket.timeIntervalSince1970)|\(key)", bucket: bucket, seriesKey: key, displayKey: label, tokens: value)
            }
    }
}
