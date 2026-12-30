import Foundation

public enum UsagePeriod: Int, CaseIterable, Sendable {
    case today = 1, last7Days = 7, last30Days = 30
}

public enum StatisticsError: Error, Equatable {
    case invalidCalendarRange, invalidEvent
}

/// A missing total is distinct from a measured value. Even an observed day
/// establishes only that some usage was visible on that date.
public enum PeriodState: Sendable {
    case observed, empty, partial, cachedOnly, unavailable
}

public struct ToolCoverage: Sendable {
    /// Whole-source status at collection time. Dates and amounts are window-local.
    public let availability: Availability
    public let observedDays: [Date]
    public let amount: UsageAmount?
}

public struct UsageStatistics: Sendable {
    public let today: PeriodReport
    public let hourly: [HourUsage]
    public let todayComparison: TodayComparison
    package let activity: ActivityEvidence
    public let last7Days: PeriodReport
    public let last30Days: PeriodReport

    public subscript(_ period: UsagePeriod) -> PeriodReport {
        switch period {
        case .today: today
        case .last7Days: last7Days
        case .last30Days: last30Days
        }
    }
}

public struct DayUsage: Sendable, Equatable {
    public let start: Date
    public let total: UsageAmount?
    /// Shares use this day's observed total, even in a multi-day report.
    public let byModel: [ModelUsage]
}

public struct PeriodReport: Sendable {
    public let period: UsagePeriod
    public let calendar: Calendar
    public let start: Date
    public let asOf: Date
    public var localStart: DateComponents { calendar.dateComponents(in: calendar.timeZone, from: start) }
    public var localEnd: DateComponents { calendar.dateComponents(in: calendar.timeZone, from: asOf) }
    /// Ascending local day starts, including dates with no observation.
    public let daily: [DayUsage]
    public var days: [Date] { daily.map(\.start) }
    public let observedDays: [Date]
    public let state: PeriodState
    public let tools: [Source: ToolCoverage]
    /// Orca supplies attribution only and never contributes a second token count.
    public let orca: Availability
    public let total: UsageAmount?
    public let byModel: [ModelUsage]
}

public extension Snapshot {
    /// Re-evaluate on a clock, calendar or time-zone change. Input events have
    /// already been reconciled across files and dates by the collector.
    func statistics(asOf now: Date = .now, calendar supplied: Calendar = .current) throws -> UsageStatistics {
        let calendar = supplied == .autoupdatingCurrent ? Calendar.current : supplied
        guard now.timeIntervalSinceReferenceDate.isFinite else { throw StatisticsError.invalidCalendarRange }
        var dates = [calendar.startOfDay(for: now)]
        while dates.count < UsagePeriod.last30Days.rawValue {
            guard let day = dates.last, let previous = calendar.date(byAdding: .day, value: -1, to: day)
            else { throw StatisticsError.invalidCalendarRange }
            // Midnight itself may be skipped. Do not carry the resulting 01:00
            // into adjacent days.
            let start = calendar.startOfDay(for: previous)
            guard start < day else { throw StatisticsError.invalidCalendarRange }
            dates.append(start)
        }

        let slots = try HourSlot.day(containing: now, calendar: calendar)
        var hours = Array(repeating: Ledger(), count: slots.count)
        let cutoff = calendar.sameTime(as: now, on: dates[1])
        var activity = ActivityEvidence(ids: withheld)
        let boundary = now.addingTimeInterval(-ActivityEvidence.window)
        var yesterday: [Source: UsageAmount] = [:]
        var buckets = Array(repeating: Ledger(), count: dates.count)
        for event in events {
            // The same reconciled message may be retimed from outside even
            // the monthly report. Its identity must precede all date filters.
            activity.recordID(event)
            guard event.time <= now, let day = dates.firstIndex(where: { $0 <= event.time }) else { continue }
            guard event.tool != .orca, event.tokens > 0 else { throw StatisticsError.invalidEvent }
            let cached = coverage[event.tool]?.availability == .cachedOnly
            if day == 0 {
                // Search actual instants, not clock numbers or rounded timestamps.
                var low = 0, high = slots.count
                while low < high {
                    let mid = (low + high) / 2
                    if event.time < slots[mid].range.upperBound { high = mid }
                    else { low = mid + 1 }
                }
                hours[low].add(event, cached: cached)
                activity.observe(event, after: boundary, availability: coverage[event.tool]?.availability)
            } else {
                buckets[day].add(event, cached: cached)
            }
            if day == 1, let cutoff, event.time <= cutoff {
                yesterday[event.tool, default: UsageAmount()].add(event, cachedSource: cached)
            }
        }

        for hour in hours { buckets[0].merge(hour) }
        // Fold these same daily amounts into the three windows. Empty buckets
        // have a position but no amount, and today ends at the shared cutoff.
        var ledger = Ledger()
        var daily = [DayUsage]()
        var observed: [Source: [Date]] = [:]
        func advance(to period: UsagePeriod) -> PeriodReport {
            while daily.count < period.rawValue {
                let date = dates[daily.count]
                let bucket = buckets[daily.count]
                let total = bucket.total
                daily.append(DayUsage(start: date, total: total, byModel: bucket.rows(total)))
                for tool in bucket.amounts.keys { observed[tool, default: []].append(date) }
                ledger.merge(bucket)
            }
            var tools: [Source: ToolCoverage] = [:]
            for tool in [Source.codex, .claudeCode] {
                tools[tool] = ToolCoverage(availability: coverage[tool]?.availability ?? .notDetected,
                                           observedDays: (observed[tool] ?? []).reversed(), amount: ledger.amounts[tool])
            }
            let days = Array(daily.reversed())
            let visible = days.compactMap { $0.total == nil ? nil : $0.start }
            let total = ledger.total
            let state = ledger.state(tools: tools, days: days.count, visible: visible.count, total: total)
            return PeriodReport(period: period, calendar: calendar, start: days[0].start, asOf: now,
                                daily: days, observedDays: visible, state: state, tools: tools,
                                orca: coverage[.orca]?.availability ?? .notDetected,
                                total: total, byModel: ledger.rows(total))
        }
        let today = advance(to: .today)
        let totals = hours.map(\.total)
        let peak = totals.compactMap { $0?.tokens }.max()
        let hourly = slots.enumerated().map { i, slot in
            let phase: HourUsage.Phase = slot.range.contains(now) ? .current :
                slot.range.lowerBound > now ? .future : .elapsed
            let total = totals[i]
            let state = hours[i].state(tools: today.tools, days: 1, visible: total == nil ? 0 : 1, total: total)
            return HourUsage(slot: slot, phase: phase, state: phase == .future ? nil : state,
                             total: total, byModel: hours[i].rows(total), isPeak: peak != nil && total?.tokens == peak)
        }
        let week = advance(to: .last7Days)
        let month = advance(to: .last30Days)
        let comparison: TodayComparison = cutoff == nil ? .noMatchingTime : .compare(today, with: yesterday)
        return UsageStatistics(today: today, hourly: hourly, todayComparison: comparison,
                               activity: activity, last7Days: week, last30Days: month)
    }
}

