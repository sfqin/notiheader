import Foundation

public enum StatsPeriod: String, CaseIterable, Identifiable, Sendable {
    case day     // 今天：展示每个小时明细
    case daily   // 按日：展示所选月份每天的消耗
    case month   // 按月：展示所选年份每个月的消耗
    case all     // 全部：全部历史按月统计

    public var id: String { rawValue }

    public var title: String { title(lang: .zh) }

    public func title(lang: AppLanguage) -> String {
        switch self {
        case .day:   return L("今天", "Today", lang: lang)
        case .daily: return L("按日", "Daily", lang: lang)
        case .month: return L("按月", "Monthly", lang: lang)
        case .all:   return L("全部", "All", lang: lang)
        }
    }

    public var bucket: Bucket {
        switch self {
        case .day:   return .hour
        case .daily: return .day
        case .month: return .month
        case .all:   return .month
        }
    }

    /// Computes `[start, end)` for `referenceDate` shifted by `offset` periods (0 = current, -1 = previous).
    public func range(offset: Int = 0, now: Date = Date(), calendar: Calendar = .current) -> (start: Date, end: Date) {
        switch self {
        case .day:
            let today = calendar.startOfDay(for: now)
            let start = calendar.date(byAdding: .day, value: offset, to: today) ?? today
            let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
            return (start, end)
        case .daily:
            let comps = calendar.dateComponents([.year, .month], from: now)
            let monthStart = calendar.date(from: comps) ?? calendar.startOfDay(for: now)
            let start = calendar.date(byAdding: .month, value: offset, to: monthStart) ?? monthStart
            let end = calendar.date(byAdding: .month, value: 1, to: start) ?? start.addingTimeInterval(30 * 86400)
            return (start, end)
        case .month:
            let comps = calendar.dateComponents([.year], from: now)
            let yearStart = calendar.date(from: comps) ?? calendar.startOfDay(for: now)
            let start = calendar.date(byAdding: .year, value: offset, to: yearStart) ?? yearStart
            let end = calendar.date(byAdding: .year, value: 1, to: start) ?? start.addingTimeInterval(365 * 86400)
            return (start, end)
        case .all:
            let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(86400)
            return (Date(timeIntervalSince1970: 0), end)
        }
    }

    public func label(offset: Int = 0, now: Date = Date(), calendar: Calendar = .current, lang: AppLanguage = .zh) -> String {
        let (start, _) = range(offset: offset, now: now, calendar: calendar)
        let df = DateFormatter()
        df.locale = Locale(identifier: lang == .en ? "en_US_POSIX" : "zh_CN")
        switch self {
        case .day:
            if offset == 0 {
                df.dateFormat = lang == .en ? "yyyy-MM-dd ('Today')" : "yyyy-MM-dd (今天)"
                return df.string(from: start)
            }
            if offset == -1 {
                df.dateFormat = lang == .en ? "yyyy-MM-dd ('Yesterday')" : "yyyy-MM-dd (昨天)"
                return df.string(from: start)
            }
            df.dateFormat = "yyyy-MM-dd"
            return df.string(from: start)
        case .daily:
            df.dateFormat = lang == .en ? "MMM yyyy" : "yyyy 年 MM 月"
            return df.string(from: start)
        case .month:
            df.dateFormat = lang == .en ? "yyyy" : "yyyy 年"
            return df.string(from: start)
        case .all:
            return L("全部历史", "All Time", lang: lang)
        }
    }
}

public enum TokenFormat {
    public static func compact(_ n: Int64) -> String {
        let absN = Double(abs(n))
        let sign = n < 0 ? "-" : ""
        switch absN {
        case 1_000_000_000...: return String(format: "%@%.2fB", sign, absN / 1_000_000_000)
        case 1_000_000...:     return String(format: "%@%.2fM", sign, absN / 1_000_000)
        case 1_000...:         return String(format: "%@%.1fK", sign, absN / 1_000)
        default:               return "\(n)"
        }
    }

    public static func exact(_ n: Int64) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }
}
