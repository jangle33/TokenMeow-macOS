import Foundation
import Testing
@testable import TokenMeowCore

struct HourlyTests {
    private func calendar(_ zone: String = "UTC") throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        return calendar
    }

    private func date(_ iso: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: iso))
    }

    private func report(_ now: Date, _ events: [(Date, Int64)], _ zone: String = "UTC",
                        availability: Availability = .available) throws -> UsageStatistics {
        let records = events.enumerated().map { i, event in
            UsageEvent(id: String(i), time: event.0, tool: .codex, agent: Agent(.unknown),
                       model: i.isMultiple(of: 2) ? "Atlas" : nil, tokens: event.1, issues: [],
                       compressed: false, stream: nil)
        }
        let snapshot = Snapshot(events: records, coverage: [.codex: Coverage(availability: availability),
                                                           .claudeCode: Coverage(availability: .noObservations)])
        let result = try snapshot.statistics(asOf: now, calendar: calendar(zone))
        let hours = result.hourly
        #expect(hours.first?.slot.range.lowerBound == result.today.start)
        #expect(hours.filter { $0.phase == .current }.count == 1)
        for (left, right) in zip(hours, hours.dropFirst()) {
            #expect(left.slot.range.upperBound == right.slot.range.lowerBound)
        }
        #expect(hours.compactMap(\.total?.tokens).reduce(0, +) == (result.today.total?.tokens ?? 0))
        for hour in hours {
            #expect(hour.byModel.map(\.amount.tokens).reduce(0, +) == (hour.total?.tokens ?? 0))
        }
        return result
    }

    @Test func orderedLocalSlotsIncludeCutoffButNeverFutureOrPriorDay() throws {
        let start = try date("2025-01-01T16:00:00Z")
        let eight = start.addingTimeInterval(8 * 3600)
        let now = eight.addingTimeInterval(0.123)
        let events: [(Date, Int64)] = [(now.addingTimeInterval(0.001), 800), (now, 40), (eight, 30),
                                       (start.addingTimeInterval(-0.001), 500), (start, 10),
                                       (eight.addingTimeInterval(-0.001), 20), (now, 5)]
        let result = try report(now, events, "Asia/Shanghai")
        let hours = result.hourly
        #expect(hours.map(\.slot.hour) == Array(0...23))
        #expect(hours[0].total?.tokens == 10 && hours[7].total?.tokens == 20)
        #expect(hours[8].total?.tokens == 75 && hours[8].phase == .current)
        #expect(hours[8].byModel.map(\.amount.tokens) == [40, 35])
        #expect(hours[8].byModel.first?.share == UsageShare(numerator: 40, denominator: 75))
        #expect(hours[6].state == .empty && hours[6].total == nil)
        #expect(hours.suffix(15).allSatisfy { $0.phase == .future && $0.state == nil && $0.total == nil })
        #expect(result.today.total?.tokens == 105 && result.last7Days.total?.tokens == 605)
        let exact = try report(eight, events, "Asia/Shanghai")
        #expect(exact.hourly[8].total?.tokens == 30 && exact.hourly[7].phase == .elapsed)
    }

    @Test func peakTiesUseIntegerTotalsAboveFloatingPointPrecision() throws {
        let start = try date("2025-01-02T00:00:00Z")
        let next = start.addingTimeInterval(3600)
        let now = start.addingTimeInterval(7200)
        let result = try report(now, [(start, .max), (next, .max), (now, .max),
                                      (start, 2), (next, 1), (now, 2)])
        #expect(result.hourly.filter(\.isPeak).map(\.slot.hour) == [0, 2])
        #expect(result.today.total?.tokens == 3 * Int128(Int64.max) + 5)
    }

    @Test func noPeakWithoutObservationsAndCoverageIsExplicit() throws {
        let now = try date("2025-01-02T12:00:00Z")
        let empty = try report(now, []).hourly
        #expect(!empty.contains(where: \.isPeak) && empty[12].phase == .current && empty[12].state == .empty)
        for (availability, state) in [(Availability.partial, PeriodState.partial), (.cachedOnly, .cachedOnly)] {
            let hours = try report(now, [(now, 42)], availability: availability).hourly
            #expect(hours[12].state == state && hours[12].isPeak)
            #expect(hours[11].state == .partial && hours[11].total == nil && hours[13].state == nil)
        }
    }

    @Test func springGapAndAutumnFoldConserveBothRealInstants() throws {
        let zone = "America/Los_Angeles"
        let spring = try date("2025-03-09T10:00:00Z")
        let short = try report(spring, [(spring.addingTimeInterval(-0.001), 1), (spring, 2)], zone).hourly
        #expect(short.count == 23 && short.map(\.slot.hour) == Array(0...23).filter { $0 != 2 })
        #expect(short[1].total?.tokens == 1 && short[2].total?.tokens == 2)
        let fold = try date("2025-11-02T09:00:00Z")
        let events: [(Date, Int64)] = [(fold.addingTimeInterval(-3600), 1), (fold.addingTimeInterval(-0.001), 2),
                                       (fold, 4), (fold.addingTimeInterval(3600), 8)]
        let early = try report(fold.addingTimeInterval(-1), events, zone).hourly
        #expect(early[1].phase == .current && early[2].phase == .future)
        let long = try report(fold.addingTimeInterval(3600), events, zone).hourly
        #expect(long.count == 25 && long[1].slot.hour == 1 && long[2].slot.hour == 1)
        #expect(long[1].slot.occurrence == 1 && long[2].slot.occurrence == 2)
        #expect(long[1].slot.utcOffset == -7 * 3600 && long[2].slot.utcOffset == -8 * 3600)
        #expect(long[1].total?.tokens == 3 && long[2].total?.tokens == 4 && long[3].total?.tokens == 8)
    }

    @Test func fractionalClockChangesAndMissingMidnightRealignToLocalHours() throws {
        for (stamp, hour, count) in [("2025-04-05T15:00:00Z", 1, 25), ("2025-10-04T15:30:00Z", 2, 24)] {
            let shift = try date(stamp)
            let after = shift.addingTimeInterval(1800)
            let hours = try report(after, [(shift.addingTimeInterval(-0.001), 7), (shift, 8), (after, 9)],
                                   "Australia/Lord_Howe").hourly
            #expect(hours.count == count && hours[2].slot.hour == hour && hours[2].slot.minute == 30)
            #expect(hours[2].slot.range == shift..<after && hours[3].slot.minute == 0)
            #expect(hours.compactMap(\.total?.tokens) == [7, 8, 9])
        }
        let first = try date("2018-11-04T03:00:00Z")
        let skipped = try report(first, [(first, 6)], "America/Sao_Paulo").hourly
        #expect(skipped.count == 23 && skipped.first?.slot.hour == 1 && skipped[0].total?.tokens == 6)
    }

    @Test func duplicateAndCorrectedMessageMovesExactlyOnceAcrossHoursAndRestart() async throws {
        let box = try Sandbox()
        let file = "claude/projects/hours.jsonl"
        let now = try date("2025-01-02T10:30:00Z")
        let cal = try calendar()
        let initial = assistant("same", "request", [10, 20, 30, 40])
        let corrected = assistant("same", "request", [10, 20, 30, 70])
            .replacingOccurrences(of: "T00:", with: "T09:")
        let collector = Collector(locations: box.locations)
        try box.write(file, initial + initial)
        let first = try await collector.refresh().statistics(asOf: now, calendar: cal)
        #expect(first.today.total?.tokens == 100 && first.hourly[0].total?.tokens == 100)
        try box.write(file, corrected + corrected)
        let revised = try await collector.refresh().statistics(asOf: now, calendar: cal)
        #expect(revised.hourly[0].total == nil && revised.hourly[9].total?.tokens == 130)
        #expect(revised.today.total?.tokens == 130 && revised.last30Days.total?.tokens == 130)
        let warm = try await Collector(locations: box.locations).refresh().statistics(asOf: now, calendar: cal)
        #expect(warm.hourly == revised.hourly)
    }
}
