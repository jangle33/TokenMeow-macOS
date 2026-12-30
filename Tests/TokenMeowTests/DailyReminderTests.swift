import Foundation
import Testing
@testable import TokenMeow
@testable import TokenMeowCore

@MainActor
final class FakeNotifications: ReminderNotifications {
    var access: ReminderAccess = .allowed
    var fail = false
    var hold = false
    var pending: CheckedContinuation<Void, Never>?
    var checks = [Bool]()
    var responses = 0
    var posts = [String]()

    func authorization(request: Bool) async -> ReminderAccess {
        checks.append(request)
        if hold {
            hold = false
            await withCheckedContinuation { pending = $0 }
        }
        responses += 1
        return access
    }

    func resume() {
        pending?.resume()
        pending = nil
    }

    func finishHeldCallback() async throws {
        let before = responses
        resume()
        try await waitForReminder { self.responses == before + 1 }
        await Task.yield()
    }

    func post(day: String) async throws {
        posts.append(day)
        if fail { throw CocoaError(.fileWriteUnknown) }
    }
}

@MainActor
func waitForReminder(_ check: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    // Immediate fake answers are already queued on the main actor. Let them
    // publish before waiting for a timer or a detached reader.
    if !check() { await Task.yield() }
    while !check() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    try #require(check())
}

func reminderEvent(_ id: String, _ second: Double, _ tokens: Int64, _ source: Source = .codex,
                   issues: Set<TokenMeowCore.Issue> = []) -> UsageEvent {
    UsageEvent(id: id, time: Examples.now.addingTimeInterval(second), tool: source, agent: Agent(.unknown),
               model: "Atlas", tokens: tokens, issues: issues, compressed: false, stream: nil)
}

func reminderReport(_ time: Double, _ events: [UsageEvent], codex: Availability = .available,
                    claude: Availability = .notDetected, calendar: Calendar = Examples.calendar) throws -> UsageStatistics {
    try Snapshot(events: events, coverage: [.codex: Coverage(availability: codex),
                                           .claudeCode: Coverage(availability: claude)])
        .statistics(asOf: Examples.now.addingTimeInterval(time), calendar: calendar)
}

@MainActor
final class ReminderFixture {
    let suite = FileManager.default.temporaryDirectory.appendingPathComponent("DailyReminder-" + UUID().uuidString).path
    let client = FakeNotifications()
    var time = DailyReminder.Clock(now: Examples.now, calendar: Examples.calendar)
    private var history = CatActivity()
    lazy var reminder = makeReminder()

    func makeReminder() -> DailyReminder {
        DailyReminder(defaults: UserDefaults(suiteName: suite)!, notifications: client, clock: { [unowned self] in time })
    }

    func restart() {
        reminder.stop()
        history = CatActivity()
        reminder = makeReminder()
    }

    func clean() {
        reminder.stop()
        client.resume()
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    func enable(_ threshold: Int64 = 1000) async throws {
        reminder.configure(.init(enabled: true, threshold: threshold))
        try await waitForReminder { self.reminder.status.access != .checking }
    }

    @discardableResult
    func observe(_ stats: UsageStatistics) -> UsageDisplay {
        time = .init(now: stats.today.asOf, calendar: stats.today.calendar)
        reminder.observe(stats, history: history)
        history.update(stats)
        return UsageDisplay(statistics: stats, updated: time.now, cat: reminder.status.reached ? .goal : history.pose,
                            reminder: reminder.status)
    }
}

@MainActor
struct DailyReminderTests {
    @Test func disabledPositiveIntegerValidationAndPersistedThreshold() async throws {
        let f = ReminderFixture()
        defer { f.clean() }
        #expect(!f.reminder.status.settings.enabled)
        f.reminder.checkAuthorization()
        f.reminder.configure(.init(enabled: true, threshold: -1))
        f.reminder.configure(.init(enabled: true, threshold: 0))
        for text in ["", " ", "0", "000", "-1", "+1", "4.0", "1,000", "10 20", "1\n2", "1e3", "1K", "１２", "1x",
                     "9223372036854775808", String(repeating: "9", count: 2000)] {
            #expect(ReminderSettings.parse(text) == nil)
        }
        #expect(ReminderSettings.parse(" \n001000\t") == 1_000)
        #expect(ReminderSettings.parse("9223372036854775807") == Int64.max)
        #expect(f.client.checks.isEmpty && f.client.posts.isEmpty)
        try await f.enable(.max)
        f.restart()
        #expect(f.reminder.status.settings == .init(enabled: true, threshold: .max))
        f.reminder.checkAuthorization()
        try await waitForReminder { f.client.checks.count == 2 }
        #expect(f.client.checks == [true, false])
        let first = reminderEvent("old", 0, Int64.max - 1)
        let before = try f.observe(reminderReport(0, [first]))
        let after = try f.observe(reminderReport(1, [first, reminderEvent("new", 1, 1)]))
        #expect(before.today == after.today && before.cat == .resting && after.cat == .goal)
        try await waitForReminder { f.client.posts.count == 1 }
    }

