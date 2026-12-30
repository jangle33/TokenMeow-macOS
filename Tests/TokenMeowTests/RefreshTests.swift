import Foundation
import Testing
@testable import TokenMeow
@testable import TokenMeowCore

private actor Feed {
    var reads = 0
    func load() async throws -> UsageStatistics {
        reads += 1
        let index = reads
        if index == 1 {
            // A previous local day must disappear as soon as the clock changes.
            let previous = Calendar.current.date(byAdding: .day, value: -1, to: .now)!
            return try Snapshot(events: [], coverage: [:]).statistics(asOf: previous)
        }
        if index == 4 { throw StatisticsError.invalidCalendarRange }
        return try Examples.report()
    }
}

struct RefreshTests {
    @Test @MainActor func clockChangeDuringReadAndFailedRetry() async throws {
        let source = Feed()
        let cycle = RefreshCycle(read: { try await source.load() })
        defer { cycle.stop() }
        var state = UsageDisplay()
        var finished = 0
        cycle.onDisplay = {
            state = $0
            if !$0.refreshing { finished += 1 }
        }
        func waitForRefresh() async throws {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(3))
            while state.refreshing && clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            try #require(!state.refreshing)
        }

        cycle.start()
        try await waitForRefresh()
        #expect(state.statistics != nil)
        cycle.refresh()
        cycle.refresh()
        cycle.calendarChanged()
        cycle.calendarChanged()
        #expect(state.refreshing && state.statistics == nil)
        try await waitForRefresh()
        #expect(await source.reads == 3)
        #expect(finished == 2)
        #expect(state.today == "128.4K")
        let stamp = state.updated
        cycle.refresh()
        try await waitForRefresh()
        #expect(state.failed && state.updated == stamp)
        #expect(state.today == "128.4K")
        cycle.refresh()
        try await waitForRefresh()
        #expect(!state.failed)
        #expect(await source.reads == 5)
    }
}

private actor PeriodicFeed {
    private var reads = 0
    func load() throws -> UsageStatistics {
        reads += 1
        let display = try Examples.trend(bonus: reads == 1 ? 0 : 1_600)
        return try #require(display.statistics)
    }
}

extension RefreshTests {
    @Test @MainActor func timerPublishesBetweenDayPressAndRelease() async throws {
        await appKitHost.value
        let source = PeriodicFeed()
        let cycle = RefreshCycle(read: { try await source.load() })
        defer { cycle.stop() }
        let f = PanelFixture()
        var finished = 0
        var pressed: PanelButton?
        cycle.onDisplay = { display in
            if display.refreshing {
                f.view.update(display, login: .init())
                return
            }
            finished += 1
            if finished == 1 {
                f.open(display)
                f.view.act(.period(.last7Days))
                pressed = f.view.controls.first { $0.identifier?.rawValue == "day-6" }
                if let pressed { #expect(f.view.beginTracking(pressed)) }
            } else {
                f.view.update(display, login: .init())
                cycle.stop()
            }
        }
        cycle.start(interval: 0.05)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while finished < 2 && clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(finished == 2)
        #expect(f.view.display.today == "128.4K" && f.view.selection == nil)
        f.view.endTracking(try #require(pressed), activated: true)
        #expect(f.view.display.today == "130K")
        #expect(f.view.selection?.total?.tokens == 130_000)
        #expect(f.view.rows.first?.share == UsageShare(numerator: 59_000, denominator: 130_000))
        #expect(f.view.selectedDay?.tick == "1/5")
    }
}
