import AppKit
import Testing
@testable import TokenMeowCore
@testable import TokenMeow

private func modelDisplay(bonus: Int64 = 0, promote: Bool = false, remove: Bool = false,
                          incomplete: Bool = false) throws -> UsageDisplay {
    var events: [UsageEvent] = []
    func add(_ ago: Int, _ model: String?, _ tool: Source, _ tokens: Int64, _ split: TokenSplit) {
        let date = Examples.calendar.date(byAdding: .day, value: -ago, to: Examples.now)!
        events.append(UsageEvent(id: String(events.count), time: date, tool: tool, agent: Agent(.unknown),
                                 model: model, tokens: tokens, issues: [], compressed: false, stream: nil, split: split))
    }
    if !remove {
        add(0, "Atlas", .codex, 1_100 + bonus, .measured(newInput: 400, cacheRead: 600, cacheWrite: 0, output: 100 + bonus))
        add(0, "Atlas", .claudeCode, 200, .measured(newInput: 80, cacheRead: 70, cacheWrite: 30, output: 20))
        if incomplete {
            add(0, "Atlas", .codex, 42, .missing)
            add(0, "Atlas", .codex, 28, .conflicting)
        }
    }
    let other: Int64 = promote ? 4_000 : 400
    add(0, "Luna", .codex, other, .measured(newInput: other - 50, cacheRead: 20, cacheWrite: 0, output: 30))
    add(0, nil, .codex, 100, incomplete ? .missing : .measured(newInput: 0, cacheRead: 80, cacheWrite: 0, output: 20))
    add(1, "Atlas", .codex, 900, .measured(newInput: 300, cacheRead: 500, cacheWrite: 0, output: 100))
    add(1, "Atlas", .claudeCode, 100, .measured(newInput: 20, cacheRead: 40, cacheWrite: 10, output: 30))
    add(1, "Luna", .codex, 500, .measured(newInput: 350, cacheRead: 50, cacheWrite: 0, output: 100))
    add(8, "Atlas", .codex, 800, .measured(newInput: 250, cacheRead: 400, cacheWrite: 0, output: 150))
    let coverage = Dictionary(uniqueKeysWithValues: Source.allCases.map { ($0, Coverage(availability: .available)) })
    let stats = try Snapshot(events: events, coverage: coverage).statistics(asOf: Examples.now, calendar: Examples.calendar)
    return UsageDisplay(statistics: stats, updated: Examples.now)
}

@MainActor
private func details(_ f: PanelFixture) throws -> ModelDetails {
    let all = try #require(f.view.scroll.documentView?.subviews.compactMap { $0 as? ModelDetails })
    try #require(all.count == 1)
    return try #require(all.first)
}

@MainActor
private func check(_ f: PanelFixture, _ amounts: [Int128]) throws {
    let pane = try details(f)
    let values = pane.subviews.compactMap { $0.accessibilityValue() as? String }
    #expect(values == amounts.map(TokenText.exact))
    #expect(pane.subviews.allSatisfy { pane.bounds.contains($0.frame) })
    #expect(f.visible.contains(pane.frame))
    let active = try #require(f.view.controls.first { $0.command.isListItem && $0.isAccessibilityExpanded() })
    #expect(active.frame.maxY == pane.frame.minY)
    #expect(active.command == f.view.expandedModel.map(PanelAction.amount))
    #expect(f.visible.contains(active.frame))
    #expect(!f.view.controls.contains { $0.command.isListItem && $0.frame.intersects(pane.frame) })
}

@MainActor
struct ModelDetailsNativePreviewTests {
    @Test func compositionFollowsPeriodAndSelectedDateInBothAppearances() async throws {
        try await withAppKit {
            let preview = NativePreviewTests()
            for (name, width, height, appearance) in [
                ("light", 368.0, 604.0, NSAppearance.Name.aqua),
                ("narrow-light", 294.0, 420.0, .aqua),
                ("narrow-dark", 294.0, 420.0, .darkAqua)
            ] {
                let f = try preview.fixture(width: width, height: height)
                f.view.appearance = NSAppearance(named: appearance)
                f.open(try modelDisplay())
                #expect(f.view.comparisonLabel.stringValue == "较昨日同一时刻增加 20%")
                try f.press("row-0") {}
                try check(f, [480, 670, 30, 120])
                #expect(try f.button("row-0").title.contains("72.2%"))
                try preview.capture(f.view, "details-today-" + name)
                for period in [UsagePeriod.last7Days, .last30Days] {
                    f.view.act(.period(period))
                    let week = period == .last7Days
                    try check(f, week ? [800, 1_210, 40, 250] : [1_050, 1_610, 40, 400])
                    #expect(f.view.display.today == "1.8K" && f.view.comparisonLabel.superview == nil)
                    try preview.capture(f.view, (week ? "details-week-" : "details-month-") + name)
                    try f.press("day-\(period.rawValue - 2)") {}
                    try check(f, [320, 540, 10, 130])
                    #expect(try f.button("row-0").title.contains("占当日 66.7%"))
                    if !week { try preview.capture(f.view, "details-selected-" + name) }
                    try f.press("day-\(period.rawValue - 1)") {}
                    try check(f, [480, 670, 30, 120])
                    f.view.act(.wholePeriod)
                    try check(f, week ? [800, 1_210, 40, 250] : [1_050, 1_610, 40, 400])
                }
                f.view.act(.period(.today))
                f.view.update(try modelDisplay(incomplete: true), login: .init())
                try check(f, [480, 670, 30, 120, 42, 28])
                try preview.capture(f.view, "details-partial-" + name)
                f.view.act(.period(.last30Days))
                try check(f, [1_050, 1_610, 40, 400, 42, 28])
                try preview.capture(f.view, "details-month-partial-" + name)
                f.view.act(.period(.today))
                try f.press("row-2") {}
                try check(f, [100])
                #expect(f.view.expandedModel?.label == "未知模型")
                #expect(try details(f).subviews.first?.accessibilityLabel() == "未拆分 · 缺少明细")
                try preview.capture(f.view, "details-unknown-" + name)
                try f.press("row-2") {}
                #expect(f.view.expandedModel == nil && f.view.metrics.detailHeight == 0)
                #expect(f.view.frame.height <= height)
            }
        }
    }

