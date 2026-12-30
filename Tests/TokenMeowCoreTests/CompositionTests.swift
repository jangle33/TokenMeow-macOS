import Foundation
import Testing
@testable import TokenMeowCore

struct CompositionTests {
    private let path = "codex/sessions/demo.jsonl"
    private let project = "claude/projects/demo.jsonl"
    private let end = instant("2025-01-02T12:00:00Z")
    private let utc = calendarIn("UTC")

    private func codex(read: Int = 600) -> String {
        let usage = """
        {"input_tokens":1000,"cached_input_tokens":\(read),"cache_write_input_tokens":0,"output_tokens":100,"reasoning_output_tokens":20,"total_tokens":1100}
        """
        return meta("example") + task("turn", "Atlas") + """
        {"timestamp":"2025-01-02T00:00:01.123Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":\(usage),"last_token_usage":\(usage)}}}

        """
    }

    private func claude(_ output: Int, final: Bool) -> String {
        let buckets = #","cache_creation":{"ephemeral_5m_input_tokens":10,"ephemeral_1h_input_tokens":20},"iterations":[{"output_tokens":20}]"#
        return assistant("message", "request", [80, 30, 70, output], final ? 3 : 2,
                         final: final, extra: buckets, model: "Atlas")
    }

    private func verify(_ amount: UsageAmount, _ values: [Int128], missing: Int128 = 0,
                        conflicting: Int128 = 0) {
        let parts = amount.composition
        #expect([parts.newInput, parts.cacheRead, parts.cacheWrite, parts.output] == values)
        #expect(parts.missing == missing && parts.conflicting == conflicting)
        #expect(parts.measured + parts.missing + parts.conflicting == amount.tokens)
    }

