import AppKit
import Testing
import UserNotifications
@testable import TokenMeow

@MainActor
struct ReminderDelayTests {
    private func legacy(_ center: BackgroundCenter) throws -> ReminderFixture {
        let f = ReminderFixture()
        let store = try #require(UserDefaults(suiteName: f.suite))
        store.set(["enabled": true, "threshold": "2500"], forKey: "dailyReminder")
        f.useBridge(center)
        return f
    }

    @Test func activationAndSettingsSupersedeCapturedStatusWithOneSilentRead() async throws {
        for (old, latest, expected) in [(UNAuthorizationStatus.denied, UNAuthorizationStatus.authorized, ReminderAccess.allowed),
                                        (.authorized, .denied, .denied), (.denied, .notDetermined, .unknown)] {
            let center = BackgroundCenter()
            let f = try legacy(center)
            let cycle = RefreshCycle(reminder: f.reminder) { try reminderReport(0, []) }
            defer { cycle.stop(); center.release(); f.clean() }
            var visible = [ReminderAccess]()
            cycle.onDisplay = { if $0.reminder.access != .querying { visible.append($0.reminder.access) } }
            center.status = old
            center.holdNext = true
            cycle.checkPermission()
            try await waitForReminder { center.pending != nil }
            center.status = latest
            for _ in 0..<12 { cycle.checkPermission() }
            #expect(center.reads == 1 && visible.isEmpty)
            center.release()
            try await waitForReminder { !visible.isEmpty }
            #expect(visible == [expected])
            #expect(center.reads == 2 && center.prompts == 0 && center.posts.isEmpty)
            #expect(f.reminder.status.settings == .init(enabled: true, threshold: 2500))
        }
    }

    @Test func delayedPreflightCannotUndoQueuedPermissionChange() async throws {
        for nowAllowed in [true, false] {
            let center = BackgroundCenter()
            let f = try legacy(center)
            defer { center.release(); f.clean() }
            center.status = nowAllowed ? .denied : .authorized
            center.holdNext = true
            f.reminder.checkAuthorization()
            try await waitForReminder { center.pending != nil }
            let initial = try #require(center.pending)
            center.pending = nil
            f.reminder.checkAuthorization()
            // The next read is for delivery while the settings read is queued.
            center.holdNext = true
            try f.observe(reminderReport(0, []))
            try f.observe(reminderReport(1, [reminderEvent("a", 1, 2500)]))
            try await waitForReminder { center.pending != nil }
            let preflight = try #require(center.pending)
            center.status = nowAllowed ? .authorized : .denied
            center.pending = initial
            center.release()
            let expected: ReminderAccess = nowAllowed ? .allowed : .denied
            try await waitForReminder { f.reminder.status.access == expected }
            center.pending = preflight
            center.release()
            await center.drain()
            #expect(f.reminder.status.access == expected && f.reminder.status.receipt == .local)
            #expect(center.reads == 3 && center.posts.isEmpty && center.prompts == 0)
        }
    }

    @Test func disableAndStopDiscardQueuedPermissionRead() async throws {
        for stop in [false, true] {
            let center = BackgroundCenter()
            let f = try legacy(center)
            defer { center.release(); f.clean() }
            center.status = .denied
            center.holdNext = true
            f.reminder.checkAuthorization()
            try await waitForReminder { center.pending != nil }
            f.reminder.checkAuthorization()
            if stop { f.reminder.stop() }
            else { f.reminder.configure(.init(enabled: false, threshold: 2500)) }
            center.status = .authorized
            center.release()
            await center.drain()
            #expect(center.reads == 1 && center.prompts == 0 && f.reminder.status.access == .querying)
        }
    }

