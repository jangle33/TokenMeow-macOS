import Foundation
import Testing
import UserNotifications
@testable import TokenMeow

// Substitute only the OS API. All three callbacks run through the production
// adapter on a serial queue, just like the notification service's call-outs.
@MainActor
final class BackgroundCenter: ReminderCenter {
    struct Settings: ReminderNotificationSettings {
        let authorizationStatus: UNAuthorizationStatus
    }

    weak var delegate: (any UNUserNotificationCenterDelegate)?
    var status = UNAuthorizationStatus.notDetermined
    var decision = UNAuthorizationStatus.authorized
    var failRequest = false
    var failPost = false
    var reads = 0
    var prompts = 0
    var posts = [String]()
    var holdNext = false
    var holdPrompt = false
    var holdPost = false
    var pending: (@Sendable () -> Void)?
    private let queue = DispatchQueue(label: "test.reminder.call-out")

    private func deliver(_ body: @escaping @Sendable () -> Void) {
        if holdNext {
            holdNext = false
            pending = body
        } else {
            queue.async {
                #expect(!Thread.isMainThread)
                body()
            }
        }
    }

    func drain() async {
        await withCheckedContinuation { done in queue.async { done.resume() } }
        await Task.yield()
    }

    func release() {
        guard let pending else { return }
        self.pending = nil
        deliver(pending)
    }

    func getNotificationSettings(completionHandler: @escaping @Sendable (Settings) -> Void) {
        reads += 1
        deliver { [status] in completionHandler(Settings(authorizationStatus: status)) }
    }

    func requestAuthorization(options: UNAuthorizationOptions,
                              completionHandler: @escaping @Sendable (Bool, Error?) -> Void) {
        #expect(options == [.alert])
        prompts += 1
        if holdPrompt { holdNext = true; holdPrompt = false }
        if !failRequest { status = decision }
        deliver { [status, failRequest] in
            completionHandler(status == .authorized, failRequest ? CocoaError(.fileReadUnknown) : nil)
        }
    }

    func add(_ request: UNNotificationRequest, withCompletionHandler completionHandler: (@Sendable (Error?) -> Void)?) {
        posts.append(request.identifier)
        if holdPost { holdNext = true; holdPost = false }
        deliver { [failPost] in completionHandler?(failPost ? CocoaError(.fileWriteUnknown) : nil) }
    }
}

@MainActor
extension ReminderFixture {
    func useBridge(_ center: BackgroundCenter) {
        reminder = DailyReminder(defaults: UserDefaults(suiteName: suite)!,
                                 notifications: SystemReminderNotifications { center },
                                 clock: { [unowned self] in time })
    }
}

@MainActor
struct ReminderBridgeTests {
    @Test func firstEnableReadsAgainAfterDecisionAndReportsRequestFailure() async throws {
        for outcome in [ReminderAccess.allowed, .denied, .unavailable] {
            let f = ReminderFixture()
            let center = BackgroundCenter()
            center.decision = outcome == .allowed ? .authorized : .denied
            center.failRequest = outcome == .unavailable
            f.useBridge(center)
            defer { f.clean() }
            try await f.enable()
            #expect(f.reminder.status.access == outcome)
            #expect(center.reads == (center.failRequest ? 1 : 2))
            #expect(center.prompts == 1 && center.posts.isEmpty)
            try await f.enable(1500)
            #expect(center.prompts == 1)
        }
    }

    @Test func cancelledInitialReadCannotPromptAfterLateReply() async throws {
        let center = BackgroundCenter()
        center.holdNext = true
        let adapter = SystemReminderNotifications { center }
        let task = Task { await adapter.authorization(request: true) }
        defer { center.release() }
        try await waitForReminder { center.pending != nil }
        task.cancel()
        center.release()
        #expect(await task.value == .unknown)
        #expect(center.prompts == 0 && center.posts.isEmpty)
    }

    @Test func coldLaunchRetainsThresholdAndNeverPromptsOnMinuteRefresh() async throws {
        for status in [UNAuthorizationStatus.notDetermined, .denied] {
            let f = ReminderFixture()
            let center = BackgroundCenter()
            center.status = status
            center.holdNext = true
            let defaults = try #require(UserDefaults(suiteName: f.suite))
            defaults.set(["enabled": true, "threshold": "1200"], forKey: "dailyReminder")
            f.useBridge(center)
            let feed = ReminderFeed()
            let cycle = RefreshCycle(reminder: f.reminder) { try await feed.read() }
            defer { cycle.stop(); center.release(); feed.fail(); f.clean() }
            var state = UsageDisplay()
            var reentered = false
            cycle.onDisplay = { [weak cycle] display in
                MainActor.preconditionIsolated()
                state = display
                if display.refreshing && !reentered {
                    reentered = true
                    cycle?.refresh()
                }
            }
            cycle.start(interval: 0.1)
            try await waitForReminder { center.pending != nil }
            cycle.checkPermission()
            try await feed.finish(reminderReport(0, []))
            try await waitForReminder { state.updated == Examples.now }
            #expect(center.reads == 1 && center.prompts == 0)
            #expect(state.reminder.settings == .init(enabled: true, threshold: 1200))
            center.release()
            try await waitForReminder { center.reads == 2 && state.reminder.access != .querying }
            #expect(center.prompts == 0 && center.posts.isEmpty)
            f.time.now = Examples.now.addingTimeInterval(60)
            try await feed.finish(reminderReport(60, [reminderEvent("live", 59, 1200)]))
            let access: ReminderAccess = status == .denied ? .denied : .unknown
            try await waitForReminder {
                state.reminder.receipt == .local && center.reads == 3 && state.reminder.access == access
            }
            #expect(state.cat == .goal && reentered)
            #expect(center.prompts == 0 && center.posts.isEmpty)
            #expect(defaults.dictionary(forKey: "dailyReminder")?["threshold"] as? String == "1200")
        }
    }

    @Test func backgroundPostSuccessAndFailureAreNeverRetriedOnSameDay() async throws {
        for failed in [false, true] {
            let f = ReminderFixture()
            let center = BackgroundCenter()
            center.status = .authorized
            center.failPost = failed
            f.useBridge(center)
            defer { f.clean() }
            try await f.enable()
            try f.observe(reminderReport(0, []))
            let hit = reminderEvent("one", 1, 1000)
            try f.observe(reminderReport(1, [hit]))
            try f.observe(reminderReport(2, [hit]))
            let expected: ReminderStatus.Receipt = failed ? .failed : .submitted
            try await waitForReminder { f.reminder.status.receipt == expected }
            #expect(center.posts == ["TokenMeow.daily.2026-12-30"])
            f.reminder.stop()
            f.useBridge(center)
            try f.observe(reminderReport(3, []))
            try f.observe(reminderReport(4, [reminderEvent("two", 4, 1000)]))
            #expect(f.reminder.status.receipt == expected)
            #expect(center.reads == 2 && center.prompts == 0 && center.posts.count == 1)
        }
    }
}
