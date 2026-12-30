import AppKit
import Testing
@testable import TokenMeow

@Suite(.serialized)
@MainActor
struct ReminderControlsTests {
    private let preview = NativePreviewTests()

    private func type(_ text: String, in panel: PanelFixture) throws -> NSTextView {
        let field = panel.view.reminderEditor.field
        try #require(panel.window.makeFirstResponder(field))
        let input = try #require(field.currentEditor() as? NSTextView)
        input.selectAll(nil)
        input.insertText(text, replacementRange: input.selectedRange())
        return input
    }

    @Test func nativeDraftPreviewUnitsPresetsReturnAndKeyboard() async throws {
        try await withAppKit {
            for dark in [false, true] {
                let panel = try preview.fixture(width: dark ? 294 : 368, height: dark ? 420 : 604)
                panel.view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let style = dark ? "dark" : "light"
                var state = UsageDisplay()
                state.reminder.settings.enabled = true
                state.reminder.access = .unknown
                panel.open(state)
                var saves = [ReminderSettings]()
                panel.view.onReminder = { [weak panel] value in
                    saves.append(value)
                    state.reminder.settings = value
                    panel?.view.update(state, login: .init())
                }
                try panel.press("settings") {}
                let editor = panel.view.reminderEditor
                let units = ReminderUnit.allCases.map { "unit-" + $0.rawValue }
                let presets = (0...3).map { "preset-" + String($0) }
                try panel.select("reminder")
                panel.view.focusNext(backwards: false, rowsOnly: false)
                #expect(editor.field.currentEditor() != nil)
                for id in ["reminder-save"] + units + presets + ["notification-permission"] {
                    panel.view.focusNext(backwards: false, rowsOnly: false)
                    #expect(try panel.focus === panel.button(id))
                }
                panel.view.focusNext(backwards: true, rowsOnly: false)
                #expect(try panel.focus === panel.button("preset-3"))
                let expected = ["1,000,000", "5,000,000", "10,000,000", "100,000,000"]
                for (index, id) in presets.enumerated() {
                    try panel.press(id) {}
                    #expect(editor.preview.stringValue == "待保存  " + expected[index] + " Token")
                }
                let field = try type("1.5", in: panel)
                #expect(editor.preview.stringValue == "待保存  150,000,000 Token")
                let range = field.selectedRange()
                state.refreshing = true
                panel.view.update(state, login: .init())
                #expect(field.selectedRange() == range && editor.field.currentEditor() === field)
                #expect(editor.unit == .hundredMillion && editor.field.stringValue == "1.5" && saves.isEmpty)
                try preview.capture(panel.view, "threshold-draft-" + style)
                field.insertNewline(nil)
                #expect(saves == [.init(enabled: true, threshold: 150_000_000, unit: .hundredMillion)])
                try panel.press("unit-million") {}
                #expect(editor.preview.stringValue == "待保存  1,500,000 Token")
                _ = try type("2.5", in: panel)
                #expect(editor.preview.stringValue == "待保存  2,500,000 Token")
                #expect(saves.count == 1)
                try panel.press("reminder-save") {}
                #expect(saves.last == .init(enabled: true, threshold: 2_500_000, unit: .million))
                #expect(editor.preview.stringValue == "已保存  2,500,000 Token")
                try preview.capture(panel.view, "threshold-saved-" + style)
                _ = try type("9223372036854.775807", in: panel)
                #expect(editor.preview.stringValue == "待保存  9,223,372,036,854,775,807 Token")
                #expect(editor.preview.intrinsicContentSize.width <= editor.preview.frame.width)
                panel.window.makeFirstResponder(nil)
                try preview.capture(panel.view, "threshold-max-" + style)
                for bad in ["0", "1.0000001", "9223372036854.775808", "-3"] {
                    _ = try type(bad, in: panel)
                    try panel.press("reminder-save") {}
                    #expect(editor.hint.textColor == .systemRed && saves.count == 2)
                    #expect(editor.preview.stringValue == "已保存  2,500,000 Token")
                }
                panel.window.makeFirstResponder(nil)
            }
        }
    }

