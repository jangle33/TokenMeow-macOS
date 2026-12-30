import Foundation
import Testing
@testable import TokenMeow

struct ReminderThresholdTests {
    @Test func decimalShiftAlwaysRoundTripsEveryUnit() throws {
        #expect(try ReminderUnit.hundredMillion.tokens("1.5") == 150_000_000)
        #expect(try ReminderUnit.million.tokens(" 02.5000000 ") == 2_500_000)
        #expect(try ReminderUnit.tenThousand.tokens("0.000100") == 1)
        #expect(try ReminderUnit.hundredMillion.tokens("92233720368.54775807") == Int64.max)
        #expect(try ReminderUnit.hundredMillion.tokens("90071992.54740993") == 9_007_199_254_740_993)
        for unit in ReminderUnit.allCases {
            for n: Int64 in [1, 10, 10000, 12345, 1_000_001, 2_500_000, 150_000_000, .max - 1, .max] {
                #expect(try unit.tokens(unit.text(for: n)) == n)
            }
        }
    }

    @Test func invalidOverflowAndFractionalTokenCannotRoundIntoRange() {
        for unit in ReminderUnit.allCases {
            for input in ["", " ", "0", "0.0", "-1", "+1", "1.", ".5", "1.2.3", "2,500", "2 3",
                          "1e2", "NaN", "１２", "0.000000001", "2.000000001", "1\n0", String(repeating: "9", count: 500)] {
                #expect((try? unit.tokens(input)) == nil)
            }
        }
        #expect((try? ReminderUnit.token.tokens("1.5")) == nil)
        #expect((try? ReminderUnit.million.tokens("2.0000001")) == nil)
        #expect((try? ReminderUnit.tenThousand.tokens("922337203685477.5808")) == nil)
        #expect((try? ReminderUnit.hundredMillion.tokens("92233720368.54775808")) == nil)
    }

    @MainActor @Test func legacyMigrationAndUnitOnlySavePreserveReceiptAndNextDay() async throws {
        let f = ReminderFixture()
        defer { f.clean() }
        let store = try #require(UserDefaults(suiteName: f.suite))
        store.set(["enabled": true, "threshold": String(Int64.max)], forKey: "dailyReminder")
        store.set(["2026-12-30": "submitted"], forKey: "dailyReminder.receipts")
        #expect(f.reminder.status.settings == .init(enabled: true, threshold: .max, unit: .token))
        f.reminder.configure(.init(enabled: true, threshold: .max, unit: .hundredMillion))
        f.restart()
        #expect(f.reminder.status.settings == .init(enabled: true, threshold: .max, unit: .hundredMillion))
        try f.observe(reminderReport(0, []))
        try f.observe(reminderReport(1, [reminderEvent("a", 1, .max)]))
        #expect(f.reminder.status.receipt == .submitted && f.client.checks.isEmpty && f.client.posts.isEmpty)
        try f.observe(reminderReport(86400, []))
        try f.observe(reminderReport(86401, [reminderEvent("b", 86401, Int64.max - 1)]))
        #expect(!f.reminder.status.reached)
        try f.observe(reminderReport(86402, [reminderEvent("b", 86401, Int64.max - 1), reminderEvent("c", 86402, 1)]))
        try await waitForReminder { f.reminder.status.receipt == .submitted }
        #expect(f.client.checks == [false] && f.client.posts == ["2026-12-31"])
    }

    @MainActor @Test func equivalentUnitEditKeepsInFlightClaim() async throws {
        let f = ReminderFixture()
        defer { f.clean() }
        try await f.enable(2_500_000)
        try f.observe(reminderReport(0, []))
        f.client.hold = true
        try f.observe(reminderReport(1, [reminderEvent("a", 1, 2_500_000)]))
        try await waitForReminder { f.client.pending != nil }
        f.reminder.configure(.init(enabled: true, threshold: 2_500_000, unit: .million))
        try await f.client.finishHeldCallback()
        try await waitForReminder { f.reminder.status.receipt == .submitted }
        f.restart()
        #expect(f.reminder.status.settings == .init(enabled: true, threshold: 2_500_000, unit: .million))
        #expect(f.client.posts.count == 1 && f.client.checks == [true, false])
    }
}
