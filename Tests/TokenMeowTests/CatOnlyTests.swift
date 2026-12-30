import AppKit
import Testing
@testable import TokenMeow
@testable import TokenMeowCore

/// The native status button is never registered in the user's menu bar.
@MainActor
private final class DetachedItem: NSStatusItem {
    let control = RecordedButton(frame: .zero)
    override var button: NSStatusBarButton? { control }
}

private final class RecordedButton: NSStatusBarButton {
    var titles: [String] = []
    override var attributedTitle: NSAttributedString {
        didSet { titles.append(attributedTitle.string) }
    }
}

@MainActor
private final class MenuHost {
    let item: DetachedItem
    let controller: StatusController
    let strip = NSBox()
    let window: UsagePanel
    var button: RecordedButton { item.control }
    var view: PanelContent { controller.content }

    init(_ defaults: UserDefaults, dark: Bool = false) throws {
        _ = NSApplication.shared
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let artwork = try #require(NSImage(contentsOf: root.appendingPathComponent("Assets/OrangeNap.png")))
        window = UsagePanel()
        let item = DetachedItem()
        self.item = item
        controller = StatusController(artwork: artwork, defaults: defaults) { length in
            item.length = length
            return item
        }
        button.isBordered = false
        button.contentTintColor = dark ? .white : .black
        strip.boxType = .custom
        strip.borderWidth = 0
        strip.contentViewMargins = .zero
        strip.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        strip.fillColor = NSColor(hex: dark ? 0x222225 : 0xf5f5f6)
        strip.contentView?.addSubview(button)
        window.contentView = strip
        for host in [window, controller.panel] {
            host.alphaValue = 0
            host.ignoresMouseEvents = true
            host.center()
        }
        view.appearance = strip.appearance
        view.onResize = { [weak panel = controller.panel] in panel?.setContentSize($0) }
        // Settings normally queries the system login item. Supply synthetic
        // login state and let the controller handle the menu switch itself.
        let command = view.onCommand
        view.onCommand = { [weak view] action in
            if action == .settings, let view { view.update(view.display, login: .init()) }
            else { command?(action) }
        }
        resize()
        window.orderFrontRegardless()
    }

    func open(_ state: UsageDisplay, width: CGFloat = 368, height: CGFloat = 604) {
        controller.update(state)
        view.show(limit: CGSize(width: width, height: height), display: state, login: .init())
        controller.panel.orderFrontRegardless()
    }

    func stop() {
        controller.stop()
        window.orderOut(nil)
    }

    // Use AppKit's own fit for variable length and the actual system
    // thickness for a square item. No hard-coded title allocation.
    @discardableResult
    func resize() -> CGFloat {
        let height = NSStatusBar.system.thickness
        let width = item.length == NSStatusItem.squareLength ? height : ceil(button.fittingSize.width)
        window.setContentSize(NSSize(width: width, height: height))
        button.frame = strip.bounds
        strip.layoutSubtreeIfNeeded()
        return button.bounds.width
    }

    func control(_ name: String) throws -> PanelButton {
        try #require(view.controls.first { $0.identifier?.rawValue == name })
    }

    func toggle() { view.act(.catOnly) }

    func checkCat(_ pose: CatPose) throws {
        #expect(item.length == NSStatusItem.squareLength && button.imagePosition == .imageOnly)
        #expect(button.title.isEmpty && button.attributedTitle.string.isEmpty)
        #expect(button.alternateTitle.isEmpty && button.attributedAlternateTitle.string.isEmpty)
        #expect(button.toolTip == nil && button.accessibilityValue() == nil)
        #expect(button.accessibilityTitle()?.isEmpty != false)
        #expect(button.accessibilityLabel() == "Token喵，" + pose.description)
        #expect(button.accessibilityHelp() == "点击打开或收起面板")
        #expect(button.image?.accessibilityDescription == pose.description)
        #expect(button.image?.isTemplate == true && button.image?.size == NSSize(width: 19, height: 17))
        #expect(try tracking().text == pose.description + "\n点击打开或收起面板")
        #expect(button.target === controller && button.action == #selector(StatusController.toggle))
    }

    func tracking() throws -> AmountTracking {
        button.updateTrackingAreas()
        return try #require(button.trackingAreas.compactMap { $0.owner as? AmountTracking }.first)
    }