    @Test func exactCrossingReceiptSurvivesSwitchRestartThresholdChangesAndRollback() async throws {
        let f = ReminderFixture()
        defer { f.clean() }
        let a = reminderEvent("a", -1, 999)
        let b = reminderEvent("b", 1, 1)
        let c = reminderEvent("c", 2, 1)
        try await f.enable()
        let before = try f.observe(reminderReport(0, [a]))
        #expect(before.cat == .resting && f.client.posts.isEmpty)
        let hit = try f.observe(reminderReport(1, [a, b]))
        #expect(hit.cat == .goal && hit.statusHint.contains("1,000 Token"))
        try await waitForReminder { f.reminder.status.receipt == .submitted }
        let over = try f.observe(reminderReport(2, [a, b, c]))
        #expect(over.cat == .goal && f.client.posts == ["2026-12-30"])
        try f.observe(reminderReport(2, [a, b, c]))
        f.reminder.configure(.init(enabled: false, threshold: 1000))
        #expect(!f.reminder.status.reached)
        try await f.enable(2000)
        #expect(!f.reminder.status.reached)
        try await f.enable(900)
        #expect(f.reminder.status.reached)
        f.restart()
        try f.observe(reminderReport(3, [a, b, c]))
        #expect(f.reminder.status.reached && f.reminder.status.receipt == .submitted)
        try f.observe(reminderReport(4, []))
        #expect(!f.reminder.status.reached && f.reminder.status.receipt == .submitted)
        try f.observe(reminderReport(5, [reminderEvent("re-cross", 5, 1200)]))
        let next = try f.observe(reminderReport(86400, []))
        #expect(next.cat == .resting && next.reminder.receipt == nil)
        try f.observe(reminderReport(86401, [reminderEvent("next", 86401, 900)]))
        try await waitForReminder { f.client.posts.count == 2 }
        try f.observe(reminderReport(6, []))
        try f.observe(reminderReport(7, [reminderEvent("back", 7, 900)]))
        #expect(f.reminder.status.receipt == .submitted)
        #expect(f.client.posts == ["2026-12-30", "2026-12-31"])
    }

    @Test func retrospectiveAmountsRaiseOnlyTheSignAndNeverAuthorizeImplicitly() async throws {
        let f = ReminderFixture()
        defer { f.clean() }
        let old = reminderEvent("history", -86_400, 1000)
        try f.observe(reminderReport(0, [old]))
        let off = try f.observe(reminderReport(1, [reminderEvent("disabled", 1, 1200), old]))
        #expect(off.cat == .watching && f.client.checks.isEmpty)
        try await f.enable()
        #expect(f.reminder.status.reached && f.reminder.status.receipt == nil)
        try f.observe(reminderReport(2, [old]))
        try f.observe(reminderReport(3, [reminderEvent("history", 3, 1000)]))
        #expect(f.reminder.status.reached && f.reminder.status.receipt == nil)
        try f.observe(reminderReport(4, []))
        try f.observe(reminderReport(5, [reminderEvent("late", 2, 1000), reminderEvent("tiny", 5, 1)]))
        #expect(f.reminder.status.reached && f.reminder.status.receipt == nil)
        try f.observe(reminderReport(5.1, []))
        try f.observe(reminderReport(5.2, [reminderEvent("more-history", 2, 999), reminderEvent("live-1", 5.2, 1)]))
        #expect(f.reminder.status.reached && f.reminder.status.receipt == nil)
        f.restart()
        let replay = try f.observe(reminderReport(6, [reminderEvent("cold", 6, 1000)]))
        #expect(replay.cat == .goal && f.client.posts.isEmpty)
        #expect(f.client.checks == [true])
        try await f.enable(1001)
        try f.observe(reminderReport(7, [reminderEvent("cold", 6, 1000), reminderEvent("live", 7, 1)]))
        try await waitForReminder { f.client.posts.count == 1 }
    }

