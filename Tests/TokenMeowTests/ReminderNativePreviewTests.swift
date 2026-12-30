import AppKit
import Testing
@testable import TokenMeow
@testable import TokenMeowCore

@Suite(.serialized)
@MainActor
struct ReminderNativePreviewTests {
    private let preview = NativePreviewTests()

    private func capture(_ view: NSView, _ name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["TOKENMEOW_PREVIEWS"] else { return }
        view.layoutSubtreeIfNeeded()
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * 2,
            pixelsHigh: Int(view.bounds.height) * 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("reminder-" + name + ".png"), options: .atomic)
    }

    @Test func nativeFieldPasteSaveKeyboardAndRefreshPreserveDraft() async throws {
        await Task.yield()
        try await withAppKit {
            let f = try preview.fixture(width: 294, height: 420)
            f.view.appearance = NSAppearance(named: .darkAqua)
            var state = try Examples.trend()
            f.open(state)
            var saved = [ReminderSettings]()
            f.view.onReminder = { [weak f] settings in
                saved.append(settings)
                state.reminder.settings = settings
                state.reminder.access = .denied
                f?.view.update(state, login: .init())
            }
            try f.press("settings") {}
            let editor = f.view.reminderEditor
            #expect(editor.field.stringValue == "1000000")
            #expect(editor.field.accessibilityLabel()?.contains("Token") == true)
            try capture(f.view, "settings-off-dark")
            try f.select("reminder")
            f.view.focusNext(backwards: false, rowsOnly: false)
            let field = try #require(editor.field.currentEditor() as? NSTextView)
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            @MainActor func paste(_ text: String) throws {
                board.clearContents()
                try #require(board.setString(text, forType: .string))
                field.selectAll(nil)
                try #require(field.readSelection(from: board))
            }
            try paste("9223372036854775808")
            try f.press("reminder-save") {}
            #expect(saved.isEmpty && editor.hint.stringValue.contains("整数"))
            try capture(f.view, "invalid-dark")
            try paste("123\n456")
            try f.press("reminder-save") {}
            #expect(saved.isEmpty)
            try paste("-12")
            try f.press("reminder") {}
            #expect(saved.isEmpty)
            try paste("  1000  ")
            let caret = field.selectedRange()
            state.refreshing = true
            f.view.update(state, login: .init())
            #expect(editor.field.currentEditor() === field && field.selectedRange() == caret)
            #expect(editor.field.stringValue.contains("1000"))
            f.view.focusNext(backwards: false, rowsOnly: false)
            #expect(try f.focus === f.button("reminder-save"))
            f.focus?.performClick(nil)
            #expect(saved == [.init(enabled: false, threshold: 1000)])
            state.refreshing = false
            try f.press("reminder") {}
            #expect(saved.last == .init(enabled: true, threshold: 1000))
            #expect(editor.access.stringValue.contains("应用内"))
            try capture(f.view, "settings-denied-dark")
            editor.field.stringValue = ""
            try f.press("reminder") {}
            #expect(saved.last == .init(enabled: false, threshold: 1000))
            f.window.makeFirstResponder(nil)
            try f.press("back") {}
        }
    }

    @Test func overshootSignInPanelMenuAndSelectedViewsWithReducedMotion() async throws {
        let fixture = ReminderFixture()
        defer { fixture.clean() }
        fixture.client.fail = true
        try await fixture.enable(128_400)
        let current = try #require(Examples.trend().statistics)
        fixture.time = .init(now: current.today.asOf, calendar: current.today.calendar)
        let start = try Snapshot(events: [], coverage: [.codex: Coverage(availability: .available),
                                                        .claudeCode: Coverage(availability: .available)])
            .statistics(asOf: current.today.asOf.addingTimeInterval(-30), calendar: current.today.calendar)
        fixture.observe(start)
        var display = fixture.observe(current)
        try await waitForReminder { fixture.reminder.status.receipt == .failed }
        display.reminder = fixture.reminder.status
        let state = display
        try await withAppKit {
            for (dark, width, height) in [(false, 368.0, 604.0), (true, 294.0, 420.0)] {
                let style = dark ? "dark" : "light"
                let f = try preview.fixture(width: width, height: height)
                f.view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                f.view.motionEnabled = !dark
                f.view.reducedMotion = !dark
                let menu = NSButton(frame: CGRect(x: 8, y: 0, width: 78, height: 24))
                menu.contentTintColor = dark ? .white : .black
                menu.isBordered = false
                menu.imagePosition = .imageLeading
                let host = UsagePanel()
                let strip = NSBox(frame: CGRect(x: 0, y: 0, width: 94, height: 24))
                strip.boxType = .custom
                strip.borderWidth = 0
                strip.contentViewMargins = .zero
                strip.appearance = f.view.appearance
                strip.fillColor = dark ? NSColor(hex: 0x222225) : NSColor(hex: 0xf5f5f6)
                strip.contentView?.addSubview(menu)
                host.setContentSize(strip.frame.size)
                host.contentView = strip
                let animator = CatAnimator()
                animator.onFrame = { frame in
                    menu.image = Ink.menuCat(frame)
                    f.view.showCat(frame)
                }
                StatusController.bindMenu(menu, display: state)
                animator.show(state.cat, enabled: f.view.motionEnabled, reduced: f.view.reducedMotion)
                #expect(animator.frame?.pose == .goal && !animator.running)
                #expect(menu.accessibilityLabel()?.contains("达标") == true)
                #expect(menu.accessibilityValue() as? String == state.statusHint)
                #expect(menu.title.contains("128.4K") && menu.image?.isTemplate == true)
                try capture(strip, "menu-" + style)
                f.open(state)
                #expect(f.view.reminderBanner.accessibilityLabel()?.contains("举牌") == true)
                #expect(f.view.reminderBanner.stringValue.contains("发送失败"))
                #expect(f.view.reminderBanner.intrinsicContentSize.width <= f.view.reminderBanner.frame.width)
                #expect(f.view.comparisonLabel.frame.maxY <= f.view.reminderBanner.frame.minY)
                #expect(f.view.metrics.cat.width > 0 && f.view.frame.height <= height)
                try capture(f.view, "goal-" + style)
                try f.press("hour-14") {}
                #expect(f.view.selectedHour?.hour == 14)
                for period in [7, 30] {
                    try f.press("period-\(period)") {}
                    try f.press("day-\(period - 2)") {}
                    #expect(f.view.selection?.total?.tokens == 184_700)
                    #expect(f.view.display.today == "128.4K" && f.view.display.cat == .goal)
                    #expect(f.view.reminderBanner.superview === f.view)
                }
                try capture(f.view, "selected-" + style)
                try f.press("settings") {}
                #expect(f.view.reminderEditor.field.stringValue == "128400")
                #expect(f.view.reminderEditor.hint.stringValue.contains("发送失败"))
                try capture(f.view, "settings-" + style)
            }
        }
        #expect(fixture.client.posts.count == 1)
    }
}
