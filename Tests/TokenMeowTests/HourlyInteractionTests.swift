import AppKit
import Testing
@testable import TokenMeow
@testable import TokenMeowCore

private func hourlyExample(bonus: Int64 = 0, tie: Bool = false, availability: Availability = .available,
                           calendar: Calendar = Examples.calendar, now: Date = Examples.now) throws -> UsageDisplay {
    let start = Examples.calendar.startOfDay(for: Examples.now)
    var events = [UsageEvent]()
    func add(_ hour: Int, _ model: String?, _ tokens: Int64, _ tool: Source = .codex,
             _ split: TokenSplit? = nil, time: Date? = nil) {
        let measured = TokenSplit.measured(newInput: tokens - 100, cacheRead: 60, cacheWrite: 0, output: 40)
        events.append(UsageEvent(id: String(events.count), time: time ?? start.addingTimeInterval(Double(hour * 3600)),
                                 tool: tool, agent: Agent(.unknown), model: model, tokens: tokens, issues: [],
                                 compressed: false, stream: nil, split: split ?? measured))
    }
    add(-192, "Atlas", 12_000)
    add(-16, "Atlas", 10_000)
    add(-15, "Luna", 5_000, .claudeCode)
    add(-9, "Luna", 1_000)
    add(0, "Atlas", 1_200)
    add(1, nil, 400)
    add(7, "Luna", 600)
    add(8, "Luna", 2_100)
    add(9, "Atlas", 2_200 + bonus, .codex, .measured(newInput: 800, cacheRead: 1_200, cacheWrite: 0, output: 200 + bonus))
    add(9, "Atlas", 800, .claudeCode, .measured(newInput: 320, cacheRead: 280, cacheWrite: 120, output: 80))
    add(9, "Luna", 1_800)
    add(9, nil, 200, .codex, .missing)
    add(10, "Atlas", 2_700)
    add(11, "Luna", 700)
    add(12, "Atlas", 500)
    add(13, "Luna", 2_000)
    add(14, "Atlas", tie ? 5_000 : 2_800, time: Examples.now)
    add(14, "Luna", 99_999, time: Examples.now.addingTimeInterval(0.001))
    let coverage = Dictionary(uniqueKeysWithValues: Source.allCases.map { ($0, Coverage(availability: availability)) })
    let stats = try Snapshot(events: events, coverage: coverage).statistics(asOf: now, calendar: calendar)
    return UsageDisplay(statistics: stats, updated: now)
}

// These fixtures share NSApp's event queue. Give each native host its own
// tracking turn while leaving the other suites and refresh timers concurrent.
@Suite(.serialized)
@MainActor
struct HourlyInteractionTests {
    private let preview = NativePreviewTests()

    private func capture(_ fixture: PanelFixture, _ name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["TOKENMEOW_PREVIEWS"] else { return }
        let view = fixture.view
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * 2,
            pixelsHigh: Int(view.bounds.height) * 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"), options: .atomic)
    }