    @Test func cachedProvisionalUnavailableAndMixedSourcesDoNotInventCrossings() async throws {
        let f = ReminderFixture()
        defer { f.clean() }
        try await f.enable()
        try f.observe(reminderReport(0, [], codex: .noObservations, claude: .available))
        let cached = reminderEvent("cache", 1, 2000)
        let provisional = reminderEvent("draft", 2, 3000, .claudeCode, issues: [.missingFinal, .staleHistory])
        let offline = try f.observe(reminderReport(1, [cached], codex: .cachedOnly, claude: .inaccessible))
        #expect(offline.cat == .resting && offline.reminder.uncertain && offline.today == "2K")
        let partial = try f.observe(reminderReport(2, [cached, provisional], codex: .cachedOnly, claude: .partial))
        #expect(!partial.reminder.reached && partial.reminder.uncertain)
        try f.observe(reminderReport(3, [cached], codex: .available, claude: .available))
        #expect(f.reminder.status.reached && f.reminder.status.receipt == nil)
        try f.observe(reminderReport(4, [], codex: .inaccessible, claude: .noObservations))
        let good = reminderEvent("claude", 5, 1000, .claudeCode)
        let mixed = try f.observe(reminderReport(5, [cached, good], codex: .cachedOnly, claude: .partial))
        #expect(mixed.today == "3K" && mixed.cat == .goal)
        try await waitForReminder { f.client.posts.count == 1 }
    }

    @Test func denialAndSubmissionFailureStayLocalWithoutRetry() async throws {
        for permission in [ReminderAccess.denied, .unknown, .unavailable, .allowed] {
            let f = ReminderFixture()
            defer { f.clean() }
            f.client.access = permission
            f.client.fail = true
            try await f.enable()
            try f.observe(reminderReport(0, []))
            let over = reminderEvent("live", 1, 1001)
            try f.observe(reminderReport(1, [over]))
            try await waitForReminder { f.client.checks.count == 2 }
            let expected = permission == .allowed ? 1 : 0
            #expect(f.client.posts.count == expected && f.reminder.status.reached)
            #expect(f.reminder.status.receipt == (expected == 0 ? .local : .failed))
            #expect(f.reminder.status.message.contains("应用内"))
            f.client.access = .allowed
            f.client.fail = false
            f.restart()
            try f.observe(reminderReport(2, []))
            try f.observe(reminderReport(3, [reminderEvent("new", 3, 1000)]))
            #expect(f.reminder.status.receipt == (expected == 0 ? .local : .failed))
            #expect(f.client.posts.count == expected)
        }
    }

    @Test func latePermissionOrStaleDeliveryCannotNotifyAfterDisableCorrectionOrMidnight() async throws {
        for scenario in ["prompt", "disable", "midnight", "correction", "zone", "higher"] {
            let f = ReminderFixture()
            defer { f.clean() }
            try f.observe(reminderReport(0, []))
            if scenario == "prompt" {
                f.client.hold = true
                f.reminder.configure(.init(enabled: true, threshold: 1000))
            } else {
                try await f.enable()
                f.client.hold = true
            }
            try f.observe(reminderReport(1, [reminderEvent("a", 1, 1000)]))
            try await waitForReminder { f.client.pending != nil }
            #expect(f.reminder.status.receipt == .local)
            switch scenario {
            case "disable": f.reminder.configure(.init(enabled: false))
            case "midnight": f.time.now = Examples.now.addingTimeInterval(86400)
            case "correction": try f.observe(reminderReport(2, []))
            case "zone": f.time.calendar.timeZone = TimeZone(identifier: "Asia/Singapore")!
            case "higher": f.reminder.configure(.init(enabled: true, threshold: 2000))
            default: break
            }
            try await f.client.finishHeldCallback()
            #expect(f.client.posts.isEmpty)
        }
    }

    @Test func activationDuringReadRejectsEarlierWorkAndArmsTheNextIncrement() async throws {
        let f = ReminderFixture()
        defer { f.clean() }
        try f.observe(reminderReport(0, []))
        f.time.now = Examples.now.addingTimeInterval(30)
        try await f.enable()
        f.reminder.observe(try reminderReport(10, []), history: CatActivity())
        let old = reminderEvent("old", 25, 1000)
        try f.observe(reminderReport(40, [old]))
        #expect(f.reminder.status.reached && f.reminder.status.receipt == nil)
        try await f.enable(1100)
        try f.observe(reminderReport(50, [old, reminderEvent("live", 45, 100)]))
        try await waitForReminder { f.reminder.status.receipt == .submitted }
        #expect(f.client.posts.count == 1)
    }

    @Test func civilDayKeySurvivesZoneChangesAndRestarts() async throws {
        let f = ReminderFixture()
        defer { f.clean() }
        try await f.enable()
        try f.observe(reminderReport(0, []))
        try f.observe(reminderReport(1, [reminderEvent("a", 1, 1000)]))
        try await waitForReminder { f.client.posts.count == 1 }
        var cal = Examples.calendar
        cal.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        try f.observe(reminderReport(2, [], calendar: cal))
        try f.observe(reminderReport(3, [reminderEvent("b", 3, 2000)], calendar: cal))
        #expect(f.reminder.status.receipt == .submitted)
        cal.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        try f.observe(reminderReport(4, [reminderEvent("zone", 4, 1000)], calendar: cal))
        #expect(f.reminder.status.receipt == nil && f.reminder.status.reached)
        #expect(f.client.posts.count == 1)
    }
}
