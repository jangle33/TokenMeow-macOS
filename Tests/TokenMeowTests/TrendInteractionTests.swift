import AppKit
import Testing
@testable import TokenMeow
@testable import TokenMeowCore

extension PanelFixture {
    func showTransparent() {
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.center()
        window.orderFrontRegardless()
    }

    func hover(_ index: Int, exit: Bool = false, column: String = "day") throws {
        let target = try button("\(column)-\(index)")
        target.updateTrackingAreas()
        let area = try #require(target.trackingAreas.first { $0.owner is PanelButton })
        let owner = try #require(area.owner as? PanelButton)
        let point = target.convert(CGPoint(x: target.bounds.midX, y: 2), to: nil)
        let event = try #require(NSEvent.enterExitEvent(
            with: exit ? .mouseExited : .mouseEntered, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, trackingNumber: 1, userData: nil))
        if exit { owner.mouseExited(with: event) } else { owner.mouseEntered(with: event) }
    }
}

@MainActor
struct TrendInteractionTests {
    @Test func everyColumnIsClickableAcrossItsFullHeightAndWidth() async throws {
        try await withAppKit {
            let state = try Examples.trend()
            for size in [CGSize(width: 368, height: 604), CGSize(width: 294, height: 420)] {
                let f = PanelFixture(limit: size)
                f.open(state)
                #expect(!f.view.controls.contains { $0.command.isDay })
                for period in [UsagePeriod.last7Days, .last30Days] {
                    let report = try #require(state.statistics?[period])
                    f.view.act(.period(period))
                    #expect(f.view.selection == nil && f.view.rows == report.byModel)
                    let days = f.view.controls.filter { $0.command.isDay }
                    try #require(days.count == period.rawValue)
                    #expect(days.first?.frame.minX == f.view.metrics.inset)
                    #expect(days.last?.frame.maxX == size.width - f.view.metrics.inset)
                    #expect(f.view.scroll.frame.height >= 2 * f.view.metrics.row)
                    for (i, day) in report.daily.enumerated() {
                        let b = try f.button("day-\(i)")
                        if i > 0 { #expect(days[i - 1].frame.maxX == b.frame.minX) }
                        #expect(b.frame.width >= 8 && b.frame.height >= 48)
                        #expect(b.accessibilityLabel() == day.hint(in: report.calendar))
                        for x in [b.bounds.minX + 0.5, b.bounds.midX, b.bounds.maxX - 0.5] {
                            for y in [b.bounds.minY + 0.5, b.bounds.midY, b.bounds.maxY - 0.5] {
                                let point = b.convert(CGPoint(x: x, y: y), to: f.view.superview)
                                #expect(f.view.hitTest(point) === b)
                            }
                        }
                        try f.press("day-\(i)") {}
                        #expect(f.view.selection == day && f.view.rows == day.byModel)
                        #expect(f.view.selectionHint.accessibilityLabel() == day.hint(in: report.calendar))
                        #expect(f.view.totalHint.accessibilityValue() as? String == report.total.map { TokenText.exact($0.tokens) })
                        #expect(f.view.display.today == "128.4K")
                        if let total = day.total {
                            #expect(f.view.rows.map(\.amount.tokens).reduce(0, +) == total.tokens)
                            #expect(f.view.rows.allSatisfy { $0.share.denominator == total.tokens })
                            #expect(try f.button("row-0").title.contains("占当日"))
                        } else {
                            #expect(f.view.rows.isEmpty && !f.view.controls.contains { $0.command.isListItem })
                            #expect(f.view.scroll.documentView?.subviews.first?.accessibilityLabel()?.contains("这一天没有") == true)
                        }
                    }
                    try f.press("day-\(period.rawValue - 1)") {}
                    #expect(f.view.selectedDay == nil && f.view.rows == report.byModel)
                    #expect(f.view.selectionHint.superview == nil)
                }
            }
        }
    }

    @Test func realHoverUsesExactAmountAndNeverChangesSelection() async throws {
        try await withAppKit {
            let f = PanelFixture()
            let state = try Examples.trend()
            f.open(state)
            f.showTransparent()
            defer { f.window.orderOut(nil) }
            for period in [UsagePeriod.last7Days, .last30Days] {
                let report = try #require(state.statistics?[period])
                f.view.act(.period(period))
                try f.button("day-\(period.rawValue - 2)").performClick(nil)
                let selected = try #require(f.view.selection)
                #expect(selected.total?.tokens == 184_700)
                #expect(selected.byModel.map { TokenText.percent($0.share) } == ["60%", "40%"])
                for (i, day) in report.daily.enumerated() {
                    try f.hover(i)
                    let target = try f.button("day-\(i)")
                    let popup = try #require(f.view.hints.popup)
                    #expect(f.view.hints.source === target)
                    #expect(popup.isVisible && popup.ignoresMouseEvents && !popup.isKeyWindow)
                    #expect(popup.contentView?.accessibilityLabel() == day.hint(in: report.calendar))
                    #expect(!popup.frame.intersects(f.window.convertToScreen(target.convert(target.bounds, to: nil))))
                    if i > 0 { try f.hover(i - 1, exit: true) }
                    #expect(f.view.hints.source === target && f.view.selection == selected)
                    #expect(f.view.rows == selected.byModel)
                }
                try f.hover(period.rawValue - 1, exit: true)
                #expect(f.view.hints.popup?.isVisible == false && f.view.selection == selected)
                try f.hover(period.rawValue - 4)
                try f.button("day-\(period.rawValue - 4)").performClick(nil)
                #expect(f.view.selection != nil && f.view.rows.isEmpty)
                try f.button("whole-period").performClick(nil)
                #expect(f.view.rows == report.byModel && f.view.selection == nil)
            }
        }
    }

    @Test func pendingClickUsesDateAndLatestAmountsEvenAtMidnight() async throws {
        try await withAppKit {
            let f = PanelFixture()
            let state = try Examples.trend()
            let changed = try Examples.trend(bonus: 1_600)
            let tomorrow = try Examples.trend(shift: 1, bonus: 1_600)
            for period in [UsagePeriod.last7Days, .last30Days] {
                f.open(state)
                f.view.act(.period(period))
                let index = period.rawValue - 1
                let before = f.rebuilds
                try f.select("day-\(index)")
                try f.press("day-\(index)") {
                    f.view.update(.init(statistics: state.statistics, refreshing: true), login: .init())
                    f.view.update(changed, login: .init())
                    #expect(f.rebuilds == before)
                }
                #expect(f.rebuilds == before + 1 && f.view.selection?.total?.tokens == 130_000)
                #expect(f.view.rows.first?.amount.tokens == 59_000)
                let key = try #require(f.view.selectedDay)
                f.view.update(.init(refreshing: true), login: .init())
                #expect(f.view.rows.isEmpty && f.view.selection == nil && f.view.totalHint.superview == nil)
                f.view.update(tomorrow, login: .init())
                #expect(f.view.selectedDay == key && f.view.selection?.total?.tokens == 130_000)
                try f.press("day-\(index - 1)", cancel: true) { f.view.update(state, login: .init()) }
                #expect(f.view.selectedDay == key && f.view.selection?.total?.tokens == 128_400)
                try f.press("day-1") {
                    f.view.update(.init(refreshing: true), login: .init())
                    f.view.update(tomorrow, login: .init())
                }
                #expect(f.view.selection == tomorrow.statistics?[period].daily.first)
                f.view.update(try Examples.trend(shift: 2), login: .init())
                #expect(f.view.selectedDay == nil && f.view.rows == f.view.display.statistics?[period].byModel)
                f.view.update(state, login: .init())
                try f.press("day-0") { f.view.update(tomorrow, login: .init()) }
                #expect(f.view.selectedDay == nil && f.view.rows == tomorrow.statistics?[period].byModel)
            }
        }
    }

    @Test func emptyDaysAndPeriodChangesNeverReuseOldRows() async throws {
        try await withAppKit {
            let f = PanelFixture()
            f.open(try Examples.trend())
            f.view.act(.period(.last7Days))
            try f.press("day-6") {}
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            f.view.update(try Examples.trend(calendar: calendar), login: .init())
            #expect(f.view.selectedDay?.tick == "1/5")
            // The same instant is still Jan 4 in California. Jan 5 has left
            // the window, but Jan 4 can be retained when returning to Shanghai.
            calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
            f.view.update(try Examples.trend(calendar: calendar), login: .init())
            #expect(f.view.selectedDay == nil)
            try f.press("day-6") {}
            #expect(f.view.selectedDay?.tick == "1/4" && f.view.selection?.total?.tokens == 128_400)
            f.view.update(try Examples.trend(), login: .init())
            #expect(f.view.selectedDay?.tick == "1/4" && f.view.selection?.total?.tokens == 184_700)
            f.view.act(.period(.last30Days))
            #expect(f.view.selection == nil && f.view.rows == f.view.display.statistics?.last30Days.byModel)
            try f.press("day-29") {}
            let empty = try Snapshot(events: [], coverage: [:]).statistics(asOf: Examples.trendCutoff, calendar: Examples.calendar)
            f.view.update(.init(statistics: empty), login: .init())
            #expect(f.view.selection != nil && f.view.rows.isEmpty)
            #expect(f.view.totalHint.superview == nil && f.view.display.today == "—")
            for period in [UsagePeriod.last30Days, .last7Days] {
                f.view.act(.period(period))
                for i in 0..<period.rawValue {
                    let b = try f.button("day-\(i)")
                    #expect(b.isEnabled && b.title.hasPrefix("无记录") && !b.title.contains("0 Token"))
                }
                try f.press("day-0") {}
                #expect(f.view.rows.isEmpty && f.view.selection?.total == nil)
            }
            f.view.act(.period(.today))
            #expect(f.view.selectedDay == nil && !f.view.controls.contains { $0.command.isDay })
        }
    }

    @Test func keyboardReachesEveryDateAndTabLeavesChart() async throws {
        try await withAppKit {
            let f = PanelFixture()
            f.open(try Examples.trend())
            f.view.act(.period(.last30Days))
            try f.select("period-30")
            #expect(!f.view.moveInChart(backwards: false))
            f.view.focusNext(backwards: false, rowsOnly: false)
            for index in 0..<30 {
                #expect(try f.focus === f.button("day-\(index)"))
                #expect(f.view.moveInChart(backwards: false))
            }
            #expect(f.view.moveInChart(backwards: true))
            f.focus?.performClick(nil)
            #expect(f.view.selectedDay?.tick == "1/5")
            #expect(try f.focus === f.button("day-29"))
            f.view.focusNext(backwards: false, rowsOnly: false)
            #expect(try f.focus === f.button("whole-period"))
            f.focus?.performClick(nil)
            #expect(f.view.selection == nil)
            f.view.focusNext(backwards: false, rowsOnly: false)
            #expect(try f.focus === f.button("row-0"))
        }
    }
}
