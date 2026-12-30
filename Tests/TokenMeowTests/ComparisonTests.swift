import AppKit
import Testing
@testable import TokenMeow
@testable import TokenMeowCore

private func example(today: Int64 = 1_200, yesterday: Int64? = 1_000,
                     codex: Availability = .available) throws -> UsageDisplay {
    let now = Examples.now
    let prior = Examples.calendar.date(byAdding: .day, value: -1, to: now)!
    var events = [UsageEvent]()
    func add(_ date: Date, _ model: String, _ value: Int64) {
        events.append(.init(id: String(events.count), time: date, tool: .codex, agent: Agent(.unknown),
                            model: model, tokens: value, issues: [], compressed: false, stream: nil))
    }
    add(now, "Atlas", today - 300)
    add(now, "Luna", 300)
    if let yesterday { add(prior, "Atlas", yesterday) }
    add(prior.addingTimeInterval(0.001), "Luna", 500)
    let input = Snapshot(events: events, coverage: [
        .codex: Coverage(availability: codex),
        .claudeCode: Coverage(availability: codex == .partial ? .notDetected : .noObservations),
        .orca: Coverage(availability: .available)
    ])
    return UsageDisplay(statistics: try input.statistics(asOf: now, calendar: Examples.calendar), updated: now)
}

struct ComparisonTests {
    @Test func signedChangeUsesRawIntegersAndExplainsMissingValues() throws {
        #expect(try example().comparison == "较昨日同一时刻增加 20%")
        #expect(try example(today: 800).comparison == "较昨日同一时刻减少 20%")
        #expect(try example(today: 1_000).comparison == "与昨日同一时刻持平")
        #expect(try example(today: 3_005).comparison == "较昨日同一时刻增加 200.5%")
        #expect(TokenText.comparison(.change(delta: 1, baseline: .max - 1)) == "较昨日同一时刻增加 <0.1%")
        #expect(TokenText.comparison(.change(delta: .max - 1, baseline: 1)) == "较昨日同一时刻增加 ≥1,000,000%")
        for reason in [TodayComparison.noToday, .noYesterday, .noMatchingTime, .zeroBaseline,
                       .sourceUnavailable, .differentSources, .cached, .provisional] {
            let text = TokenText.comparison(reason)
            #expect(text.contains("暂不比较") && !text.contains("%"))
        }
        #expect(TokenText.comparison(.zeroBaseline).contains("用量为零"))
    }
}

// Keep the new fixtures in their own suites. Cross-file extensions can
// change when Swift Testing runs the existing AppKit and async suites.
@MainActor
struct ComparisonNativePreviewTests {
    @Test func todayComparisonLayoutCoverageAndPeriodSwitches() async throws {
        try await withAppKit {
            let preview = NativePreviewTests()
            let state = try example()
            for (name, width, height, appearance) in [
                ("light", 368.0, 604.0, NSAppearance.Name.aqua),
                ("narrow-dark", 294.0, 420.0, .darkAqua),
                ("narrow-light", 294.0, 420.0, .aqua)
            ] {
                let f = try preview.fixture(width: width, height: height)
                f.view.appearance = NSAppearance(named: appearance)
                f.open(state)
                let label = f.view.comparisonLabel
                #expect(label.superview === f.view)
                #expect(label.stringValue == "较昨日同一时刻增加 20%")
                #expect(label.toolTip == "昨日同一时刻 · 1,000 Token")
                #expect(label.frame.minY > f.view.totalHint.frame.maxY + 20)
                #expect(label.frame.maxY < f.view.metrics.periodsY && f.view.frame.height <= height)
                #expect(label.intrinsicContentSize.width <= label.frame.width)
                #expect(f.view.display.today == "1.2K" && f.view.rows.map(\.amount.tokens) == [900, 300])
                try preview.capture(f.view, "comparison-up-" + name)
                for period in [UsagePeriod.last7Days, .last30Days] {
                    f.view.act(.period(period))
                    #expect(label.superview == nil && f.view.display.today == "1.2K")
                    try f.button("day-\(period.rawValue - 2)").performClick(nil)
                    #expect(f.view.selection?.total?.tokens == 1_500)
                    #expect(label.superview == nil)
                }
                f.view.act(.period(.today))
                #expect(label.superview === f.view && f.view.selection == nil)
            }
            let narrow = try preview.fixture(width: 294, height: 420)
            narrow.view.appearance = NSAppearance(named: .darkAqua)
            narrow.open(state)
            let label = narrow.view.comparisonLabel
            for (name, display, text) in [
                ("down", try example(today: 800), "减少 20%"),
                ("flat", try example(today: 1_000), "持平"),
                ("partial", try example(codex: .partial), "增加 20%"),
                ("empty", try example(yesterday: nil), "昨日同期无记录"),
                ("different", UsageDisplay(statistics: try Examples.report(), updated: Examples.now), "记录来源不同"),
                ("missing", try example(codex: .inaccessible), "用量来源不可用"),
                ("cached", try example(codex: .cachedOnly), "含历史缓存")
            ] {
                narrow.view.update(display, login: .init())
                #expect(label.stringValue.contains(text))
                #expect(label.intrinsicContentSize.width <= label.frame.width)
                if name == "partial" {
                    #expect(try narrow.button("coverage").title.contains("来源不全"))
                }
                if label.stringValue.contains("暂不比较") {
                    #expect(!label.stringValue.contains("%") && label.toolTip == nil)
                }
                try preview.capture(narrow.view, "comparison-" + name + "-narrow-dark")
            }
        }
    }
}

private actor ComparisonFeed {
    var reads = 0
    func load() throws -> UsageStatistics {
        reads += 1
        if reads == 3 { throw StatisticsError.invalidCalendarRange }
        let value: Int64 = reads == 1 ? 1_200 : reads == 2 ? 800 : 1_000
        return try #require(example(today: value).statistics)
    }
}

extension ComparisonTests {
    @Test @MainActor func comparisonRefreshesOnWakeAndWithholdsStalePercentOnFailure() async throws {
        let feed = ComparisonFeed()
        let cycle = RefreshCycle(read: { try await feed.load() })
        defer { cycle.stop() }
        var state = UsageDisplay()
        cycle.onDisplay = { state = $0 }
        func waitForUpdate() async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while state.refreshing && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            try #require(!state.refreshing)
        }
        cycle.start()
        try await waitForUpdate()
        #expect(state.comparison == "较昨日同一时刻增加 20%")
        cycle.calendarChanged() // Same handler for wake, clock, midnight and time-zone changes.
        #expect(state.comparison?.contains("%") != true)
        try await waitForUpdate()
        #expect(state.comparison == "较昨日同一时刻减少 20%")
        cycle.refresh()
        try await waitForUpdate()
        #expect(state.today == "800" && state.comparison == "更新失败，暂不比较")
        cycle.refresh()
        try await waitForUpdate()
        #expect(state.today == "1K" && state.comparison == "与昨日同一时刻持平")
    }
}