    @Test func saveWhileSubmittedUpdatesPanelBeforeAnotherRefresh() async throws {
        await appKitHost.value
        for failed in [false, true] {
            let center = BackgroundCenter()
            center.status = .authorized
            center.holdPost = true
            center.failPost = failed
            let f = try legacy(center)
            let feed = ReminderFeed()
            let cycle = RefreshCycle(reminder: f.reminder) { try await feed.read() }
            let panel = PanelFixture()
            defer { cycle.stop(); feed.fail(); center.release(); f.clean() }
            panel.open(.init())
            panel.view.onReminder = { [weak cycle] in cycle?.configureReminder($0) }
            var goalEntries = 0
            cycle.onDisplay = { [weak panel] next in
                if next.cat == .goal && panel?.view.display.cat != .goal { goalEntries += 1 }
                panel?.view.update(next, login: .init())
            }
            cycle.start()
            try await feed.finish(reminderReport(0, []))
            try await waitForReminder { panel.view.display.updated == Examples.now && f.reminder.status.access == .allowed }
            f.time.now = Examples.now.addingTimeInterval(1)
            cycle.refresh()
            try await feed.finish(reminderReport(1, [reminderEvent("one", 1, 2500)]))
            try await waitForReminder { center.pending != nil }
            let editor = panel.view.reminderEditor
            try await withAppKit {
                try panel.press("settings") {}
                editor.field.stringValue = "2499"
                try panel.press("reminder-save") {}
            }
            #expect(f.reminder.status.settings.threshold == 2499 && f.reminder.status.receipt == .local)
            center.release()
            let outcome: ReminderStatus.Receipt = failed ? .failed : .submitted
            let store = try #require(UserDefaults(suiteName: f.suite))
            try await waitForReminder { self.persisted(store) == outcome.rawValue }
            #expect(panel.view.display.reminder.receipt == outcome && f.reminder.status.receipt == outcome)
            #expect(editor.hint.stringValue.contains(failed ? "通知发送失败" : "已提交通知"))
            #expect(center.posts.count == 1 && center.prompts == 0 && goalEntries == 1 && feed.requests == 2)
        }
    }

    private func persisted(_ store: UserDefaults) -> String? {
        store.dictionary(forKey: "dailyReminder.receipts")?["2026-12-30"] as? String
    }

    @Test func renewedCrossingDisplaysLateReceiptOnceWithoutResubmission() async throws {
        for failed in [false, true] {
            let center = BackgroundCenter()
            let f = try legacy(center)
            defer { center.release(); f.clean() }
            center.status = .authorized
            center.holdPost = true
            center.failPost = failed
            try f.observe(reminderReport(0, []))
            try f.observe(reminderReport(1, [reminderEvent("a", 1, 2500)]))
            try await waitForReminder { center.pending != nil }
            try f.observe(reminderReport(2, []))
            try f.observe(reminderReport(3, [reminderEvent("b", 3, 2500)]))
            var updates = 0
            f.reminder.onChange = { updates += 1 }
            center.release()
            let store = try #require(UserDefaults(suiteName: f.suite))
            let outcome: ReminderStatus.Receipt = failed ? .failed : .submitted
            try await waitForReminder { self.persisted(store) == outcome.rawValue }
            #expect(f.reminder.status.receipt == outcome && updates == 1)
            try f.observe(reminderReport(4, []))
            try f.observe(reminderReport(5, [reminderEvent("c", 5, 2500)]))
            #expect(center.posts.count == 1 && f.reminder.status.receipt == outcome)
        }
    }

    @Test func latePostOnlyPersistsForInactiveOrUntrustedReadings() async throws {
        enum End: CaseIterable { case disabled, stopped, nextDay, invalidated, cached, below, raised }
        for end in End.allCases {
            let center = BackgroundCenter()
            let f = try legacy(center)
            defer { center.release(); f.clean() }
            center.status = .authorized
            center.holdPost = true
            try f.observe(reminderReport(0, []))
            try f.observe(reminderReport(1, [reminderEvent("a", 1, 2500)]))
            try await waitForReminder { center.pending != nil }
            switch end {
            case .disabled: f.reminder.configure(.init(enabled: false, threshold: 2500))
            case .stopped: f.reminder.stop()
            case .nextDay: try f.observe(reminderReport(86400, []))
            case .invalidated: f.reminder.invalidate()
            case .cached: try f.observe(reminderReport(2, [reminderEvent("a", 1, 2500)], codex: .cachedOnly))
            case .below: try f.observe(reminderReport(2, []))
            case .raised: f.reminder.configure(.init(enabled: true, threshold: 2501))
            }
            var updates = 0
            f.reminder.onChange = { updates += 1 }
            center.release()
            let store = try #require(UserDefaults(suiteName: f.suite))
            try await waitForReminder { self.persisted(store) == "submitted" }
            #expect(!f.reminder.status.reached && f.reminder.status.receipt != .submitted && updates == 0)
            #expect(center.posts.count == 1 && store.dictionary(forKey: "dailyReminder.receipts")?.count == 1)
        }
    }

    @Test func changeBeforeSubmissionDoesNotReviveCancelledPreflight() async throws {
        let center = BackgroundCenter()
        let f = try legacy(center)
        defer { center.release(); f.clean() }
        center.status = .authorized
        center.holdNext = true
        try f.observe(reminderReport(0, []))
        try f.observe(reminderReport(1, [reminderEvent("a", 1, 2500)]))
        try await waitForReminder { center.pending != nil }
        f.reminder.configure(.init(enabled: true, threshold: 2499))
        center.release()
        await center.drain()
        #expect(center.posts.isEmpty && f.reminder.status.reached && f.reminder.status.receipt == .local)
    }
}