    @Test func realHourButtonsReconcileModelsDetailsAndBothDailyCharts() async throws {
        await Task.yield()
        try await withAppKit {
            let f = try preview.fixture()
            f.view.appearance = NSAppearance(named: .aqua)
            var state = try hourlyExample()
            state.cat = .watching
            f.open(state)
            let stats = try #require(state.statistics)
            #expect(stats.hourly.compactMap(\.total?.tokens) == [1200, 400, 600, 2100, 5000, 2700, 700, 500, 2000, 2800])
            #expect(f.view.rows.map(\.amount.tokens) == [10_200, 7_200, 600])
            #expect(f.view.comparisonLabel.stringValue == "较昨日同一时刻增加 20%")
            #expect(try f.button("hour-peak").accessibilityLabel() == "高峰 09:00–10:00 · 5,000 Token")
            try capture(f, "hours-overview")
            try f.press("hour-9") {}
            #expect(f.view.hourSelection == stats.hourly[9])
            #expect(f.view.rows.map(\.name) == ["Atlas", "Luna", "未知模型"])
            #expect(f.view.rows.map(\.amount.tokens) == [3_000, 1_800, 200])
            #expect(f.view.rows.allSatisfy { $0.share == UsageShare(numerator: $0.amount.tokens, denominator: 5_000) })
            #expect(try f.button("row-0").title.contains("占本时段 60%"))
            #expect(f.view.display.today == "18K" && f.view.display.cat == .watching)
            #expect(f.view.totalHint.accessibilityValue() as? String == "18,000 Token")
            #expect(f.view.comparisonLabel.stringValue == state.comparison)
            try f.press("row-0") {}
            let pane = try #require(f.view.scroll.documentView?.subviews.first { $0 is ModelDetails })
            #expect(f.visible.contains(pane.frame))
            #expect(pane.subviews.compactMap { $0.accessibilityValue() as? String } ==
                    ["1,120 Token", "1,480 Token", "120 Token", "280 Token"])
            try capture(f, "hours-details")
            try f.press("whole-period") {}
            #expect(f.view.selectedHour == nil && f.view.rows == stats.today.byModel)
            try f.press("hour-9") {}
            try f.press("hour-9") {}
            #expect(f.view.selectedHour == nil)
            for period in [UsagePeriod.last7Days, .last30Days] {
                try f.press("hour-14") {}
                try f.press("period-\(period.rawValue)") {}
                #expect(f.view.hourSelection == nil && f.view.rows == stats[period].byModel)
                #expect(stats[period].total?.tokens == (period == .last7Days ? 34_000 : 46_000))
                try f.press("day-\(period.rawValue - 2)") {}
                #expect(f.view.selection?.total?.tokens == 16_000 && f.view.display.today == "18K")
                try f.press("period-1") {}
                #expect(f.view.selection == nil && f.view.rows == stats.today.byModel)
            }
        }
    }

    @Test func narrowChartHitTargetsEmptyFutureCurrentAndCoverage() async throws {
        await Task.yield()
        try await withAppKit {
            let f = try preview.fixture(width: 294, height: 420)
            f.view.appearance = NSAppearance(named: .darkAqua)
            let state = try hourlyExample(tie: true, availability: .partial)
            f.open(state)
            let slots = try #require(state.statistics?.hourly)
            let columns = f.view.controls.filter { $0.command.isChartColumn }
            try #require(columns.count == 24)
            for (i, item) in columns.enumerated() {
                if i > 0 { #expect(columns[i - 1].frame.maxX == item.frame.minX) }
                #expect(item.frame.width >= 10 && item.frame.height >= 48)
                #expect(item.command == .hour(slots[i].slot))
                for x in [0.5, item.bounds.width - 0.5] {
                    for y in [0.5, item.bounds.height - 0.5] {
                        let point = item.convert(CGPoint(x: x, y: y), to: f.view.superview)
                        #expect(f.view.hitTest(point) === item)
                    }
                }
            }
            #expect(try f.button("hour-peak").title.contains("09:00–10:00、14:00–15:00"))
            try capture(f, "hours-narrow-dark")
            try f.select("hour-peak")
            try f.press("hour-peak") {}
            #expect(f.view.selectedHour?.hour == 9)
            #expect(try f.focus === f.button("hour-peak"))
            f.focus?.performClick(nil)
            #expect(f.view.selectedHour?.hour == 14)
            #expect(f.view.selectionHint.accessibilityLabel()?.contains("进行中 · 截至 14:32 · 高峰 · 部分覆盖") == true)
            try capture(f, "hours-current-tie")
            try f.press("hour-2") {}
            #expect(f.view.rows.isEmpty && f.view.selectionTracking.text.contains("无记录"))
            try f.press("hour-23") {}
            #expect(f.view.rows.isEmpty && f.view.selectionTracking.text.contains("尚未开始"))
            #expect(!f.view.selectionTracking.text.contains("0 Token"))
            try capture(f, "hours-future")
            f.view.appearance = NSAppearance(named: .aqua)
            f.view.update(try hourlyExample(availability: .cachedOnly), login: .init())
            try f.press("hour-9") {}
            try f.press("row-0") {}
            #expect(f.view.selectionTracking.text.contains("仅缓存"))
            #expect(f.view.hourSelection?.total?.cachedTokens == 5_000 && f.view.frame.height <= 420)
            try capture(f, "hours-narrow-cached")
            f.open(.init(statistics: try Examples.report(empty: true)))
            #expect(f.view.controls.filter { $0.command.isChartColumn }.count == 24)
            #expect(!f.view.controls.contains { $0.identifier?.rawValue == "hour-peak" })
            #expect(f.view.rows.isEmpty && f.view.display.today == "—")
            try capture(f, "hours-empty")
        }
    }

    @Test func hoverAndKeyboardExposeExactStatesAndReturnFocus() async throws {
        await Task.yield()
        try await withAppKit {
            let f = try preview.fixture()
            f.view.appearance = NSAppearance(named: .aqua)
            f.open(try hourlyExample())
            f.showTransparent()
            defer { f.view.hints.dismiss(); f.window.orderOut(nil) }
            try f.hover(9, column: "hour")
            #expect(f.view.hints.popup?.contentView?.accessibilityLabel() == "5,000 Token\n09:00–10:00 · 高峰")
            try preview.captureHover(f, "hours-hover")
            try f.hover(9, exit: true, column: "hour")
            #expect(f.view.hints.source == nil)
            try f.select("period-30")
            f.view.focusNext(backwards: false, rowsOnly: false)
            #expect(try f.focus === f.button("hour-0"))
            #expect(f.view.moveInChart(backwards: true))
            #expect(f.view.hints.popup?.contentView?.accessibilityLabel() == "尚未开始\n23:00–24:00")
            try f.select("hour-13")
            #expect(f.view.moveInChart(backwards: false))
            #expect(f.view.hints.popup?.contentView?.accessibilityLabel() ==
                    "2,800 Token\n14:00–15:00 · 进行中 · 截至 14:32")
            try preview.captureHover(f, "hours-keyboard")
            f.focus?.performClick(nil)
            #expect(f.view.selectedHour?.hour == 14 && f.view.rows.first?.amount.tokens == 2_800)
            try f.select("whole-period")
            f.focus?.performClick(nil)
            #expect(f.view.hourSelection == nil && f.focus?.command.isChartColumn == true)
        }
    }
}

