import Foundation
@testable import TokenMeow
@testable import TokenMeowCore

// Synthetic events for the native view tests. This file is not linked into the app.
enum Examples {
    static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return value
    }

    static let now = try! Date("2026-12-30T14:32:00+08:00", strategy: .iso8601)

    static func report(extra: Int = 0, empty: Bool = false, partial: Bool = false) throws -> UsageStatistics {
        let a = Agent(.bot, "a", name: extra > 0 ? "橘子实验室 · 交互设计与前端开发协作小组" : "橘子实验室")
        let b = Agent(.bot, "b", name: "开发助手")
        let c = Agent(.bot, "c", name: "审查助手")
        var events: [UsageEvent] = []
        func add(_ agent: Agent, _ model: String, _ n: Int64, _ ago: Int, _ tool: Source = .codex) {
            let date = calendar.date(byAdding: .day, value: -ago, to: now)!
            events.append(UsageEvent(id: String(events.count), time: date, tool: tool, agent: agent, model: model,
                                     tokens: n, issues: [], compressed: false, stream: nil))
        }
        if !empty {
            add(a, "GPT-5.4", 51_200, 0)
            add(a, "GPT-5.4 mini", 25_000, 0)
            add(b, "GPT-5.4 mini", 32_400, 0)
            if !partial { add(c, "Sonnet 4.6", 19_800, 0, .claudeCode) }
            add(a, "GPT-5.4", 184_700, 1)
            add(a, "GPT-5.4 mini", 97_500, 2)
            add(b, "GPT-5.4 mini", 100_000, 3)
            add(b, "GPT-5.4 mini", 115_300, 4)
            if !partial { add(c, "Sonnet 4.6", 91_500, 5, .claudeCode) }
            add(a, "GPT-5.4", 728_800, 7)
            add(a, "GPT-5.4 mini", 333_800, 8)
            add(b, "GPT-5.4 mini", 829_800, 12)
            if !partial { add(c, "Sonnet 4.6", 320_200, 21, .claudeCode) }
            for i in 0..<extra {
                add(Agent(.worker, "s\(i)"), "Model \(i)", Int64(9100 - i), 0)
            }
        }
        let visible = Coverage(availability: empty ? .noObservations : .available)
        let snapshot = Snapshot(events: events, coverage: [
            .codex: partial ? Coverage(availability: .partial) : visible,
            .claudeCode: partial ? Coverage(availability: .notDetected) : visible,
            .orca: Coverage(availability: .available)
        ])
        return try snapshot.statistics(asOf: now, calendar: calendar)
    }
}

extension Examples {
    static let trendCutoff = try! Date("2027-01-05T14:32:00+08:00", strategy: .iso8601)

    static func trend(shift: Int = 0, bonus: Int64 = 0, calendar: Calendar = calendar) throws -> UsageDisplay {
        let values: [Int64?] = [
            128_400, 184_700, 97_500, nil, 115_300, 91_500, 7, 178_800, 133_800, nil,
            140_000, 89_200, 132_500, 117_800, 42_100, 26_000, 82_500, 163_000, 76_000, 5_400,
            18_500, 120_200, 40_400, 85_000, nil, 43_600, 75_500, 111_000, 146_000, 52_300
        ]
        var events = [UsageEvent]()
        for (i, value) in values.enumerated() {
            guard let value else { continue }
            let date = Self.calendar.date(byAdding: .day, value: -i, to: trendCutoff)!
            func add(_ model: String, _ n: Int64, _ agent: Agent) {
                events.append(.init(id: String(events.count), time: date, tool: agent.kind == .claude ? .claudeCode : .codex,
                                    agent: agent, model: model, tokens: n, issues: [], compressed: false, stream: nil))
            }
            if i == 0 {
                add("GPT-5.4 mini", 25_000, Agent(.bot, "a"))
                add("GPT-5.4 mini", 32_400 + bonus, Agent(.worker, "b"))
                add("GPT-5.4", 51_200, Agent(.bot, "a"))
                add("Sonnet 4.6", 19_800, Agent(.claude))
            } else if i == 1 {
                add("GPT-5.4", 110_820, Agent(.worker, "b"))
                add("Sonnet 4.6", 73_880, Agent(.claude))
            } else {
                add(i.isMultiple(of: 2) ? "GPT-5.4 mini" : "GPT-5.4", value, Agent(.bot, "a"))
            }
        }
        let now = Self.calendar.date(byAdding: .day, value: shift, to: trendCutoff)!
        let coverage = Dictionary(uniqueKeysWithValues: Source.allCases.map { ($0, Coverage(availability: .available)) })
        let stats = try Snapshot(events: events, coverage: coverage).statistics(asOf: now, calendar: calendar)
        return UsageDisplay(statistics: stats, updated: now)
    }
}