    @Test func disjointCountsAfterReplayRevisionAndCrossSourceMerge() async throws {
        let box = try Sandbox()
        try box.write(path, codex())
        try box.archive("codex/archived_sessions/copy.jsonl.zst", codex())
        try box.write(project, claude(5, final: false))
        let collector = Collector(locations: box.locations)
        let initial = try await collector.refresh().statistics(asOf: end, calendar: utc)
        verify(try #require(initial.today.total), [480, 670, 30, 105])
        #expect(initial.today.total?.provisionalTokens == 185)

        let final = claude(20, final: true)
        try box.write(project, final + final, append: true)
        try box.write("claude/projects/copy.jsonl", final)
        let input = await collector.refresh()
        #expect(input.events.map(\.tokens) == [1_100, 200])
        #expect(input.coverage[.codex]?.duplicates == 1)
        #expect(input.coverage[.claudeCode]?.duplicates == 3)
        let stats = try input.statistics(asOf: end, calendar: utc)
        for period in UsagePeriod.allCases {
            let report = stats[period]
            #expect(report.byModel.map(\.name) == ["Atlas"])
            let model = try #require(report.byModel.first)
            #expect(model.amount.tokens == 1_300 && model.amount.provisionalTokens == 0)
            verify(model.amount, [480, 670, 30, 120])
            verify(try #require(report.tools[.codex]?.amount), [400, 600, 0, 100])
            verify(try #require(report.tools[.claudeCode]?.amount), [80, 70, 30, 20])
            #expect(model.amount == report.total && report.daily.last?.total == report.total)
        }
        let replay = await collector.refresh()
        #expect(replay.events == input.events)
        #expect(replay.coverage[.claudeCode]?.bytesRead == 0)
    }

    @Test func cumulativeGrowthBelongsToItsOwnDayAndModel() async throws {
        let box = try Sandbox()
        let first = meta("demo") + task("a", "Atlas") + token(1, 10, 10)
        let later = task("b", "Luna") + token(2, 13, 3).replacingOccurrences(of: "01-01T", with: "01-02T")
        try box.write(path, first + later)
        let stats = try await Collector(locations: box.locations).refresh().statistics(asOf: end, calendar: utc)
        verify(try #require(stats.today.total), [6, 3, 0, 6])
        #expect(stats.today.byModel.map(\.name) == ["Luna"])
        verify(try #require(stats.last7Days.daily[5].total), [20, 10, 0, 20])
        verify(try #require(stats.last7Days.total), [26, 13, 0, 26])
        #expect(stats.last7Days.byModel.map(\.amount.tokens) == [50, 15])
    }

    @Test func equalTotalsWithContradictoryCopiesStayUnsplitUntilResolved() async throws {
        let box = try Sandbox()
        try box.write(path, codex())
        let copy = "codex/archived_sessions/same.jsonl.zst"
        try box.archive(copy, codex(read: 500))
        let collector = Collector(locations: box.locations)
        let disputed = try await collector.refresh().statistics(asOf: end, calendar: utc)
        let amount = try #require(disputed.today.total)
        #expect(amount.count == 1 && amount.tokens == 1_100)
        verify(amount, [0, 0, 0, 0], conflicting: 1_100)
        try FileManager.default.removeItem(at: box.base.appendingPathComponent(copy))
        let live = try await collector.refresh().statistics(asOf: end, calendar: utc)
        verify(try #require(live.today.total), [400, 600, 0, 100])
    }

    @Test func cachedCountsSurviveDisconnectCorrectionAndRestart() async throws {
        let box = try Sandbox()
        try box.write(path, codex())
        try box.write(project, claude(20, final: true))
        var reader: Collector? = Collector(locations: box.locations)
        let live = await reader!.refresh()
        reader = nil
        let fm = FileManager.default
        let roots = [box.locations.codex, box.locations.claudeProjects]
        for root in roots { try fm.moveItem(at: root, to: root.appendingPathExtension("offline")) }
        reader = Collector(locations: box.locations)
        let offline = await reader!.refresh()
        #expect(offline.events.map(\.id) == live.events.map(\.id))
        let cached = try offline.statistics(asOf: end, calendar: utc).today
        #expect(cached.state == .cachedOnly && cached.total?.cachedTokens == 1_300)
        verify(try #require(cached.total), [480, 670, 30, 120])
        for root in roots { try fm.moveItem(at: root.appendingPathExtension("offline"), to: root) }
        try box.write(path, codex(read: 500))
        try box.write(project, claude(40, final: true))
        let corrected = await reader!.refresh()
        #expect(corrected.events.map(\.tokens) == [1_100, 220])
        let stats = try corrected.statistics(asOf: end, calendar: utc)
        verify(try #require(stats.today.total), [580, 570, 30, 140])
        #expect(stats.today.total?.cachedTokens == 0)
        reader = nil
        let restored = await Collector(locations: box.locations).refresh()
        #expect(restored.events == corrected.events)
        #expect(restored.coverage[.codex]?.filesReused == 1 && restored.coverage[.claudeCode]?.filesReused == 1)
    }

    @Test func incompleteAndInvalidSplitsPreserveEveryTrustedTotal() throws {
        let values: [(Int64, TokenSplit)] = [
            (20, .missing),
            (10, .measured(newInput: 5, cacheRead: 6, cacheWrite: 0, output: 0)),
            (10, .measured(newInput: 5, cacheRead: 4, cacheWrite: 0, output: 0)),
            (4, .measured(newInput: -1, cacheRead: 5, cacheWrite: 0, output: 0)),
            (7, .measured(newInput: .max, cacheRead: .max, cacheWrite: .max, output: .max)),
            (.max, .measured(newInput: .max, cacheRead: 0, cacheWrite: 0, output: 0)),
            (.max, .measured(newInput: .max, cacheRead: 0, cacheWrite: 0, output: 0))
        ]
        let events = values.enumerated().map { index, item in
            UsageEvent(id: String(index), time: end, tool: .codex, agent: Agent(.unknown), model: nil,
                       tokens: item.0, issues: [], compressed: false, stream: nil, split: item.1)
        }
        let stats = try Snapshot(events: events, coverage: [:]).statistics(asOf: end, calendar: utc)
        let sum = 2 * Int128(Int64.max)
        let row = try #require(stats.last30Days.byModel.first)
        #expect(row.name == "未知模型" && row.amount.tokens == sum + 51)
        verify(row.amount, [sum, 0, 0, 0], missing: 20, conflicting: 31)
        #expect(row.amount == stats.today.total && row.amount == stats.last7Days.total)
    }
}
