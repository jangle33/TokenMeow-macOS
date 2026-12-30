import Foundation
import Testing
@testable import TokenMeowCore

func instant(_ text: String) -> Date {
    try! Date(text, strategy: .iso8601)
}

func calendarIn(_ zone: String, _ kind: Calendar.Identifier = .gregorian) -> Calendar {
    var result = Calendar(identifier: kind)
    result.timeZone = TimeZone(identifier: zone)!
    return result
}

extension StatisticsTests {
    @Test func midnightYearBoundaryAndTimeZoneChange() throws {
        let midnight = instant("2027-01-01T00:00:00+08:00")
        let before = midnight.addingTimeInterval(-0.001)
        let snapshot = sample([
            entry(instant("2026-12-02T23:59:59+08:00"), a, "m", 400),
            entry(instant("2026-12-03T00:00:00+08:00"), a, "m", 100),
            entry(instant("2026-12-26T00:00:00+08:00"), a, "m", 40),
            entry(before, a, "m", 1), entry(midnight, a, "m", 2),
            entry(midnight.addingTimeInterval(0.001), a, "m", 500)
        ])
        let old = try snapshot.statistics(asOf: before, calendar: shanghai)
        #expect(old.today.total?.tokens == 1)
        #expect(old.last30Days.total?.tokens == 541)
        let stats = try snapshot.statistics(asOf: midnight, calendar: shanghai)
        #expect(stats.today.total?.tokens == 2)
        #expect(stats.last7Days.total?.tokens == 43)
        #expect(stats.last30Days.total?.tokens == 143)
        #expect(stats.last30Days.localStart.year == 2026)
        #expect(stats.last30Days.localStart.month == 12)
        #expect(stats.last30Days.localStart.day == 3)
        #expect(stats.today.localEnd.hour == 0)
        #expect(stats.today.localEnd.year == 2027)
        let utc = try snapshot.statistics(asOf: midnight, calendar: calendarIn("UTC"))
        #expect(utc.today.total?.tokens == 3)
        #expect(utc.today.localStart.day == 31)
        #expect(utc.today.localEnd.hour == 16)
        #expect(utc.last30Days.total?.tokens == 543)
        let other = try snapshot.statistics(asOf: midnight, calendar: calendarIn("Asia/Shanghai", .buddhist))
        #expect(other.today.localStart.year == 2570)
        #expect(other.today.start == stats.today.start)
        #expect(stats.today.total?.tokens == 2)
    }

    @Test func daylightSavingAndRepeatedHour() throws {
        let pacific = calendarIn("America/Los_Angeles")
        let spring = instant("2025-03-11T12:00:00-07:00")
        let fall = instant("2025-11-04T12:00:00-08:00")
        let snapshot = sample([
            entry(instant("2025-03-04T23:59:59-08:00"), a, "m", 90),
            entry(instant("2025-03-05T00:00:00-08:00"), a, "m", 1),
            entry(instant("2025-03-09T01:59:59-08:00"), a, "m", 2),
            entry(instant("2025-03-09T03:00:00-07:00"), a, "m", 3),
            entry(instant("2025-10-29T00:00:00-07:00"), a, "m", 4),
            entry(instant("2025-11-02T01:30:00-07:00"), a, "m", 5),
            entry(instant("2025-11-02T01:30:00-08:00"), a, "m", 6)
        ])
        let march = try snapshot.statistics(asOf: spring, calendar: pacific)
        let november = try snapshot.statistics(asOf: fall, calendar: pacific)
        #expect(march.last7Days.start == instant("2025-03-05T00:00:00-08:00"))
        #expect(november.last7Days.start == instant("2025-10-29T00:00:00-07:00"))
        #expect(march.last30Days.start == instant("2025-02-10T00:00:00-08:00"))
        #expect(november.last30Days.start == instant("2025-10-06T00:00:00-07:00"))
        #expect(march.last7Days.total?.tokens == 6)
        #expect(november.last7Days.total?.tokens == 15)
        for stats in [march, november] {
            #expect(stats.last7Days.observedDays.count == 2)
            #expect(stats.last7Days.days.count == 7)
            #expect(stats.today.total == nil)
            try checkDays(stats.last7Days, against: snapshot)
            try checkDays(stats.last30Days, against: snapshot)
        }
    }

    @Test func dayWhoseMidnightWasSkipped() throws {
        let zone = calendarIn("America/Sao_Paulo")
        let date = instant("2018-11-04T01:00:00-02:00")
        let snapshot = sample([entry(date.addingTimeInterval(-1), a, "m", 1), entry(date, a, "m", 2)])
        let stats = try snapshot.statistics(asOf: date, calendar: zone)
        try checkDays(stats.last7Days, against: snapshot)
        #expect(stats.today.start == date)
        #expect(stats.today.total?.tokens == 2)
        #expect(stats.last7Days.localStart.hour == 0)
        #expect(stats.last7Days.observedDays == [instant("2018-11-03T00:00:00-03:00"), date])
    }

