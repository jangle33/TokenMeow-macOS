import Foundation
import TokenMeowCore

/// One presentation boundary for status, panel, tooltips and accessibility.
enum TokenText {
    static func compact(_ value: Int128?) -> String {
        guard let value, value >= 0 else { return "—" }
        // Choose the unit first. One hundredth is an integral number of
        // tokens, so even Int128.max needs neither scaling up nor a Double.
        let step: Int128
        let suffix: String
        let ceiling: Int128
        switch value {
        case 100_000_000...: (step, suffix, ceiling) = (1_000_000, "亿", .max)
        case 1_000_000...: (step, suffix, ceiling) = (10_000, "M", 9_999)
        case 1000...: (step, suffix, ceiling) = (10, "K", 99_999)
        default: return String(value)
        }
        let parts = value.quotientAndRemainder(dividingBy: step)
        let cents = min(ceiling, parts.quotient + (parts.remainder >= step / 2 ? 1 : 0))
        var text = String(cents / 100)
        if cents % 100 != 0 {
            text += "." + String((cents / 10) % 10)
            if cents % 10 != 0 { text += String(cents % 10) }
        }
        return text + suffix
    }

    static func exact(_ value: Int128) -> String {
        guard value >= 0 else { return "—" }
        var output = ""
        for (offset, char) in String(value).reversed().enumerated() {
            if offset > 0, offset.isMultiple(of: 3) { output.append(",") }
            output.append(char)
        }
        return String(output.reversed()) + " Token"
    }

    static func percent(_ share: UsageShare) -> String {
        guard share.denominator > 0, share.numerator >= 0, share.numerator <= share.denominator else { return "—" }
        return percent(share.numerator, of: share.denominator)
    }

    private static func percent(_ numerator: Int128, of denominator: Int128) -> String {
        // Growth can exceed 100%. Bound both the label and the full-width quotient.
        if numerator / denominator >= 10_000 { return "≥1,000,000%" }
        let scaled = numerator.multipliedFullWidth(by: 1000)
        let parts = denominator.dividingFullWidth(scaled)
        let tenths = parts.quotient + (parts.remainder >= denominator - parts.remainder ? 1 : 0)
        if tenths == 0 && numerator > 0 { return "<0.1%" }
        if tenths == 1000 && numerator < denominator { return ">99.9%" }
        return tenths % 10 == 0 ? "\(tenths / 10)%" : "\(tenths / 10).\(tenths % 10)%"
    }

    static func comparison(_ value: TodayComparison) -> String {
        switch value {
        case let .change(delta, baseline):
            guard baseline > 0, delta >= -baseline else { return "昨日同期基数无效，暂不比较" }
            if delta == 0 { return "与昨日同一时刻持平" }
            let direction = delta > 0 ? "增加" : "减少"
            return "较昨日同一时刻\(direction) " + percent(abs(delta), of: baseline)
        case .noMatchingTime: return "昨日无对应时刻，暂不比较"
        case .noToday: return "今日暂无记录，暂不比较"
        case .noYesterday: return "昨日同期无记录，暂不比较"
        case .zeroBaseline: return "昨日同期用量为零，暂不比较"
        case .sourceUnavailable: return "用量来源不可用，暂不比较"
        case .differentSources: return "两段记录来源不同，暂不比较"
        case .cached: return "含历史缓存，暂不比较"
        case .provisional: return "含暂计用量，暂不比较"
        }
    }
}

extension UsagePeriod {
    var title: String { self == .today ? "今日" : "近 \(rawValue) 天" }
}

extension PeriodReport {
    var dateLabel: String {
        let includeYear = localStart.year != localEnd.year
        func date(_ parts: DateComponents) -> String {
            let prefix = includeYear ? "\(parts.year ?? 0) 年 " : ""
            return "\(prefix)\(parts.month ?? 0) 月 \(parts.day ?? 0) 日"
        }
        return (period == .today ? date(localStart) : date(localStart) + " – " + date(localEnd)) + " · Token"
    }

    var summary: String {
        switch state {
        case .observed: "按可见记录统计"
        case .empty: "这段时间还没有用量记录"
        case .unavailable: "暂时没有可读取的用量来源"
        case .cachedOnly: "来源已中断，当前仅显示历史缓存"
        case .partial: total == nil ? "这段时间没有可核实的记录" : "部分记录或来源不完整"
        }
    }

    var coverageHint: String? {
        let statuses = tools.values.map(\.availability) + [orca]
        if state == .cachedOnly { return "仅缓存" }
        if statuses.contains(.inaccessible) || statuses.contains(.cachedOnly) { return "来源中断" }
        if statuses.contains(.notDetected) { return "来源不全" }
        if statuses.contains(.partial) { return "部分可用" }
        return nil
    }
}

extension Source {
    var title: String {
        switch self {
        case .codex: "Codex"
        case .claudeCode: "Claude Code"
        case .orca: "Orca"
        }
    }
}

extension Availability {
    var title: String {
        switch self {
        case .available: "可读取"
        case .partial: "部分可用"
        case .cachedOnly: "仅有缓存"
        case .inaccessible: "无法访问"
        case .notDetected: "未检测到"
        case .noObservations: "未发现记录"
        }
    }
}

struct UsageDisplay {
    var statistics: UsageStatistics?
    var updated: Date?
    var refreshing = false
    var failed = false
    var cat: CatPose = .resting
    var reminder = ReminderStatus()

    var today: String {
        if let amount = statistics?.today.total { return TokenText.compact(amount.tokens) }
        return refreshing && statistics == nil ? "…" : "—"
    }

    var comparison: String? {
        guard let statistics else { return nil }
        if failed { return "更新失败，暂不比较" }
        if refreshing { return "正在更新昨日同期对比…" }
        return TokenText.comparison(statistics.todayComparison)
    }

    var statusHint: String {
        let failure = "刷新失败，请展开重试"
        guard let report = statistics?.today else {
            return "Token喵 · " + (failed ? failure : "正在读取本地记录")
        }
        guard let amount = report.total else { return "今日 · " + (failed ? failure : report.summary) }
        let note = failed ? "刷新失败，显示上次结果" : report.summary
        let alert = reminder.reached ? " · " + reminder.message : ""
        return "\(TokenText.exact(amount.tokens))\n今日 · \(note)" + alert
    }

    var updateLabel: String {
        if refreshing { return "更新中…" }
        if failed { return "更新失败" }
        guard let updated else { return "未更新" }
        let calendar = statistics?.today.calendar ?? .current
        let parts = calendar.dateComponents([.hour, .minute], from: updated)
        return String(format: "%02d:%02d 更新", parts.hour ?? 0, parts.minute ?? 0)
    }
}

/// A local date survives a moving window and changes in UTC offset. A switch
/// to a different calendar must not reinterpret the old date's components.
struct LocalDay: Equatable {
    let calendar: Calendar.Identifier
    let parts: DateComponents

    init(_ date: Date, in calendar: Calendar) {
        self.calendar = calendar.identifier
        parts = calendar.dateComponents([.era, .year, .month, .day, .isLeapMonth], from: date)
    }

    var tick: String { "\(parts.month ?? 0)/\(parts.day ?? 0)" }
    var short: String { "\(parts.month ?? 0) 月 \(parts.day ?? 0) 日" }
    var full: String { "\(parts.year ?? 0) 年 " + short }
}

extension DayUsage {
    func hint(in calendar: Calendar) -> String {
        let amount = total.map { TokenText.exact($0.tokens) } ?? "无记录"
        return amount + "\n" + LocalDay(start, in: calendar).full
    }
}