    func hover() throws {
        let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let event = try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, trackingNumber: 1, userData: nil))
        try tracking().mouseEntered(with: event)
        try #require(view.hints.source === button)
    }
}

@MainActor
struct CatOnlyTests {
    private func withPreferences(_ operation: (UserDefaults, String) throws -> Void) throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let name = dir.appendingPathComponent("Menu").path
        let store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        try operation(store, name)
    }

    @Test func upgradeColdStartAndLatestRawValue() async throws {
        try await withAppKit {
            try withPreferences { store, name in
                CatMotion(defaults: store).enabled = false
                let original = try MenuHost(store)
                defer { original.stop() }
                let today = try Examples.trend()
                original.open(today)
                #expect(original.button.title == " 128.4K" && original.item.length == NSStatusItem.variableLength)
                original.toggle()
                try original.checkCat(.resting)
                try #require(store.synchronize())
                let path = name + ".plist"
                let attrs = try FileManager.default.attributesOfItem(atPath: path)
                #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
                let fresh = try #require(UserDefaults(suiteName: name))
                let restored = try MenuHost(fresh)
                defer { restored.stop() }
                #expect(!CatMotion(defaults: fresh).enabled)
                try restored.checkCat(.resting)
                for state in [UsageDisplay(refreshing: true), today, UsageDisplay(failed: true),
                              UsageDisplay(statistics: try Examples.report(empty: true)),
                              try Examples.trend(shift: 1), try Examples.trend(bonus: 1_600)] {
                    restored.controller.update(state)
                    try restored.checkCat(.resting)
                }
                #expect(restored.button.titles.allSatisfy { $0.isEmpty })
                restored.toggle()
                #expect(restored.button.title == " 130K")
                #expect(try restored.tracking().text.contains("130,000 Token"))
                #expect(restored.item.length == NSStatusItem.variableLength)
                let again = try MenuHost(try #require(UserDefaults(suiteName: name)))
                defer { again.stop() }
                #expect(!again.view.catOnly && again.button.title == " —")
            }
        }
    }

    @Test func hoverReplacementDuringAnimationClearsPendingAndVisibleCards() async throws {
        try await withAppKit {
            try withPreferences { store, _ in
                let host = try MenuHost(store)
                defer { host.stop() }
                var state = try Examples.trend()
                state.cat = .typing
                host.controller.update(state)
                host.resize()
                try host.hover()
                host.button.toolTip = state.statusHint
                host.button.alternateTitle = state.today
                host.button.setAccessibilityTitle(state.today)
                host.toggle()
                host.resize()
                try host.checkCat(.typing)
                #expect(host.view.hints.source == nil)
                CFRunLoopRunInMode(.defaultMode, 0.4, false)
                #expect(host.view.hints.popup?.isVisible != true)
                try host.checkCat(.typing)
                host.toggle()
                host.resize()
                try host.hover()
                let hints = host.view.hints
                hints.enter(host.button, text: try host.tracking().text, immediate: true)
                try #require(hints.popup?.contentView?.accessibilityLabel() == state.statusHint)
                try capture(try #require(hints.popup?.contentView), "standard-hover")
                host.toggle()
                host.resize()
                #expect(hints.popup?.contentView == nil && hints.source == nil)
                try host.hover()
                hints.enter(host.button, text: try host.tracking().text, immediate: true)
                #expect(hints.popup?.contentView?.accessibilityLabel() == "忙碌，正在敲键盘\n点击打开或收起面板")
                try capture(try #require(hints.popup?.contentView), "cat-hover")
                host.toggle()
                #expect(hints.popup?.contentView == nil && host.button.title == " 128.4K")
            }
        }
    }

    @Test func refreshWhileHoldingSwitchUsesNewestReadingOnRelease() async throws {
        try await withAppKit {
            try withPreferences { store, _ in
                let host = try MenuHost(store)
                defer { host.stop() }
                host.open(try Examples.trend())
                try host.control("settings").performClick(nil)
                try host.control("cat-only").performClick(nil)
                let pressed = try host.control("cat-only")
                try #require(host.view.beginTracking(pressed))
                host.button.titles.removeAll()
                host.controller.update(try Examples.trend(bonus: 1_600))
                try host.checkCat(.resting)
                #expect(host.button.titles.allSatisfy { $0.isEmpty })
                host.view.endTracking(pressed, activated: true)
                #expect(host.button.title == " 130K" && host.view.display.today == "130K")
                #expect(try host.tracking().text.contains("130,000 Token"))
            }
        }
    }
}

private func panelSample() throws -> UsageDisplay {
    let events = [(0, 0, "Atlas", 1100), (0, -5, "Luna", 100), (-1, -5, "Luna", 1000),
                  (-1, 3, "Luna", 500), (-8, 0, "Atlas", 700)].enumerated().map { i, input in
        let (day, hour, model, tokens) = input
        let stamp = Examples.now.addingTimeInterval(Double(day * 24 + hour) * 3600)
        return UsageEvent(id: String(i), time: stamp, tool: .codex, agent: Agent(.unknown), model: model,
                          tokens: Int64(tokens), issues: [], compressed: false, stream: nil,
                          split: i == 0 ? .measured(newInput: 400, cacheRead: 600, cacheWrite: 0, output: 100) : .missing)
    }
    let coverage = Dictionary(uniqueKeysWithValues: Source.allCases.map { ($0, Coverage(availability: .available)) })
    return try UsageDisplay(statistics: Snapshot(events: events, coverage: coverage)
        .statistics(asOf: Examples.now, calendar: Examples.calendar), updated: Examples.now)
}

extension CatOnlyTests {
    private func capture(_ view: NSView, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["TOKENMEOW_PREVIEWS"] else { return }
        view.layoutSubtreeIfNeeded()
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2),
            pixelsHigh: Int(view.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("menu-" + name + ".png"), options: .atomic)
    }

    @Test func nativeWidthFourPosesAndLongNumbers() async throws {
        try await withAppKit {
            try withPreferences { store, _ in
                CatMotion(defaults: store).enabled = false
                for dark in [false, true] {
                    let host = try MenuHost(store, dark: dark)
                    defer { host.stop() }
                    let style = dark ? "dark" : "light"
                    let amounts: [Int64] = [128_400, 2_930_000, 293_000_000, .max]
                    let labels = ["128.4K", "2.93M", "2.93亿", "92233720368.55亿"]
                    for (i, pose) in CatPose.allCases.enumerated() {
                        let event = reminderEvent("sample", 0, amounts[i])
                        let stats = try reminderReport(0, [event], codex: i == 2 ? .cachedOnly : .available)
                        let display = UsageDisplay(statistics: stats, cat: pose)
                        let name = style + "-" + String(describing: pose)
                        host.controller.update(display)
                        let standard = host.resize()
                        #expect(host.button.title == " " + labels[i])
                        #expect(try host.tracking().text.contains(TokenText.exact(Int128(amounts[i]))))
                        if i == 2 { #expect(try host.tracking().text.contains("缓存")) }
                        try capture(host.strip, name + "-standard")
                        host.toggle()
                        let compact = host.resize()
                        try host.checkCat(pose)
                        #expect(compact == NSStatusBar.system.thickness && compact < standard)
                        #expect(host.button.fittingSize.width == 19)
                        try capture(host.strip, name + "-cat")
                        host.toggle()
                        #expect(host.resize() == standard && host.button.imagePosition == .imageLeading)
                        #expect(host.button.title == " " + labels[i])
                        #expect(host.button.accessibilityValue() as? String == display.statusHint)
                        #expect(try host.tracking().text == display.statusHint)
                        if ProcessInfo.processInfo.environment["TOKENMEOW_PREVIEWS"] != nil {
                            print("CAT_ONLY", name, labels[i], standard, compact, host.button.bounds.width)
                        }
                    }
                }
            }
        }
    }

    @Test func settingsKeyboardKeepsFocusAndPanelKeepsUsage() async throws {
        try await withAppKit {
            try withPreferences { store, _ in
                for dark in [false, true] {
                    let host = try MenuHost(store, dark: dark)
                    defer { host.stop() }
                    let style = dark ? "dark" : "light"
                    let display = try panelSample()
                    host.open(display, width: dark ? 294 : 368, height: dark ? 420 : 604)
                    try host.control("settings").performClick(nil)
                    let menu = try host.control("cat-only")
                    #expect(host.view.scroll.documentVisibleRect.contains(menu.frame))
                    #expect(menu.accessibilityValue() as? Int == 0)
                    try capture(host.view, style + "-settings-before")
                    let panel = host.controller.panel
                    try #require(panel.makeFirstResponder(menu))
                    let space = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: " ",
                        charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
                    panel.sendEvent(space)
                    let replacement = try host.control("cat-only")
                    #expect(panel.firstResponder === replacement)
                    #expect(replacement.accessibilityValue() as? Int == 1)
                    try host.checkCat(.resting)
                    try capture(host.view, style + "-settings-after")
                    try host.control("back").performClick(nil)
                    #expect(host.view.totalHint.accessibilityValue() as? String == "1,200 Token")
                    #expect(host.view.comparisonLabel.stringValue.contains("增加 20%"))
                    #expect(host.view.comparisonLabel.toolTip?.contains("1,000 Token") == true)
                    #expect(host.view.rows.first?.share == UsageShare(numerator: 1100, denominator: 1200))
                    try capture(host.view, style + "-today")
                    try host.control("hour-14").performClick(nil)
                    try host.control("row-0").performClick(nil)
                    #expect(host.view.hourSelection?.total?.tokens == 1100)
                    #expect(host.view.rows.first?.share == UsageShare(numerator: 1100, denominator: 1100))
                    let details = try #require(host.view.scroll.documentView?.subviews.compactMap { $0 as? ModelDetails }.first)
                    #expect(details.subviews.compactMap { $0.accessibilityValue() as? String } ==
                            ["400 Token", "600 Token", "0 Token", "100 Token"])
                    try capture(host.view, style + "-details")
                    for days in [7, 30] {
                        try host.control("period-\(days)").performClick(nil)
                        try host.control("day-\(days - 2)").performClick(nil)
                        #expect(host.view.selection?.total?.tokens == 1500)
                        #expect(host.view.totalHint.accessibilityValue() as? String == (days == 7 ? "2,700 Token" : "3,400 Token"))
                        try host.checkCat(.resting)
                    }
                    try capture(host.view, style + "-month")
                    try host.control("settings").performClick(nil)
                    try host.control("cat-only").performClick(nil)
                    #expect(host.button.title == " 1.2K" && host.view.selection?.total?.tokens == 1500)
                    #expect(try host.tracking().text.contains("1,200 Token"))
                    host.toggle()
                    host.button.performClick(nil)
                    #expect(!panel.isVisible)
                    host.toggle()
                }
            }
        }
    }
}

@MainActor
private final class MenuFeed {
    let fixture: ReminderFixture
    var stage = 0

    init(_ fixture: ReminderFixture) { self.fixture = fixture }

    func read() throws -> UsageStatistics {
        let i = stage
        if stage == 0 { stage = 1 }
        let seconds: Double = i == 3 ? 86_400 : Double(i)
        fixture.time.now = Examples.now.addingTimeInterval(seconds)
        var events = [reminderEvent("old", -10, 999)]
        if i >= 1 { events.append(reminderEvent("one", 1, 1)) }
        if i >= 2 { events.append(reminderEvent("two", 2, 1)) }
        if i == 3 { events.append(reminderEvent("next", seconds, 9)) }
        return try reminderReport(seconds, events)
    }
}

extension CatOnlyTests {
    @Test func timerManualRefreshAndNewDayKeepModeWithoutReplayingReminders() async throws {
        await appKitHost.value
        let f = ReminderFixture()
        let host = try MenuHost(try #require(UserDefaults(suiteName: f.suite)))
        let feed = MenuFeed(f)
        let cycle = RefreshCycle(reminder: f.reminder) { try await feed.read() }
        defer { cycle.stop(); host.stop(); f.clean() }
        try await f.enable()
        var latest = UsageDisplay()
        var manual = 0
        var sawBelow = false
        host.toggle()
        host.button.titles.removeAll()
        host.controller.onRefresh = { manual += 1; cycle.refresh() }
        cycle.onDisplay = { display in
            host.controller.update(display)
            latest = display
            if !display.refreshing && display.today == "999" { sawBelow = true }
        }
        cycle.start(interval: 0.1)
        try await waitForReminder { latest.reminder.receipt == .submitted && !latest.refreshing }
        #expect(sawBelow && !host.controller.panel.isVisible && f.client.posts.count == 1)
        try host.checkCat(.goal)
        host.open(latest)
        #expect(host.view.reminderBanner.stringValue.contains("已提交通知"))
        feed.stage = 2
        host.view.act(.refresh)
        try await waitForReminder { latest.statistics?.today.total?.tokens == 1001 && !latest.refreshing }
        #expect(manual == 1 && f.client.posts.count == 1)
        #expect(host.view.totalHint.accessibilityValue() as? String == "1,001 Token")
        try host.checkCat(.goal)
        #expect(host.button.titles.allSatisfy { $0.isEmpty })
        host.toggle()
        #expect(try host.tracking().text.contains("1,001 Token"))
        host.toggle()
        host.button.titles.removeAll()
        f.time.now = Examples.now.addingTimeInterval(86_400)
        feed.stage = 3
        cycle.calendarChanged()
        try await waitForReminder { latest.today == "9" && !latest.refreshing }
        try host.checkCat(.resting)
        #expect(host.button.titles.allSatisfy { $0.isEmpty })
        host.toggle()
        #expect(host.button.title == " 9" && f.client.posts.count == 1)
        #expect(f.client.checks.filter { $0 }.count == 1)
    }
}

extension CatOnlyTests {
    @Test func typingDraftSurvivesMenuSwitchAndLateGrantDuringGoal() async throws {
        await appKitHost.value
        let f = ReminderFixture()
        let defaults = try #require(UserDefaults(suiteName: f.suite))
        defaults.set(["enabled": true, "threshold": "30001"], forKey: "dailyReminder")
        let center = BackgroundCenter()
        f.useBridge(center)
        let feed = ReminderFeed()
        let cycle = RefreshCycle(reminder: f.reminder) { try await feed.read() }
        let host = try MenuHost(defaults, dark: true)
        defer { cycle.stop(); host.stop(); center.release(); feed.fail(); f.clean() }
        var state = UsageDisplay()
        cycle.onDisplay = { display in
            state = display
            host.controller.update(display)
        }
        host.view.onRequestPermission = { [weak cycle] in cycle?.requestPermission() }
        cycle.start()
        try await feed.finish(reminderReport(0, []))
        try await waitForReminder { state.reminder.access == .unknown && state.updated == Examples.now }
        let busy = reminderEvent("busy", 1, 30_000)
        f.time.now = Examples.now.addingTimeInterval(1)
        cycle.refresh()
        try await feed.finish(reminderReport(1, [busy]))
        try await waitForReminder { state.cat == .typing }
        host.open(state, width: 294, height: 420)
        host.view.act(.settings)
        center.holdPrompt = true
        host.view.act(.permission(.request))
        try await waitForReminder { center.pending != nil }
        host.view.act(.reminderUnit(.hundredMillion))
        let editor = host.view.reminderEditor
        try #require(host.controller.panel.makeFirstResponder(editor.field))
        let input = try #require(editor.field.currentEditor() as? NSTextView)
        input.selectAll(nil)
        input.insertText("1.5", replacementRange: input.selectedRange())
        let position = input.selectedRange()
        host.toggle()
        try host.checkCat(.typing)
        #expect(editor.field.currentEditor() === input && input.selectedRange() == position)
        let hit = reminderEvent("hit", 2, 1)
        f.time.now = Examples.now.addingTimeInterval(2)
        cycle.refresh()
        try await feed.finish(reminderReport(2, [busy, hit]))
        try await waitForReminder { state.cat == .goal && state.reminder.receipt == .local }
        center.release()
        try await waitForReminder { state.reminder.access == .allowed }
        try host.checkCat(.goal)
        #expect(editor.field.currentEditor() === input && input.selectedRange() == position)
        #expect(input.string == "1.5" && editor.preview.stringValue == "待保存  150,000,000 Token")
        #expect(state.reminder.settings == .init(enabled: true, threshold: 30_001))
        host.toggle()
        host.controller.close()
        host.open(state)
        host.view.act(.settings)
        #expect(editor.unit == .hundredMillion && editor.field.stringValue == "1.5")
        #expect(center.prompts == 1 && center.posts.isEmpty && state.reminder.receipt == .local)
    }
}