    @Test func heldPermissionButtonCannotUseAChangedAction() async throws {
        try await withAppKit {
            let panel = try preview.fixture(width: 294, height: 420)
            var state = UsageDisplay()
            state.reminder.settings.enabled = true
            state.reminder.access = .unknown
            panel.open(state)
            panel.view.onRequestPermission = { Issue.record("Stale request") }
            panel.view.openNotificationSettings = { Issue.record("Unexpected link"); return false }
            try panel.press("settings") {}
            try panel.press("notification-permission") {
                state.reminder.access = .denied
                panel.view.update(state, login: .init())
            }
            #expect(try panel.button("notification-permission").command == .permission(.settings))
        }
    }

    @Test func legacyEnabledExplicitRequestFailureRetryAndSettingsReturn() async throws {
        await appKitHost.value
        let f = ReminderFixture()
        let defaults = try #require(UserDefaults(suiteName: f.suite))
        defaults.set(["enabled": true, "threshold": "1001"], forKey: "dailyReminder")
        let center = BackgroundCenter()
        center.holdNext = true
        f.useBridge(center)
        let feed = ReminderFeed()
        let cycle = RefreshCycle(reminder: f.reminder) { try await feed.read() }
        defer { cycle.stop(); feed.fail(); center.release(); f.clean() }
        let panel = try preview.fixture(width: 294, height: 420)
        panel.view.appearance = NSAppearance(named: .darkAqua)
        var links = [URL]()
        panel.view.openNotificationSettings = {
            NotificationSettingsLink.open(bundleID: "example.synthetic") { links.append($0); return false }
        }
        panel.view.onCommand = { [weak cycle] in if $0 == .settings { cycle?.checkPermission() } }
        panel.view.onReminder = { [weak cycle] in cycle?.configureReminder($0) }
        panel.view.onRequestPermission = { [weak cycle] in cycle?.requestPermission() }
        cycle.onDisplay = { [weak panel] in panel?.view.update($0, login: .init()) }
        panel.open(.init())
        cycle.start()
        try await feed.finish(reminderReport(0, []))
        try await waitForReminder { panel.view.display.updated == Examples.now && center.pending != nil }
        let editor = panel.view.reminderEditor
        let action = "notification-permission"
        try await withAppKit {
            try panel.press("settings") {}
            #expect(editor.field.stringValue == "1001" && editor.access.stringValue.contains("查询"))
            #expect(panel.view.display.reminder.permissionAction == nil)
        }
        #expect(center.reads == 1 && center.prompts == 0)
        // The settings check arrived during the launch read.
        center.release()
        try await waitForReminder { panel.view.display.reminder.permissionAction == .request }
        #expect(center.reads == 2 && center.prompts == 0)
        center.holdPrompt = true
        center.failRequest = true
        try await withAppKit {
            try panel.press(action) {}
            #expect(editor.access.stringValue.contains("正在申请"))
            #expect(panel.view.display.reminder.permissionAction == nil)
            try panel.press("preset-3") {}
            let input = try type("1.5", in: panel)
            #expect(input.string == "1.5" && editor.field.stringValue == "1.5")
            #expect(editor.preview.stringValue == "待保存  150,000,000 Token")
        }
        try await waitForReminder { center.pending != nil }
        for _ in 0..<8 {
            cycle.requestPermission()
            cycle.checkPermission()
        }
        cycle.refresh()
        try await feed.finish(reminderReport(1, []))
        try await waitForReminder { !panel.view.display.refreshing }
        #expect(center.reads == 3 && center.prompts == 1 && f.reminder.status.settings.threshold == 1001)
        try await withAppKit {
            let input = try #require(editor.field.currentEditor() as? NSTextView)
            #expect(input.string == "1.5" && editor.field.stringValue == "1.5")
            #expect(editor.preview.stringValue == "待保存  150,000,000 Token")
            try preview.capture(panel.view, "permission-pending")
        }
        center.release()
        try await waitForReminder { panel.view.display.reminder.permissionAction == .retry }
        try await withAppKit {
            #expect(editor.detail.stringValue.contains("申请失败"))
            #expect(editor.preview.stringValue == "待保存  150,000,000 Token")
            #expect(editor.unit == .hundredMillion && editor.field.stringValue == "1.5")
            try preview.capture(panel.view, "permission-failed")
            try panel.press("back") {}
            try panel.press("settings") {}
        }
        try await waitForReminder { panel.view.display.reminder.permissionAction == .request }
        #expect(editor.detail.stringValue.contains("申请失败") && center.reads == 4 && center.prompts == 1)
        center.failRequest = false
        center.decision = .denied
        try await withAppKit {
            try panel.press("reminder-save") {}
            #expect(f.reminder.status.settings == .init(enabled: true, threshold: 150_000_000, unit: .hundredMillion))
            #expect(center.prompts == 1 && editor.detail.stringValue.contains("申请失败"))
            try panel.press(action) {}
        }
        try await waitForReminder { panel.view.display.reminder.permissionAction == .settings }
        #expect(center.prompts == 2 && center.reads == 6)
        try await withAppKit {
            try panel.press(action) {}
            #expect(links.map(\.absoluteString) == ["x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=example.synthetic"])
            #expect(editor.detail.stringValue.contains("未能打开，请到系统设置 → 通知 → Token喵"))
            #expect(editor.detail.intrinsicContentSize.width <= editor.detail.bounds.width)
            try preview.capture(panel.view, "permission-denied")
        }
        center.status = .authorized
        cycle.checkPermission()
        try await waitForReminder { panel.view.display.reminder.access == .allowed }
        #expect(f.reminder.status.requestIssue == nil && f.reminder.status.permissionAction == nil)
        #expect(editor.access.stringValue.contains("已允许") && center.reads == 7)
        try await withAppKit {
            try panel.press("preset-1") {}
            let input = try type("250", in: panel)
            input.insertNewline(nil)
            #expect(f.reminder.status.settings == .init(enabled: true, threshold: 2_500_000, unit: .tenThousand))
            try preview.capture(panel.view, "permission-allowed")
            panel.window.makeFirstResponder(nil)
        }
        #expect(center.prompts == 2 && center.reads == 7 && center.posts.isEmpty)
        cycle.stop()
        f.useBridge(center)
        #expect(f.reminder.status.settings == .init(enabled: true, threshold: 2_500_000, unit: .tenThousand))
    }

