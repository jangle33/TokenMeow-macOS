import Foundation
import Testing
@testable import TokenMeow
@testable import TokenMeowCore

/// Hold a real RefreshCycle read open while manual, timer, wake and
/// settings events compete. No panel is opened or needed for delivery.
@MainActor
final class ReminderFeed {
    var requests = 0
    var pending: [CheckedContinuation<UsageStatistics, Error>] = []
    func read() async throws -> UsageStatistics {
        requests += 1
        return try await withCheckedThrowingContinuation { pending.append($0) }
    }
    func finish(_ stats: UsageStatistics) async throws {
        try await waitForReminder { !self.pending.isEmpty }
        try #require(pending.count == 1)
        pending.removeFirst().resume(returning: stats)
    }
    func fail() {
        pending.forEach { $0.resume(throwing: StatisticsError.invalidEvent) }
        pending.removeAll()
    }
}

@MainActor
struct ReminderRefreshTests {
    @Test func closedPanelTimerAndReentrantRefreshPublishExactlyOnce() async throws {
        let f = ReminderFixture()
        let feed = ReminderFeed()
        let cycle = RefreshCycle(reminder: f.reminder) { try await feed.read() }
        defer { cycle.stop(); feed.fail(); f.clean() }
        var state = UsageDisplay()
        var reentered = false
        cycle.onDisplay = { [weak cycle] display in
            state = display
            if display.refreshing && !reentered {
                reentered = true
                cycle?.refresh()
            }
        }
        try await f.enable()
        cycle.start(interval: 0.1)
        let old = reminderEvent("old", -30, 999)
        try await feed.finish(reminderReport(0, [old]))
        try await waitForReminder { state.today == "999" }
        #expect(state.cat == .resting && f.client.posts.isEmpty)
        try await waitForReminder { !feed.pending.isEmpty }
        #expect(feed.requests == 2)
        f.time.now = Examples.now.addingTimeInterval(60)
        try await feed.finish(reminderReport(60, [old, reminderEvent("one", 59, 1)]))
        try await waitForReminder { state.reminder.receipt == .submitted }
        #expect(state.cat == .goal && state.today == "1K" && f.client.posts.count == 1)
        cycle.refresh()
        f.time.now = Examples.now.addingTimeInterval(120)
        try await feed.finish(reminderReport(120, [old, reminderEvent("one", 59, 1), reminderEvent("two", 120, 1)]))
        try await waitForReminder { state.statistics?.today.total?.tokens == 1001 }
        #expect(f.client.posts.count == 1 && state.cat == .goal)
        cycle.configureReminder(.init(enabled: false, threshold: 1000))
        #expect(state.cat == .watching)
        cycle.configureReminder(.init(enabled: true, threshold: 1000))
        #expect(state.cat == .goal && f.client.posts.count == 1)
    }

    @Test func manualWakeAndMidnightDropStaleReadsWithoutLosingFreshCrossings() async throws {
        let f = ReminderFixture()
        let feed = ReminderFeed()
        let cycle = RefreshCycle(reminder: f.reminder) { try await feed.read() }
        defer { cycle.stop(); feed.fail(); f.clean() }
        var state = UsageDisplay()
        cycle.onDisplay = { state = $0 }
        try await f.enable()
        cycle.start()
        try await feed.finish(reminderReport(0, []))
        try await waitForReminder { !state.refreshing }
        cycle.refresh()
        cycle.refresh()
        cycle.calendarChanged()
        cycle.calendarChanged()
        f.time.now = Examples.now.addingTimeInterval(60)
        try await feed.finish(reminderReport(30, [reminderEvent("discard", 29, 3000)]))
        try await waitForReminder { feed.requests == 3 }
        #expect(state.refreshing && state.cat == .resting && f.client.posts.isEmpty)
        try await feed.finish(reminderReport(60, [reminderEvent("below", 59, 999)]))
        try await waitForReminder { !state.refreshing }
        #expect(state.today == "999" && f.client.posts.isEmpty)
        f.time.now = Examples.now.addingTimeInterval(3600)
        cycle.calendarChanged()
        try await feed.finish(reminderReport(3600, [reminderEvent("below", 59, 999), reminderEvent("live", 3599, 1)]))
        try await waitForReminder { state.reminder.receipt == .submitted }
        #expect(state.cat == .goal && f.client.posts.count == 1)
        cycle.refresh()
        let midnight = Examples.calendar.startOfDay(for: Examples.now.addingTimeInterval(86400))
        f.time.now = midnight
        cycle.calendarChanged()
        #expect(state.cat == .resting && state.statistics == nil && !state.reminder.reached)
        try await feed.finish(reminderReport(3601, [reminderEvent("old", 3601, 1001)]))
        let seconds = midnight.timeIntervalSince(Examples.now)
        try await feed.finish(reminderReport(seconds, [reminderEvent("midnight", seconds, 1000)]))
        try await waitForReminder { state.reminder.receipt == .submitted }
        #expect(f.client.posts == ["2026-12-30", "2026-12-31"] && state.cat == .goal)
        cycle.refresh()
        try await waitForReminder { !feed.pending.isEmpty }
        feed.fail()
        try await waitForReminder { state.failed }
        #expect(state.cat == .resting && state.reminder.uncertain)
        cycle.refresh()
        try await feed.finish(reminderReport(seconds, [reminderEvent("midnight", seconds, 1000)]))
        try await waitForReminder { !state.refreshing }
        #expect(state.cat == .goal && f.client.posts.count == 2)
    }
}