    @Test func emptyMissingAndInterruptedRemainDistinct() throws {
        let empty = try sample([], codex: .noObservations, claude: .noObservations)
            .statistics(asOf: now, calendar: shanghai)
        let absent = try Snapshot(events: [], coverage: [:]).statistics(asOf: now, calendar: shanghai)
        let offline = try sample([], codex: .inaccessible, claude: .notDetected)
            .statistics(asOf: now, calendar: shanghai)
        let gap = try sample([], codex: .partial, claude: .notDetected)
            .statistics(asOf: now, calendar: shanghai)
        for stats in [empty, absent, offline, gap] {
            for period in UsagePeriod.allCases {
                let report = stats[period]
                #expect(report.days.count == period.rawValue)
                #expect(report.total == nil)
                #expect(report.observedDays.isEmpty)
                #expect(report.tools.values.allSatisfy { $0.amount == nil })
                #expect(report.byModel.isEmpty)
            }
        }
        #expect(empty.today.state == .empty)
        #expect(absent.today.state == .unavailable)
        #expect(offline.today.state == .unavailable)
        #expect(gap.today.state == .partial)
        #expect(offline.today.tools[.codex]?.availability == .inaccessible)
        #expect(absent.today.tools[.codex]?.availability == .notDetected)
        #expect(absent.today.orca == .notDetected)
    }

    @Test func coverageAndProvisionalAmountsArePeriodLocal() throws {
        let older = instant("2026-12-29T12:00:00+08:00")
        let history = entry(older, c, "old", 10, tool: .claudeCode, issues: [.staleHistory, .missingFinal])
        let live = entry(now, a, "m", 3)
        let stats = try sample([live, history], claude: .cachedOnly, orca: .partial)
            .statistics(asOf: now, calendar: shanghai)
        #expect(stats.today.state == .partial)
        #expect(stats.today.total?.provisionalTokens == 0)
        #expect(stats.today.tools[.claudeCode]?.amount == nil)
        #expect(stats.today.tools[.claudeCode]?.availability == .cachedOnly)
        #expect(stats.today.orca == .partial)
        let week = stats.last7Days
        #expect(week.total?.tokens == 13)
        #expect(week.total?.cachedTokens == 10)
        #expect(week.total?.provisionalTokens == 10)
        #expect(week.total?.issues == [.staleHistory: 1, .missingFinal: 1])
        #expect(week.byModel.first?.amount.provisionalTokens == 10)
        #expect(week.byModel.first?.amount.cachedTokens == 10)
        #expect(week.tools[.claudeCode]?.observedDays == [shanghai.startOfDay(for: older)])
        try conserve(week)
        let cached = try sample([history], codex: .notDetected, claude: .cachedOnly)
            .statistics(asOf: now, calendar: shanghai)
        #expect(cached.last30Days.state == .cachedOnly)
        #expect(cached.today.state == .unavailable)
        let interrupted = try sample([live], codex: .cachedOnly, claude: .notDetected)
            .statistics(asOf: now, calendar: shanghai)
        #expect(interrupted.today.state == .cachedOnly)
        #expect(interrupted.today.total?.cachedTokens == 3)
        #expect(interrupted.today.tools[.codex]?.amount?.cachedTokens == 3)
        #expect(interrupted.today.byModel.first?.amount.cachedTokens == 3)
        let sparse = try sample([live], claude: .noObservations, orca: .notDetected)
            .statistics(asOf: now, calendar: shanghai)
        #expect(sparse.today.state == .observed)
        #expect(sparse.last7Days.state == .partial)
        #expect(sparse.today.orca == .notDetected)
    }

    @Test func collectionThroughReconciliationAndDisconnect() async throws {
        let box = try Sandbox()
        let path = "codex/sessions/main.jsonl"
        let log = meta("test") + task("t", "shared") + token(1, 2, 2) + token(2, 2, 2)
        try box.write(path, log)
        try box.archive("codex/archived_sessions/copy.jsonl.zst", log)
        try box.write("claude/projects/log.jsonl", assistant("m", "r", [1,2,3,4], final: false, model: "shared"))
        let collector = Collector(locations: box.locations)
        let date = instant("2025-01-02T00:00:01Z")
        let stats = try await collector.refresh().statistics(asOf: date, calendar: calendarIn("UTC"))
        #expect(stats.today.total?.provisionalTokens == 10)
        #expect(stats.last7Days.total?.tokens == 20)
        #expect(stats.last7Days.byModel.count == 1)
        #expect(stats.last7Days.byModel.first?.amount.count == 2)
        try conserve(stats.last7Days)
        try FileManager.default.removeItem(at: box.base.appendingPathComponent("claude"))
        let after = try await collector.refresh().statistics(asOf: date, calendar: calendarIn("UTC"))
        #expect(after.today.state == .cachedOnly)
        #expect(after.today.tools[.claudeCode]?.availability == .cachedOnly)
        #expect(after.today.total?.cachedTokens == 10)
        #expect(after.last7Days.total?.tokens == 20)
    }

    @Test func invalidDatesAndInvalidCountersFailExplicitly() throws {
        #expect(throws: StatisticsError.invalidCalendarRange) {
            try sample([]).statistics(asOf: Date(timeIntervalSinceReferenceDate: .infinity))
        }
        for bad in [entry(now, a, "m", -1), entry(now, a, "m", 0), entry(now, a, "m", 1, tool: .orca)] {
            #expect(throws: StatisticsError.invalidEvent) {
                try sample([bad]).statistics(asOf: now)
            }
        }
    }
}
