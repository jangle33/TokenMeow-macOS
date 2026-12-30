import Foundation
import Testing
@testable import TokenMeowCore

extension StatisticsTests {
    @Test func comparisonIncludesBothMidnightsAndExactMilliseconds() throws {
        let clock = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let cutoff = try clock.parse("2026-12-30T14:32:00.123+08:00")
        let prior = try clock.parse("2026-12-29T14:32:00.123+08:00")
        let start = instant("2026-12-29T00:00:00+08:00")
        let input = sample([
            entry(start.addingTimeInterval(-0.001), a, "A", 11),
            entry(start, a, "A", 300), entry(prior, b, "B", 700),
            entry(prior.addingTimeInterval(0.001), a, "A", 500),
            entry(shanghai.startOfDay(for: cutoff), a, "A", 200),
            entry(cutoff, b, "B", 1_000), entry(cutoff.addingTimeInterval(0.001), a, "A", 800)
        ])
        let stats = try input.statistics(asOf: cutoff, calendar: shanghai)
        #expect(stats.today.total?.tokens == 1_200)
        #expect(stats.todayComparison == .change(delta: 200, baseline: 1_000))
        #expect(stats.last7Days.daily[5].total?.tokens == 1_500)
        #expect(stats.last30Days.total?.tokens == 2_711)
        let next = try input.statistics(asOf: cutoff.addingTimeInterval(0.001), calendar: shanghai)
        #expect(next.todayComparison == .change(delta: 500, baseline: 1_500))
    }

    @Test func comparisonUsesReconciledCountsAcrossFiles() async throws {
        let box = try Sandbox()
        let log = meta("sample") + task("first") + token(1, 200, 200) + token(2, 300, 100)
            + task("next") + token(1, 540, 240).replacingOccurrences(of: "01-01T", with: "01-02T")
        try box.write("codex/sessions/live.jsonl", log)
        try box.archive("codex/archived_sessions/copy.jsonl.zst", log)
        let input = await Collector(locations: box.locations).refresh()
        let end = try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2025-01-02T00:00:01.123Z")
        let stats = try input.statistics(asOf: end, calendar: calendarIn("UTC"))
        #expect(input.events.count == 3)
        #expect(stats.today.state == .partial)
        #expect(stats.today.total?.tokens == 1_200)
        #expect(stats.todayComparison == .change(delta: 200, baseline: 1_000))
        #expect(stats.last7Days.total?.tokens == 2_700)
    }

    @Test func comparisonDistinguishesMissingZeroAndUnreliableAmounts() throws {
        let before = instant("2026-12-29T14:32:00+08:00")
        let current = entry(now, a, "A", 800)
        let prior = entry(before, a, "A", 1_000)
        func compare(_ events: [UsageEvent], _ status: Availability = .available) throws -> TodayComparison {
            try sample(events, codex: status).statistics(asOf: now, calendar: shanghai).todayComparison
        }
        #expect(try compare([prior]) == .noToday)
        #expect(try compare([current, entry(before.addingTimeInterval(1), b, "A", 80)]) == .noYesterday)
        #expect(try compare([current, prior]) == .change(delta: -200, baseline: 1_000))
        #expect(try compare([current, prior], .inaccessible) == .sourceUnavailable)
        #expect(try compare([current, prior], .cachedOnly) == .cached)
        #expect(try compare([current, prior, entry(before, b, "B", 2, issues: [.staleHistory])]) == .cached)
        #expect(try compare([current, entry(before, a, "A", 20, issues: [.missingFinal])]) == .provisional)
        // Zero events are invalid at ingestion. Exercise a measured zero at the comparison boundary.
        let today = try sample([current]).statistics(asOf: now, calendar: shanghai).today
        #expect(TodayComparison.compare(today, with: [.codex: UsageAmount()]) == .zeroBaseline)
    }

    @Test func comparisonChecksOnlySourcesInTheTwoWindows() throws {
        let prior = instant("2026-12-29T14:32:00+08:00")
        let pair = [entry(prior, a, "A", 500), entry(now, b, "B", 500, issues: [.identityUnknown])]
        let late = entry(prior.addingTimeInterval(0.001), c, "C", 300, tool: .claudeCode, issues: [.staleHistory])
        for unused in [Availability.notDetected, .inaccessible, .cachedOnly, .noObservations] {
            let input = sample(pair + [late], codex: .partial, claude: unused, orca: .inaccessible)
            let stats = try input.statistics(asOf: now, calendar: shanghai)
            #expect(stats.today.state == .partial)
            #expect(stats.todayComparison == .change(delta: 0, baseline: 500))
            #expect(stats.last7Days.total?.cachedTokens == 300)
        }
        let yesterday = entry(prior, c, "C", 300, tool: .claudeCode)
        let today = entry(now, c, "C", 60, tool: .claudeCode)
        for oneSide in [yesterday, today] {
            let result = try sample(pair + [oneSide]).statistics(asOf: now, calendar: shanghai)
            #expect(result.todayComparison == .differentSources)
        }
        let both = try sample(pair + [yesterday, today]).statistics(asOf: now, calendar: shanghai)
        #expect(both.todayComparison == .change(delta: -240, baseline: 800))
    }

    @Test func comparisonRebasesAtMidnightAndOnTimeZoneChange() throws {
        let end = instant("2027-01-01T00:00:00+08:00")
        let prior = instant("2026-12-31T00:00:00+08:00")
        let input = sample([entry(prior, a, "A", 40), entry(prior.addingTimeInterval(0.001), a, "A", 20),
                            entry(end.addingTimeInterval(-0.001), a, "A", 10), entry(end, a, "A", 50)])
        let previous = try input.statistics(asOf: end.addingTimeInterval(-0.001), calendar: shanghai)
        #expect(previous.todayComparison == .noYesterday)
        let local = try input.statistics(asOf: end, calendar: shanghai)
        #expect(local.todayComparison == .change(delta: 10, baseline: 40))
        let utc = try input.statistics(asOf: end, calendar: calendarIn("UTC"))
        #expect(utc.todayComparison == .change(delta: 20, baseline: 40))
    }

    @Test func comparisonMatchesLocalClockAcrossDSTGapsAndFolds() throws {
        let zone = calendarIn("America/Los_Angeles")
        for (current, prior) in [
            ("2025-03-09T12:30:00-07:00", "2025-03-08T12:30:00-08:00"),
            ("2025-03-10T01:30:00-07:00", "2025-03-09T01:30:00-08:00"),
            ("2025-11-02T01:30:00-08:00", "2025-11-01T01:30:00-07:00"),
            ("2025-11-03T01:30:00-08:00", "2025-11-02T01:30:00-07:00")
        ] {
            let end = instant(current), cutoff = instant(prior)
            let input = sample([entry(cutoff, a, "A", 100), entry(cutoff.addingTimeInterval(0.001), a, "A", 10),
                                entry(end, a, "A", 50)])
            let stats = try input.statistics(asOf: end, calendar: zone)
            #expect(stats.todayComparison == .change(delta: -50, baseline: 100))
        }
        let gap = instant("2025-03-10T02:30:00-07:00")
        let input = sample([entry(gap, b, "A", 30), entry(instant("2025-03-09T03:00:00-07:00"), a, "A", 10)])
        let stats = try input.statistics(asOf: gap, calendar: zone)
        #expect(stats.todayComparison == .noMatchingTime)
        #expect(stats.last7Days.total?.tokens == 40)
    }
}