extension HourlyInteractionTests {
    @Test func repeatedHourButtonsStayDistinctWhenTheOffsetChanges() async throws {
        await Task.yield()
        try await withAppKit {
            var local = Examples.calendar
            local.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
            let first = try Date("2025-11-02T08:30:00Z", strategy: .iso8601)
            let second = first.addingTimeInterval(3600)
            let events = [first, second].enumerated().map { i, time in
                UsageEvent(id: String(i), time: time, tool: .codex, agent: Agent(.unknown),
                           model: i == 0 ? "Atlas" : "Luna", tokens: i == 0 ? 421 : 728, issues: [],
                           compressed: false, stream: nil)
            }
            let source = Snapshot(events: events, coverage: [.codex: Coverage(availability: .available),
                                                             .claudeCode: Coverage(availability: .noObservations)])
            let f = try preview.fixture()
            f.view.appearance = NSAppearance(named: .darkAqua)
            f.open(.init(statistics: try source.statistics(asOf: first, calendar: local), updated: first))
            #expect(f.view.controls.filter { $0.command.isChartColumn }.count == 25)
            #expect(try f.button("hour-2").title.contains("尚未开始"))
            try f.press("hour-1") {}
            let key = f.view.selectedHour
            let later = try source.statistics(asOf: second, calendar: local)
            f.view.update(.init(statistics: later, updated: second), login: .init())
            #expect(f.view.selectedHour == key && key?.occurrence == 1)
            #expect(f.view.hourSelection?.total?.tokens == 421 && f.view.rows.first?.name == "Atlas")
            #expect(f.view.selectionTracking.text.contains("01:00–02:00① · 第 1 段 UTC−07:00"))
            try capture(f, "hours-fold-first")
            try f.select("hour-1")
            #expect(f.view.moveInChart(backwards: false))
            #expect(try f.focus === f.button("hour-2"))
            f.focus?.performClick(nil)
            #expect(f.view.selectionTracking.text.contains("01:00–02:00② · 第 2 段 UTC−08:00"))
            #expect(f.view.hourSelection?.total?.tokens == 728 && f.view.rows.first?.name == "Luna")
            #expect(f.view.display.today == "1.15K" && f.view.selectedHour?.occurrence == 2)
            try capture(f, "hours-fold-second")
            f.showTransparent()
            defer { f.view.hints.dismiss(); f.window.orderOut(nil) }
            try f.hover(2, column: "hour")
            try preview.captureHover(f, "hours-fold-hover")
        }
    }