    @Test func refreshReordersByKeyWithoutRedirectingKeyboardOrMouse() async throws {
        try await withAppKit {
            let f = PanelFixture()
            let initial = try modelDisplay()
            let next = try modelDisplay(bonus: 10, promote: true)
            f.open(initial)
            try f.select("row-0")
            try f.press("row-0") { f.view.update(next, login: .init()) }
            try check(f, [480, 670, 30, 130])
            #expect(f.view.expandedModel?.label == "Atlas")
            #expect(try f.focus === f.button("row-1"))
            f.view.update(initial, login: .init())
            try check(f, [480, 670, 30, 120])
            #expect(try f.focus === f.button("row-0"))
            f.focus?.performClick(nil)
            #expect(f.view.expandedModel == nil)
            f.view.focusNext(backwards: false, rowsOnly: true)
            f.focus?.performClick(nil)
            try check(f, [350, 20, 0, 30])
            try f.press("row-0", cancel: true) {}
            #expect(f.view.expandedModel?.label == "Luna")
            try f.press("row-0") {}
            let removed = try modelDisplay(remove: true)
            try f.press("row-0") { f.view.update(removed, login: .init()) }
            #expect(f.view.expandedModel == nil && f.view.metrics.detailHeight == 0)
            f.open(initial)
            try f.press("row-0") {}
            f.view.act(.period(.last7Days))
            try f.press("day-0") {}
            #expect(f.view.rows.isEmpty && f.view.expandedModel == nil)
            f.view.act(.wholePeriod)
            #expect(f.view.metrics.detailHeight == 0)
        }
    }

    @Test func exactComponentAndModelHoverRemainAvailable() async throws {
        try await withAppKit {
            let f = PanelFixture()
            f.open(try modelDisplay(bonus: 1_234_567))
            try f.press("row-0") {}
            let pane = try details(f)
            let cell = try #require(pane.subviews.last)
            f.showTransparent()
            defer { f.window.orderOut(nil) }
            for target in [cell, try f.button("row-0")] {
                target.updateTrackingAreas()
                let area = try #require(target.trackingAreas.first { $0.owner is AmountTracking || $0.owner is PanelButton })
                let owner = try #require(area.owner as? NSResponder)
                let point = target.convert(CGPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
                let event = try #require(NSEvent.enterExitEvent(
                    with: .mouseEntered, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: f.window.windowNumber, context: nil, eventNumber: 1, trackingNumber: 1, userData: nil))
                owner.mouseEntered(with: event)
                #expect(f.view.hints.source === target)
            }
            #expect(cell.accessibilityValue() as? String == "1,234,687 Token")
            #expect(try f.button("row-0").title.contains("1,235,867 Token"))
            f.view.update(try modelDisplay(), login: .init())
            #expect(f.view.hints.source == nil)
        }
    }
}

private actor ModelFeed {
    private var reads = 0
    func load() throws -> UsageStatistics {
        reads += 1
        return try #require(modelDisplay(bonus: reads == 1 ? 0 : 60, promote: reads > 1).statistics)
    }
}

struct ModelRefreshTests {
    @Test @MainActor func timerReplacesExpandedAmountsWithoutAddingTheOldResult() async throws {
        await appKitHost.value
        let source = ModelFeed()
        let cycle = RefreshCycle(read: { try await source.load() })
        defer { cycle.stop() }
        let panel = PanelFixture()
        var updates = 0
        cycle.onDisplay = { state in
            if updates == 0 && !state.refreshing {
                panel.open(state)
                panel.view.act(.amount(panel.view.rows[0].id))
            } else if updates > 0 {
                panel.view.update(state, login: .init())
            }
            if !state.refreshing { updates += 1 }
            if updates == 2 { cycle.stop() }
        }
        cycle.start(interval: 0.05)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while updates < 2 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(updates == 2)
        #expect(panel.view.expandedModel?.label == "Atlas")
        #expect(panel.view.rows.map(\.amount.tokens) == [4_000, 1_360, 100])
        try check(panel, [480, 670, 30, 180])
    }
}
