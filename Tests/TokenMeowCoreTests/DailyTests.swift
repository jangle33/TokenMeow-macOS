import Foundation
import Testing
@testable import TokenMeowCore

extension StatisticsTests {
    // Compare against an independent scan by calendar day, including counts,
    // diagnostic subtotals and each unreduced denominator, before formatting.
    func checkDays(_ report: PeriodReport, against snapshot: Snapshot) throws {
        #expect(report.daily.count == report.period.rawValue)
        #expect(report.daily.first?.start == report.start)
        #expect(report.daily.last?.start == report.calendar.startOfDay(for: report.asOf))
        #expect(report.days == report.days.sorted() && Set(report.days).count == report.days.count)
        var combined = UsageAmount()
        var models: [ModelKey: UsageAmount] = [:]
        for day in report.daily {
            let events = snapshot.events.filter {
                $0.time <= report.asOf && report.calendar.isDate($0.time, inSameDayAs: day.start)
            }
            if events.isEmpty {
                #expect(day.total == nil && day.byModel.isEmpty)
                #expect(!report.observedDays.contains(day.start))
                continue
            }
            let total = try #require(day.total)
            checkGroups(day.byModel, total: total)
            #expect(total.tokens == events.reduce(Int128(0)) { $0 + Int128($1.tokens) })
            #expect(total.count == events.count)
            #expect(report.observedDays.contains(day.start))
            combined.merge(total)
            for row in day.byModel {
                let matches = events.filter { $0.model == row.id.name }
                #expect(row.amount.tokens == matches.reduce(Int128(0)) { $0 + Int128($1.tokens) })
                #expect(row.amount.count == matches.count)
                models[row.id, default: UsageAmount()].merge(row.amount)
            }
        }
        #expect((combined.count == 0 ? nil : combined) == report.total)
        #expect(Dictionary(uniqueKeysWithValues: report.byModel.map { ($0.id, $0.amount) }) == models)
        if report.total != nil { try conserve(report) }
    }

    @Test func dailyLedgerMatchesOneCutoffIncludingPartialToday() throws {
        let midnight = instant("2027-01-01T00:00:00+08:00")
        let cutoff = midnight.addingTimeInterval(43_200)
        let input = sample([
            entry(instant("2026-12-02T23:59:59+08:00"), b, "x", 99),
            entry(instant("2026-12-03T00:00:00+08:00"), b, "x", 1),
            entry(instant("2026-12-26T00:00:00+08:00"), c, "y", .max, tool: .claudeCode),
            entry(midnight.addingTimeInterval(-1), a, "x", 800),
            entry(midnight, a, "x", 700),
            entry(cutoff, b, "x", 600), entry(cutoff, a, "y", 250),
            entry(cutoff, c, nil, 50, tool: .claudeCode, issues: [.staleHistory, .missingFinal, .modelUnknown]),
            entry(cutoff.addingTimeInterval(0.001), u, nil, 3_000)
        ], claude: .cachedOnly)
        for end in [midnight.addingTimeInterval(-1), midnight, cutoff] {
            let stats = try input.statistics(asOf: end, calendar: shanghai)
            for period in UsagePeriod.allCases {
                #expect(stats[period].asOf == end)
                try checkDays(stats[period], against: input)
            }
            #expect(Array(stats.last30Days.daily.suffix(7)) == stats.last7Days.daily)
            #expect(stats.last7Days.daily.last == stats.today.daily.first)
            if end == cutoff {
                #expect(stats.last30Days.daily.first?.total?.tokens == 1)
                #expect(stats.last7Days.daily.first?.total?.tokens == Int128(Int64.max))
                #expect(stats.today.byModel.map(\.share.numerator) == [1300, 250, 50])
                #expect(stats.today.total?.tokens == 1600)
                #expect(stats.last30Days.total?.tokens == Int128(Int64.max) + 2_401)
            }
        }
    }

    @Test func dailyWindowsRespectClockTransitionsAndMissingSources() throws {
        let zone = calendarIn("America/Los_Angeles")
        for (date, hours) in [("2025-03-10T00:00:00-07:00", 23), ("2025-11-03T00:00:00-08:00", 25)] {
            let end = instant(date)
            let start = end.addingTimeInterval(TimeInterval(-hours * 3600))
            let source = sample([
                entry(start.addingTimeInterval(-1), a, "A", 1), entry(start, a, "A", 2),
                entry(end.addingTimeInterval(-1), b, "A", 3), entry(end, b, "B", 4)
            ], claude: .notDetected)
            for input in [source, Snapshot(events: [], coverage: [:])] {
                let stats = try input.statistics(asOf: end, calendar: zone)
                for period in UsagePeriod.allCases { try checkDays(stats[period], against: input) }
                let days = stats.last7Days.daily
                #expect(days[5].start == start)
                #expect(days[6].start.timeIntervalSince(days[5].start) == TimeInterval(hours * 3600))
                if !input.events.isEmpty { #expect(days.suffix(3).map(\.total?.tokens) == [1, 5, 4]) }
            }
        }
    }
}
