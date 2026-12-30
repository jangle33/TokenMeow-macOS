import Foundation
import Testing
import UserNotifications
@testable import TokenMeow

// Count completed reads on the same actor as DailyReminder. A released callback
// has reached its caller's next suspension before the test can continue.
@MainActor
private final class TrackedNotifications: ReminderNotifications {
    let center = BackgroundCenter()
    private lazy var bridge = SystemReminderNotifications { [center] in center }
    var returned = 0

    func authorization(request: Bool) async -> ReminderAccess {
        let value = await bridge.authorization(request: request)
        returned += 1
        return value
    }

    func post(day: String) async throws { try await bridge.post(day: day) }
}

@MainActor
private final class Crossing {
    let f = ReminderFixture()
    let tracker = TrackedNotifications()
    var center: BackgroundCenter { tracker.center }
    var reminder: DailyReminder { f.reminder }
    private var held = [@Sendable () -> Void]()

    func start(passiveFirst: Bool = false, preflight: UNAuthorizationStatus = .authorized) async throws {
        try await prepare()
        if passiveFirst { try await activate() }
        try await cross(preflight)
    }

    func prepare(initial: UNAuthorizationStatus = .authorized) async throws {
        let store = try #require(UserDefaults(suiteName: f.suite))
        f.reminder = DailyReminder(defaults: store, notifications: tracker, clock: { [unowned f] in f.time })
        center.status = initial
        try await f.enable(2500)
        try f.observe(reminderReport(0, []))
    }

    func cross(_ preflight: UNAuthorizationStatus = .authorized) async throws {
        center.status = preflight
        center.holdNext = true
        try f.observe(reminderReport(1, [reminderEvent("cross", 1, 2500)]))
        try await capture()
        #expect(reminder.status.receipt == .local && center.posts.isEmpty)
    }

    func activate() async throws {
        center.holdNext = true
        reminder.checkAuthorization()
        try await capture()
    }

    private func capture() async throws {
        try await waitForReminder { self.center.pending != nil }
        held.append(try #require(center.pending))
        center.pending = nil
    }

    func reply(_ index: Int = 0, holdNext: Bool = false) async throws {
        let before = tracker.returned
        try #require(held.indices.contains(index))
        center.pending = held.remove(at: index)
        center.release()
        center.holdNext = holdNext
        try await waitForReminder { self.tracker.returned > before }
        if holdNext { try await capture() }
    }

    func queueBatch() {
        for _ in 0..<64 { reminder.checkAuthorization() }
    }

    func finish() {
        f.clean()
        center.holdNext = false
        center.release()
        for callback in held {
            center.pending = callback
            center.release()
        }
    }
}

@MainActor
struct ReminderDeliveryTests {
    @Test func interruptionDependsOnObservedResultNotWhenSettingsWereQueued() async throws {
        enum ReplyOrder: CaseIterable { case aFirst, inOrder, aLast }
        for queueBefore in [true, false] {
            for result in [UNAuthorizationStatus.denied, .notDetermined, .authorized] {
                for order in ReplyOrder.allCases {
                    let x = Crossing()
                    defer { x.finish() }
                    try await x.prepare()
                    try await x.activate() // B holds an allowed response.
                    if queueBefore { x.queueBatch() }
                    try await x.cross() // A also captured allowed.
                    if !queueBefore { x.queueBatch() }
                    #expect(x.center.reads == 3)
                    if order == .aFirst { try await x.reply(1) }
                    x.center.status = result
                    try await x.reply(holdNext: true) // B returns, only now does C read.
                    if order == .inOrder { try await x.reply() }
                    x.center.status = .authorized
                    x.queueBatch()
                    let index = order == .aLast ? 1 : 0
                    try await x.reply(index, holdNext: true) // C returns, D captures allowed.
                    #expect(x.center.posts.isEmpty && x.reminder.status.access == .querying)
                    try await x.reply(index)
                    if order == .aLast {
                        #expect(x.center.posts.isEmpty)
                        try await x.reply()
                    }
                    if result == .authorized {
                        try await waitForReminder { x.reminder.status.receipt == .submitted }
                    }
                    await x.center.drain()
                    let expected = result == .authorized ? ["TokenMeow.daily.2026-12-30"] : []
                    #expect(x.center.posts == expected)
                    #expect(x.reminder.status.receipt == (expected.isEmpty ? .local : .submitted))
                    try x.f.observe(reminderReport(2, []))
                    try x.f.observe(reminderReport(3, [reminderEvent("again", 3, 2500)]))
                    #expect(x.reminder.status.access == .allowed && x.center.posts == expected)
                    #expect(x.center.reads == 5 && x.center.prompts == 0)
                }
            }
        }
    }

