import Foundation
import Testing
@testable import TokenMeowCore

struct StatisticsTests {
    let a = Agent(.bot, "a", name: "A")
    let b = Agent(.bot, "b", name: "B")
    let c = Agent(.claude)
    let u = Agent(.unknown)
    let now = instant("2026-12-30T14:32:00+08:00")
    let shanghai = calendarIn("Asia/Shanghai")

    func entry(_ time: Date, _ agent: Agent, _ model: String?, _ value: Int64,
               tool: Source = .codex, issues: Set<TokenMeowCore.Issue> = []) -> UsageEvent {
        UsageEvent(id: UUID().uuidString, time: time, tool: tool, agent: agent, model: model,
                   tokens: value, issues: issues, compressed: false, stream: nil)
    }

    func sample(_ events: [UsageEvent], codex: Availability = .available,
                claude: Availability = .available, orca: Availability = .available) -> Snapshot {
        Snapshot(events: events, coverage: [.codex: Coverage(availability: codex),
                                            .claudeCode: Coverage(availability: claude),
                                            .orca: Coverage(availability: orca)])
    }

    func checkGroups(_ rows: [ModelUsage], total: UsageAmount) {
        #expect(rows.map(\.amount.tokens).reduce(0, +) == total.tokens)
        #expect(rows.map(\.amount.count).reduce(0, +) == total.count)
        #expect(rows.map(\.amount.tokens) == rows.map(\.amount.tokens).sorted(by: >))
        for row in rows {
            #expect(row.share.numerator == row.amount.tokens)
            #expect(row.share.denominator == total.tokens)
        }
        #expect(Set(rows.map(\.id)).count == rows.count)
        #expect(rows.reduce(into: UsageAmount()) { $0.merge($1.amount) } == total)
    }

    func conserve(_ report: PeriodReport) throws {
        let total = try #require(report.total)
        checkGroups(report.byModel, total: total)
        #expect(report.tools.values.compactMap(\.amount?.tokens).reduce(0, +) == total.tokens)
        #expect(report.tools.values.compactMap(\.amount?.count).reduce(0, +) == total.count)
    }

    @Test func inclusiveExamplesByModel() throws {
        func date(_ local: String) -> Date { instant("2026-" + local + "+08:00") }
        let snapshot = sample([
            entry(date("11-30T23:59:59"), a, "m1", 999_999),
            entry(date("12-01T00:00:00"), a, "m1", 1_000),
            entry(date("12-23T23:59:59"), b, "m1", 300),
            entry(date("12-24T00:00:00"), a, "m2", 2_000),
            entry(date("12-29T23:59:59"), c, "m3", 400, tool: .claudeCode),
            entry(date("12-30T00:00:00"), b, "m1", 600),
            entry(date("12-30T03:00:00"), a, "m1", 700),
            entry(date("12-30T10:00:00"), a, "m2", 250),
            entry(now, u, nil, 50, issues: [.identityUnknown, .modelUnknown]),
            entry(now.addingTimeInterval(0.001), a, "m2", 5_000)
        ])
        let stats = try snapshot.statistics(asOf: now, calendar: shanghai)
        let reports = UsagePeriod.allCases.map { stats[$0] }
        #expect(reports.map(\.total?.tokens) == [1600, 4000, 5300])
        #expect(reports.map(\.total?.count) == [4, 6, 8])
        #expect(reports.map(\.observedDays.count) == [1, 3, 5])
        #expect(reports.map(\.localStart.day) == [30, 24, 1])
        #expect(reports.allSatisfy { $0.localEnd.day == 30 && $0.asOf == now })
        #expect(reports.map { $0.tools[.claudeCode]?.amount?.tokens } == [nil, 400, 400])
        #expect(reports.map { $0.tools[.codex]?.amount?.tokens } == [1600, 3600, 4900])
        for report in reports { try conserve(report) }

        func text(_ report: PeriodReport) -> [String] {
            report.byModel.map { "\($0.name) \($0.amount.tokens)" }
        }
        #expect(text(stats.today) == ["m1 1300", "m2 250", "未知模型 50"])
        #expect(text(stats.last7Days) == ["m2 2250", "m1 1300", "m3 400", "未知模型 50"])
        #expect(text(stats.last30Days) == ["m1 2600", "m2 2250", "m3 400", "未知模型 50"])
    }