    @Test func disabledPresetSaveIsSilentAndSwitchStartsOneRequest() async throws {
        await appKitHost.value
        let f = ReminderFixture()
        let center = BackgroundCenter()
        f.useBridge(center)
        let cycle = RefreshCycle(reminder: f.reminder) { try reminderReport(0, []) }
        defer { cycle.stop(); center.release(); f.clean() }
        let panel = PanelFixture()
        panel.view.onReminder = { [weak cycle] in cycle?.configureReminder($0) }
        cycle.onDisplay = { [weak panel] in panel?.view.update($0, login: .init()) }
        panel.open(.init())
        try await withAppKit {
            try panel.press("settings") {}
            try panel.press("preset-2") {}
            try panel.press("reminder-save") {}
            #expect(f.reminder.status.settings == .init(enabled: false, threshold: 10_000_000, unit: .tenThousand))
            #expect(f.reminder.status.permissionAction == nil)
        }
        #expect(center.reads == 0 && center.prompts == 0)
        center.holdPrompt = true
        try await withAppKit {
            try panel.press("reminder") {}
            panel.view.dismiss()
        }
        try await waitForReminder { center.pending != nil }
        #expect(f.reminder.status.access == .checking && center.prompts == 1)
        center.release()
        try await waitForReminder { f.reminder.status.access == .allowed }
        #expect(center.reads == 2 && center.prompts == 1 && center.posts.isEmpty)
        #expect(f.reminder.status.settings == .init(enabled: true, threshold: 10_000_000, unit: .tenThousand))
    }
}