    @Test func repeatedInterruptionsDoNotBlockNextDaysFreshCrossing() async throws {
        let x = Crossing()
        defer { x.finish() }
        try await x.prepare()
        try await x.activate()
        x.queueBatch()
        try await x.cross()
        try await x.reply(1)
        let states: [UNAuthorizationStatus] = [.denied, .authorized, .notDetermined, .authorized]
        for (index, state) in states.enumerated() {
            x.center.status = state
            try await x.reply(holdNext: true)
            #expect(x.center.posts.isEmpty && x.reminder.status.access == .querying)
            #expect(x.center.reads == index + 4)
            if index + 1 < states.count { x.queueBatch() }
        }
        try await x.reply()
        await x.center.drain()
        #expect(x.reminder.status.receipt == .local && x.center.posts.isEmpty && x.center.reads == 7)
        try x.f.observe(reminderReport(86400, []))
        try x.f.observe(reminderReport(86401, [reminderEvent("next", 86401, 2500)]))
        try await waitForReminder { x.reminder.status.receipt == .submitted }
        #expect(x.center.posts == ["TokenMeow.daily.2026-12-31"] && x.center.prompts == 0)
    }

    @Test func firstGrantBeforeCrossingAllowsSubmissionAndLaterRevocationKeepsReceipt() async throws {
        for failed in [false, true] {
            let x = Crossing()
            defer { x.finish() }
            try await x.prepare(initial: .notDetermined)
            #expect(x.center.prompts == 1 && x.reminder.status.access == .allowed)
            x.center.holdPost = true
            x.center.failPost = failed
            try await x.cross()
            try await x.reply()
            try await waitForReminder { x.center.pending != nil && x.center.posts.count == 1 }
            x.center.status = .denied
            x.reminder.checkAuthorization()
            try await waitForReminder { x.reminder.status.access == .denied }
            x.center.release()
            let expected: ReminderStatus.Receipt = failed ? .failed : .submitted
            try await waitForReminder { x.reminder.status.receipt == expected }
            let store = try #require(UserDefaults(suiteName: x.f.suite))
            #expect(store.dictionary(forKey: "dailyReminder.receipts")?["2026-12-30"] as? String == expected.rawValue)
            #expect(x.center.posts == ["TokenMeow.daily.2026-12-30"] && x.center.prompts == 1)
        }
    }

    @Test func cancelledReadChainCannotDisqualifyNewlyEnabledCrossing() async throws {
        let x = Crossing()
        defer { x.finish() }
        try await x.prepare()
        x.center.status = .denied
        try await x.activate()
        x.queueBatch() // The queued successor is now the cancellation target.
        x.reminder.configure(.init(enabled: false, threshold: 2500))
        x.center.status = .authorized
        try await x.f.enable(2500)
        try await x.cross()
        try await x.reply() // Late denial from the discarded chain.
        try await x.reply()
        try await waitForReminder { x.reminder.status.receipt == .submitted }
        #expect(x.center.reads == 4 && x.center.prompts == 0 && x.center.posts.count == 1)
    }

    @Test func preflightWaitsForSettingsAfterActivationInEitherStartOrder() async throws {
        for passiveFirst in [false, true] {
            for held in [true, false] {
                let x = Crossing()
                defer { x.finish() }
                try await x.start(passiveFirst: passiveFirst)
                if !passiveFirst { try await x.activate() }
                try await x.reply(passiveFirst ? 1 : 0) // A is now waiting for B.
                x.queueBatch() // Opening settings queues C behind B.
                try await x.reply(holdNext: held)
                if held {
                    #expect(x.center.posts.isEmpty && x.reminder.status.access == .querying)
                    try await x.reply()
                }
                try await waitForReminder { x.reminder.status.receipt == .submitted }
                #expect(x.center.reads == 4 && x.center.prompts == 0)
                #expect(x.center.posts == ["TokenMeow.daily.2026-12-30"])
            }
        }
    }

    @Test func repeatedBatchesKeepOneReservationAcrossRecrossRestartAndTomorrow() async throws {
        let x = Crossing()
        defer { x.finish() }
        try await x.start()
        try await x.activate()
        try await x.reply()
        for i in 1...4 {
            x.queueBatch()
            try await x.reply(holdNext: true)
            #expect(x.center.reads == 3 + i && x.center.posts.isEmpty)
            #expect(x.reminder.status.access == .querying && x.reminder.status.receipt == .local)
        }
        try await x.reply()
        try await waitForReminder { x.reminder.status.receipt == .submitted }
        try x.f.observe(reminderReport(2, []))
        try x.f.observe(reminderReport(3, [reminderEvent("again", 3, 2500)]))
        x.f.restart()
        x.f.useBridge(x.center)
        try x.f.observe(reminderReport(4, []))
        try x.f.observe(reminderReport(5, [reminderEvent("restart", 5, 2500)]))
        #expect(x.reminder.status.receipt == .submitted && x.center.reads == 7 && x.center.posts.count == 1)
        try x.f.observe(reminderReport(86400, []))
        try x.f.observe(reminderReport(86401, [reminderEvent("tomorrow", 86401, 2500)]))
        try await waitForReminder { x.reminder.status.receipt == .submitted }
        #expect(x.center.posts == ["TokenMeow.daily.2026-12-30", "TokenMeow.daily.2026-12-31"])
        #expect(x.center.reads == 8 && x.center.prompts == 0)
    }

