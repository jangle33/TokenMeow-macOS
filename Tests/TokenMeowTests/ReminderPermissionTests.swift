import Foundation
import Testing
@testable import TokenMeow

@MainActor
struct ReminderPermissionTests {
    @Test func quickReenableSharesPendingSystemDecision() async throws {
        let center = BackgroundCenter()
        center.holdPrompt = true
        center.decision = .notDetermined
        let bridge = SystemReminderNotifications { center }
        let first = Task { await bridge.authorization(request: true) }
        defer { center.release() }
        try await waitForReminder { center.pending != nil }
        first.cancel()
        var joined = false
        let second = Task {
            joined = true
            return await bridge.authorization(request: true)
        }
        try await waitForReminder { joined }
        #expect(center.prompts == 1 && center.reads == 1)
        center.status = .authorized
        center.release()
        #expect(await second.value == .allowed)
        #expect(await first.value == .allowed)
        #expect(center.prompts == 1 && center.reads == 2 && center.posts.isEmpty)
    }

    @Test func retryChecksCurrentAuthorizationAndOnlyPromptsWhileUndecided() async throws {
        let f = ReminderFixture()
        let center = BackgroundCenter()
        center.failRequest = true
        f.useBridge(center)
        defer { f.clean() }
        try await f.enable()
        #expect(f.reminder.status.permissionAction == .retry)
        center.failRequest = false
        center.decision = .notDetermined
        f.reminder.requestAuthorization()
        try await waitForReminder { f.reminder.status.access == .unknown }
        #expect(f.reminder.status.requestIssue?.contains("未得到决定") == true)
        #expect(center.reads == 3 && center.prompts == 2)
        center.status = .authorized
        f.reminder.requestAuthorization()
        try await waitForReminder { f.reminder.status.access == .allowed }
        #expect(f.reminder.status.requestIssue == nil)
        #expect(center.reads == 4 && center.prompts == 2)
    }

    @Test func latePermissionLookupCannotUndoGrantOrReplayLocalReceipt() async throws {
        let f = ReminderFixture()
        let center = BackgroundCenter()
        defer { center.release(); f.clean() }
        let defaults = try #require(UserDefaults(suiteName: f.suite))
        defaults.set(["enabled": true, "threshold": "1000"], forKey: "dailyReminder")
        f.useBridge(center)
        f.reminder.checkAuthorization()
        try await waitForReminder { f.reminder.status.access == .unknown }
        try f.observe(reminderReport(0, []))
        center.holdNext = true
        try f.observe(reminderReport(1, [reminderEvent("first", 1, 1000)]))
        try await waitForReminder { center.pending != nil }
        f.reminder.requestAuthorization()
        try await waitForReminder { f.reminder.status.access == .allowed }
        #expect(f.reminder.status.receipt == .local && center.prompts == 1)
        var delivered = false
        f.reminder.onChange = { delivered = true }
        center.release()
        try await waitForReminder { delivered }
        #expect(f.reminder.status.access == .allowed && center.posts.isEmpty)
        try f.observe(reminderReport(2, []))
        try f.observe(reminderReport(3, [reminderEvent("second", 3, 1000)]))
        #expect(f.reminder.status.access == .allowed && f.reminder.status.receipt == .local)
        #expect(center.posts.isEmpty)
    }

    @Test func optInChecksEvenWithExistingReceiptAndNeverReplaysIt() async throws {
        let f = ReminderFixture()
        let center = BackgroundCenter()
        center.holdNext = true
        let defaults = try #require(UserDefaults(suiteName: f.suite))
        defaults.set(["2026-12-30": "local"], forKey: "dailyReminder.receipts")
        f.useBridge(center)
        defer { center.release(); f.clean() }
        try f.observe(reminderReport(0, [reminderEvent("old", -1, 1000)]))
        f.reminder.configure(.init(enabled: true, threshold: 1000))
        try await waitForReminder { center.pending != nil }
        f.reminder.configure(.init(enabled: false, threshold: 1000))
        try await f.enable()
        center.release()
        f.reminder.checkAuthorization()
        try await waitForReminder { f.reminder.status.access == .allowed }
        #expect(f.reminder.status.reached && f.reminder.status.receipt == .local)
        #expect(center.prompts == 1 && center.posts.isEmpty)
    }
}