    @Test func sharedModelsAcrossToolsAndIdentities() throws {
        let historical = Agent(.bot, "a", name: "Old")
        let current = Agent(.bot, "a", name: "Same", current: true)
        let another = Agent(.bot, "b", name: "Same")
        let previous = instant("2026-12-29T15:00:00+08:00")
        let events = [
            entry(previous, historical, "common", 3), entry(now, current, "common", 2),
            entry(now, current, "common", 5, tool: .claudeCode), entry(previous, another, "common", 10),
            entry(previous, Agent(.bot, "c", name: "Same · 1"), "m", 10),
            entry(now, Agent(.worker, "a"), "m", 10), entry(now, Agent(.worker, "b"), "m", 10),
            entry(now, Agent(.orcaChild, "kid"), "m", 10), entry(now, Agent(.codexChild, "kid"), "m", 10),
            entry(now, Agent(.claudeSubagent, "kid"), "m", 10, tool: .claudeCode),
            entry(now, Agent(.unknown, "x"), nil, 10), entry(now, Agent(.unknown, "y"), nil, 10),
            entry(now, u, nil, 10), entry(now.addingTimeInterval(1), Agent(.bot, "d", name: "Same"), "m", 1)
        ]
        let stats = try sample(events).statistics(asOf: now, calendar: shanghai)
        let reverse = try sample(events.reversed()).statistics(asOf: now, calendar: shanghai)
        for period in UsagePeriod.allCases {
            let report = stats[period]
            try conserve(report)
            #expect(report.byModel == reverse[period].byModel)
            #expect(report.byModel.map(\.id.name) == ["m", nil, "common"])
            #expect(report.byModel.map(\.amount.tokens) == (period == .today ? [50, 30, 7] : [60, 30, 20]))
            #expect(report.byModel.map(\.amount.count) == (period == .today ? [5, 3, 2] : [6, 3, 4]))
            #expect(report.tools[.claudeCode]?.amount?.tokens == 15)
        }
    }

    @Test func tiedModelsAndCompleteCalendarCoverage() throws {
        let today = shanghai.startOfDay(for: now)
        var events: [UsageEvent] = []
        for offset in 0..<30 {
            let date = try #require(shanghai.date(byAdding: .day, value: -offset, to: today))
            events += [entry(date, a, "z", 2), entry(date, a, "a", 2), entry(date, a, nil, 2)]
        }
        let stats = try sample(events, claude: .noObservations).statistics(asOf: now, calendar: shanghai)
        for period in UsagePeriod.allCases {
            let report = stats[period]
            #expect(report.days == report.observedDays)
            #expect(report.tools[.codex]?.observedDays == report.days)
            #expect(report.byModel.map(\.name) == ["a", "z", "未知模型"])
            #expect(report.total?.count == period.rawValue * 3)
            #expect(report.total?.tokens == Int128(period.rawValue * 6))
            try conserve(report)
        }
    }

    @Test func exactAmountsAndSharesBeyondMachineIntegerRange() throws {
        let n: Int64 = 1 << 53
        let stats = try sample([
            entry(now, a, "a", n), entry(now, b, "b", n + 1),
            entry(now, c, "big", .max, tool: .claudeCode), entry(now, c, "big", .max, tool: .claudeCode),
            entry(now, u, nil, 1 << 32)
        ]).statistics(asOf: now, calendar: shanghai)
        for period in UsagePeriod.allCases {
            let report = stats[period]
            try conserve(report)
            let large = Int128(Int64.max) * 2
            let expected = large + Int128(n) * 2 + 1 + (1 << 32)
            #expect(report.total?.tokens == expected)
            #expect(report.total?.exceedsInt64 == true)
            #expect(report.byModel.map(\.id.name) == ["big", "b", "a", nil])
            #expect(report.byModel.map(\.amount.tokens) == [large, Int128(n) + 1, Int128(n), 1 << 32])
            #expect(report.byModel[1].share.numerator == Int128(n) + 1)
            #expect(report.byModel[0].amount.count == 2)
            #expect(report.byModel[0].amount.exceedsInt64)
        }
    }
}