    @Test func preflightMayReturnBetweenOrAfterBothPassiveReads() async throws {
        for last in [true, false] {
            let x = Crossing()
            defer { x.finish() }
            try await x.start()
            try await x.activate()
            x.queueBatch()
            try await x.reply(1, holdNext: true) // B, then A/C in either order.
            try await x.reply(last ? 1 : 0)
            #expect(x.center.posts.isEmpty)
            try await x.reply()
            try await waitForReminder { x.reminder.status.receipt == .submitted }
            #expect(x.center.reads == 4 && x.center.prompts == 0 && x.center.posts.count == 1)
        }
    }

    @Test func bothPreflightAndSettledPermissionMustAllowSubmission() async throws {
        for missing in [UNAuthorizationStatus.denied, .notDetermined] {
            for lateGrant in [false, true] {
                let x = Crossing()
                defer { x.finish() }
                try await x.start(preflight: lateGrant ? missing : .authorized)
                x.center.status = .authorized
                try await x.activate()
                try await x.reply()
                x.queueBatch()
                x.center.status = lateGrant ? .authorized : missing
                try await x.reply(holdNext: true)
                try await x.reply()
                await x.center.drain()
                let expected: ReminderAccess = lateGrant ? .allowed : (missing == .denied ? .denied : .unknown)
                #expect(x.reminder.status.access == expected && x.reminder.status.receipt == .local)
                #expect(x.center.posts.isEmpty && x.center.prompts == 0 && x.center.reads == 4)
            }
        }
    }

    @Test func staleAllowedPreflightCannotCrossRevocationOrExplicitGrant() async throws {
        for explicit in [false, true] {
            let x = Crossing()
            defer { x.finish() }
            try await x.start()
            x.center.status = explicit ? .notDetermined : .denied
            try await x.activate()
            try await x.reply(1)
            if explicit {
                x.reminder.requestAuthorization()
            } else {
                x.center.status = .authorized
                x.reminder.checkAuthorization()
            }
            try await waitForReminder { x.reminder.status.access == .allowed }
            try await x.reply() // A captured "allowed" before the interruption.
            await x.center.drain()
            #expect(x.reminder.status.receipt == .local && x.center.posts.isEmpty)
            #expect(x.center.prompts == (explicit ? 1 : 0))
        }
    }

    @Test func queuedGrantCannotRevivePreflightAcrossARevokedRead() async throws {
        for missing in [UNAuthorizationStatus.denied, .notDetermined] {
            let x = Crossing()
            defer { x.finish() }
            try await x.start()
            x.center.status = missing
            try await x.activate()
            try await x.reply()
            x.center.status = .authorized
            x.queueBatch()
            try await x.reply(holdNext: true)
            #expect(x.reminder.status.access == .querying)
            try await x.reply()
            await x.center.drain()
            #expect(x.reminder.status.access == .allowed && x.reminder.status.receipt == .local)
            #expect(x.center.reads == 4 && x.center.prompts == 0 && x.center.posts.isEmpty)
        }
    }

    @Test func invalidatedWhileWaitingForTrailingReadNeverPosts() async throws {
        enum End: CaseIterable { case disabled, stopped, expired, edited, cached, lost, below }
        for end in End.allCases {
            let x = Crossing()
            defer { x.finish() }
            try await x.start()
            try await x.activate()
            try await x.reply()
            x.queueBatch()
            try await x.reply(holdNext: true)
            switch end {
            case .disabled: x.reminder.configure(.init(enabled: false, threshold: 2500))
            case .stopped: x.reminder.stop()
            case .expired: x.f.time.now = Examples.now.addingTimeInterval(86400)
            case .edited: x.reminder.configure(.init(enabled: true, threshold: 2499))
            case .cached: try x.f.observe(reminderReport(2, [reminderEvent("cross", 1, 2500)], codex: .cachedOnly))
            case .lost: x.reminder.invalidate()
            case .below: try x.f.observe(reminderReport(2, []))
            }
            try await x.reply()
            await x.center.drain()
            let store = try #require(UserDefaults(suiteName: x.f.suite))
            #expect(store.dictionary(forKey: "dailyReminder.receipts")?["2026-12-30"] as? String == "local")
            #expect(x.center.posts.isEmpty && x.center.prompts == 0 && x.center.reads == 4)
        }
    }
}