/// Ephemeral evidence from the same reconciled pass. Even provisional and
/// cached IDs are remembered so a later revision cannot look like new work.
package struct ActivityEvidence: Sendable {
    package static let window: TimeInterval = 180
    package struct Sample: Sendable, Equatable {
        package let time: Date
        package let tokens: Int64
        package let source: Source
    }

    // Only the activity filter needs historical membership. Keep two
    // process-local 64-bit hashes of the collector's full deduplication ID
    // instead of retaining every historical string between snapshots.
    // Never persisted or used as an accounting key.
    package struct Fingerprint: Hashable, Sendable {
        private let first: Int
        private let second: Int

        package init(_ id: String) {
            var a = Hasher(), b = Hasher()
            a.combine(0 as UInt8)
            b.combine(1 as UInt8)
            a.combine(id)
            b.combine(id)
            first = a.finalize()
            second = b.finalize()
        }
    }

    /// Disjoint from cache-only and provisional amounts, which can overlap.
    package private(set) var confirmedToday: Int128 = 0
    package private(set) var ids: [Fingerprint] = []
    package private(set) var recent: [String: Sample] = [:]

    fileprivate mutating func recordID(_ event: UsageEvent) { ids.append(Fingerprint(event.id)) }

    fileprivate mutating func observe(_ event: UsageEvent, after boundary: Date, availability: Availability?) {
        guard !event.issues.contains(.staleHistory), !event.issues.contains(.missingFinal) else { return }
        if availability == .available || availability == .partial {
            confirmedToday += Int128(event.tokens)
        }
        guard event.time > boundary else { return }
        recent[event.id] = Sample(time: event.time, tokens: event.tokens, source: event.tool)
    }
}

private extension Calendar {
    func sameTime(as now: Date, on day: Date) -> Date? {
        // Match whole seconds strictly, then restore the original fraction.
        // Converting through nanosecond components can move an inclusive edge.
        let second = Date(timeIntervalSinceReferenceDate: now.timeIntervalSinceReferenceDate.rounded(.down))
        let time = dateComponents([.hour, .minute, .second], from: second)
        guard let hour = time.hour, let minute = time.minute, let s = time.second,
              let match = date(bySettingHour: hour, minute: minute, second: s, of: day,
                               matchingPolicy: .strict, repeatedTimePolicy: .first),
              isDate(match, inSameDayAs: day) else { return nil }
        return match.addingTimeInterval(now.timeIntervalSince(second))
    }
}

private struct Ledger {
    var models: [ModelKey: UsageAmount] = [:]
    var amounts: [Source: UsageAmount] = [:]

    mutating func add(_ event: UsageEvent, cached: Bool) {
        models[ModelKey(name: event.model), default: UsageAmount()].add(event, cachedSource: cached)
        amounts[event.tool, default: UsageAmount()].add(event, cachedSource: cached)
    }

    mutating func merge(_ day: Ledger) {
        for (id, amount) in day.models { models[id, default: UsageAmount()].merge(amount) }
        for (tool, amount) in day.amounts { amounts[tool, default: UsageAmount()].merge(amount) }
    }

    var total: UsageAmount? {
        amounts.isEmpty ? nil : amounts.values.reduce(into: UsageAmount()) { $0.merge($1) }
    }

    func rows(_ total: UsageAmount?) -> [ModelUsage] {
        guard let total else { return [] }
        var rows: [ModelUsage] = models.map { key, amount in
            ModelUsage(id: key, amount: amount, share: amount.share(of: total))
        }
        rows.sort { a, b in
            if a.amount.tokens == b.amount.tokens { return a.id < b.id }
            return a.amount.tokens > b.amount.tokens
        }
        return rows
    }

    func state(tools: [Source: ToolCoverage], days: Int, visible: Int, total: UsageAmount?) -> PeriodState {
        let statuses = tools.values.map(\.availability)
        let healthy = statuses.allSatisfy { $0 == .available || $0 == .noObservations }
        guard let total else {
            if healthy { return .empty }
            return statuses.contains { $0 == .available || $0 == .noObservations || $0 == .partial }
                ? .partial : .unavailable
        }
        if total.cachedTokens == total.tokens { return .cachedOnly }
        return healthy && visible == days && total.issues.isEmpty ? .observed : .partial
    }
}