    @Test func changingDateOrZoneRejectsHeldAndPreviouslySelectedHours() async throws {
        await Task.yield()
        try await withAppKit {
            let current = try hourlyExample()
            // An equal offset alone cannot make an old time zone's key valid.
            var other = Examples.calendar
            other.timeZone = try #require(TimeZone(identifier: "Asia/Singapore"))
            for next in [try hourlyExample(calendar: other),
                         try hourlyExample(now: Examples.now.addingTimeInterval(86400))] {
                let f = PanelFixture()
                f.open(current)
                try f.press("hour-9") {}
                try f.press("hour-14") { f.view.update(next, login: .init()) }
                #expect(f.view.selectedHour == nil && f.view.rows == next.statistics?.today.byModel)
                f.open(current)
                try f.press("hour-peak") { f.view.update(next, login: .init()) }
                #expect(f.view.selectedHour == nil)
            }
            let f = PanelFixture()
            f.open(current)
            try f.press("hour-9") {}
            f.view.update(.init(refreshing: true), login: .init())
            f.view.update(current, login: .init())
            #expect(f.view.selectedHour == nil)
            let changed = try hourlyExample(bonus: 700)
            try f.press("hour-9") { f.view.update(changed, login: .init()) }
            #expect(f.view.hourSelection?.total?.tokens == 5_700)
            f.view.update(.init(statistics: changed.statistics, failed: true), login: .init())
            #expect(f.view.selectedHour?.hour == 9 && f.view.display.failed)
            let early = try hourlyExample(now: Examples.now.addingTimeInterval(-6 * 3600))
            f.open(current)
            try f.press("hour-peak") { f.view.update(early, login: .init()) }
            #expect(f.view.selectedHour == nil && f.view.display.today == early.today)
        }
    }
}

private actor HourlyFeed {
    private var reads: Int64 = 0
    func next() throws -> UsageStatistics {
        defer { reads += 1 }
        return try #require(hourlyExample(bonus: reads * 100).statistics)
    }
}

extension HourlyInteractionTests {
    @Test func timerAndManualRefreshKeepSlotExpandedModelAndUpdatedDenominator() async throws {
        await appKitHost.value
        let feed = HourlyFeed()
        let f = PanelFixture()
        let cycle = RefreshCycle { try await feed.next() }
        defer { cycle.stop() }
        var completed = 0
        cycle.onDisplay = { state in
            f.view.update(state, login: .init())
            guard !state.refreshing else { return }
            completed += 1
            if completed == 1 {
                f.open(state)
                if let slot = state.statistics?.hourly[9].slot { f.view.act(.hour(slot)) }
                if let model = f.view.rows.first?.id { f.view.act(.amount(model)) }
            } else if completed == 2 {
                cycle.stop()
            }
        }
        func waitFor(_ count: Int) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while completed < count && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            try #require(completed == count)
            let extra = Int128(count - 1) * 100
            #expect(f.view.selectedHour?.hour == 9 && f.view.expandedModel?.label == "Atlas")
            #expect(f.view.rows.first?.share == UsageShare(numerator: 3000 + extra, denominator: 5000 + extra))
            #expect(f.view.rows.first?.amount.composition.output == 280 + extra)
            #expect(f.view.display.statistics?.today.total?.tokens == 18_000 + extra)
        }
        cycle.start(interval: 0.05)
        try await waitFor(2)
        f.view.onCommand = { command in if command == .refresh { cycle.refresh() } }
        try await withAppKit { try f.press("refresh") {} }
        try await waitFor(3)
    }
}
