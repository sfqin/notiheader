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
    @Published var chartSeries: [ChartSeriesDescriptor] = []
    @Published var chartPoints: [ChartItem] = []
    @Published var projectModels: [String: [BreakdownRow]] = [:]
    @Published var expandedProjects: Set<String> = []
    @Published var hoveredProjectKey: String?
    @Published var hoveredNameTooltipID: String?
    @Published var breakdownNameColumnWidth: CGFloat = 220
    @Published var rangeStart: Date = Date()
    @Published var rangeEnd: Date = Date()
    @Published var hoveredBucket: Date?
    @Published var hoverPlotRatio: CGFloat = 0.5

    typealias ChartItem = ChartPointData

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

    func disambiguatedDisplayName(for key: String) -> String {
        guard groupBy == .project, !key.isEmpty else { return displayName(for: key) }
        let clean = key.hasSuffix("/") && key.count > 1 ? String(key.dropLast()) : key
        let url = URL(fileURLWithPath: clean)
        let parent = url.deletingLastPathComponent().lastPathComponent
        let last = url.lastPathComponent
        if !parent.isEmpty && parent != "/" {
            return "\(parent)/\(last)"
        }
        return displayName(for: key)
    }

    func toggleProjectExpanded(_ projectKey: String) {
        if expandedProjects.contains(projectKey) {
            expandedProjects.remove(projectKey)
        } else {
            expandedProjects.insert(projectKey)
        }
    }

    func models(forProject key: String) -> [BreakdownRow] {
        projectModels[key] ?? []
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

        if groupBy == .project {
            projectModels = appState.store.nestedBreakdown(from: start, to: end, by: .project, then: .model)
            let validKeys = Set(rows.map(\.key))
            expandedProjects.formIntersection(validKeys)
            if let hovered = hoveredProjectKey, !validKeys.contains(hovered) {
                hoveredProjectKey = nil
            }
        } else {
            projectModels = [:]
            expandedProjects.removeAll()
            hoveredProjectKey = nil
        }
        hoveredNameTooltipID = nil

        let rawSeries = appState.store.series(from: start, to: end, bucket: period.bucket, by: groupBy)
        if period == .all, let firstDate = rawSeries.first?.bucketStart, let lastDate = rawSeries.last?.bucketStart {
            rangeStart = firstDate
            rangeEnd = Calendar.current.date(byAdding: .month, value: 1, to: lastDate) ?? lastDate.addingTimeInterval(31 * 86400)
        } else {
            rangeStart = start
            rangeEnd = end
        }
        let lang = appState.config.language
        let built = ChartSeriesBuilder.build(
            breakdown: rows,
            rawSeries: rawSeries,
            topLimit: 6,
            otherLabel: L("其他", "Other", lang: lang),
            labelForKey: { self.displayName(for: $0) },
            disambiguatedLabelForKey: { self.disambiguatedDisplayName(for: $0) }
        )
        chartSeries = built.series
        chartPoints = built.points
    }
}
