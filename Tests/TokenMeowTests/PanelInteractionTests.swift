import AppKit
import Testing
@testable import TokenMeow
@testable import TokenMeowCore

// Distinct models can change rank without changing their identity.
private func snapshot(promote: Int? = nil, replace: Int? = nil, tomorrow: Bool = false) throws -> UsageDisplay {
    let date = Examples.calendar.date(byAdding: .day, value: tomorrow ? 1 : 0, to: Examples.now)!
    var events: [UsageEvent] = []
    for index in 0..<32 {
        let agent = Agent(.bot, "bot-\(index)", name: "助手")
        let amount = index == promote ? 5000 : 1000 - index * 10
        let model = index == replace ? "replacement" : "model-\(index)"
        events.append(UsageEvent(id: String(index), time: date, tool: .codex, agent: agent,
                                 model: model, tokens: Int64(amount), issues: [], compressed: false, stream: nil))
    }
    let source = Snapshot(events: events, coverage: [.codex: Coverage(availability: .available)])
    return UsageDisplay(statistics: try source.statistics(asOf: date, calendar: Examples.calendar), updated: date)
}

@MainActor
final class PanelFixture: NSObject {
    let window: UsagePanel
    let view: PanelContent
    let limit: CGSize
    var rebuilds = 0
    var commands: [PanelAction] = []
    var focus: PanelButton? { window.firstResponder as? PanelButton }
    var visible: NSRect { view.scroll.documentVisibleRect }

    init(artwork: NSImage? = nil, limit: CGSize = CGSize(width: 294, height: 420)) {
        self.limit = limit
        _ = NSApplication.shared
        window = UsagePanel()
        view = PanelContent(artwork: artwork ?? NSImage(size: .init(width: 40, height: 20)))
        super.init()
        window.contentView = view
        view.onResize = { [weak self] size in
            self?.window.setContentSize(size)
            self?.rebuilds += 1
        }
        view.onCommand = { [weak self] in self?.commands.append($0) }
    }

    func open(_ state: UsageDisplay) {
        view.show(limit: limit, display: state, login: .init())
        view.layoutSubtreeIfNeeded()
    }

    func button(_ id: String) throws -> PanelButton {
        try #require(view.controls.first { $0.identifier?.rawValue == id })
    }

    func select(_ id: String) throws {
        let target = try button(id)
        target.scrollToVisible(target.bounds)
        try #require(window.makeFirstResponder(target))
    }

    private var whileHeld: (() -> Void)?
    @objc private func fire() { whileHeld?() }

    /// Exercise NSButton's actual tracking loop in a hidden window. Post only
    /// to this test process, including a drag outside to cancel the gesture.
    func press(_ id: String, cancel: Bool = false, during: @escaping @MainActor () -> Void) throws {
        let target = try button(id)
        let center = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
        let end = cancel ? NSPoint(x: -20, y: center.y) : center
        func event(_ type: NSEvent.EventType, _ location: NSPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil,
                                            eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        }
        let down = try event(.leftMouseDown, center)
        let drag = try event(.leftMouseDragged, end)
        let up = try event(.leftMouseUp, end)
        try #require(!window.isVisible && target.isEnabled && down.window === window)
        var tracked = false
        whileHeld = {
            tracked = target.isHighlighted
            during()
            NSApp.postEvent(up, atStart: true)
            if cancel { NSApp.postEvent(drag, atStart: true) }
        }
        let timer = Timer(timeInterval: 0.01, target: self, selector: #selector(fire), userInfo: nil, repeats: false)
        RunLoop.main.add(timer, forMode: .eventTracking)
        defer { timer.invalidate(); whileHeld = nil }
        target.mouseDown(with: down)
        #expect(tracked)
    }
}

@MainActor
struct PanelInteractionTests {
    @Test func releaseAppliesLatestResultOnceAndRevealsPressedModel() async throws {
        try await withAppKit {
            let f = PanelFixture()
            let initial = try snapshot()
            let latest = try snapshot(promote: 25)
            f.open(initial)
            try f.select("row-25")
            let original = f.view.rows[25].id
            let old = try f.button("row-25")
            try f.press("row-25") {
                f.view.update(.init(statistics: initial.statistics, refreshing: true), login: .init())
                f.view.update(latest, login: .init(enabled: true))
                #expect(old.window === f.window && f.rebuilds == 1)
                #expect(f.view.rows[25].id == original)
            }
            #expect(f.rebuilds == 2 && f.view.login.enabled && !f.view.display.refreshing)
            #expect(f.view.rows.first?.id == original)
            #expect(try f.visible.contains(f.button("row-0").frame))
            #expect(try f.focus === f.button("row-0"))
            #expect(f.focus?.accessibilityLabel()?.contains("5,000 Token") == true)
        }
    }

    @Test func cancellationAndNoOpStillDeliverRefresh() async throws {
        try await withAppKit {
            let f = PanelFixture()
            let first = try snapshot()
            let second = try snapshot(promote: 4)
            f.open(first)
            try f.press("row-0", cancel: true) {
                f.view.update(second, login: .init())
            }
            #expect(f.view.display.today == second.today)
            try f.press("period-1") { f.view.update(first, login: .init()) }
            #expect(f.view.display.today == first.today && f.rebuilds == 3)
        }
    }

    @Test func synchronousRefreshCallbackSupersedesQueuedResult() async throws {
        try await withAppKit {
            let f = PanelFixture()
            let initial = try snapshot()
            let done = try snapshot(promote: 4)
            var busy = done
            busy.refreshing = true
            f.open(initial)
            f.view.onCommand = { [weak f] command in
                f?.commands.append(command)
                f?.view.update(busy, login: .init())
            }
            try f.press("refresh") { f.view.update(done, login: .init()) }
            #expect(f.commands == [.refresh] && f.rebuilds == 2)
            #expect(f.view.display.today == done.today && f.view.display.refreshing)
            #expect(try !f.button("refresh").isEnabled)
            f.view.update(done, login: .init())
            #expect(try f.button("refresh").isEnabled)
            try f.press("refresh") { f.view.update(busy, login: .init()) }
            #expect(f.commands == [.refresh])
            #expect(try !f.button("refresh").isEnabled)
        }
    }

    @Test func keyboardFocusFollowsModelAndVanishesWithKey() async throws {
        try await withAppKit {
            let f = PanelFixture()
            f.open(try snapshot())
            try f.select("row-24")
            let original = f.focus?.command
            f.view.update(try snapshot(promote: 24), login: .init())
            #expect(f.focus?.command == original)
            #expect(try f.focus === f.button("row-0"))
            #expect(try f.visible.contains(f.button("row-0").frame))
            let stale = try #require(f.focus)
            f.view.update(try snapshot(replace: 24), login: .init())
            #expect(f.focus == nil)
            stale.performClick(nil)
            #expect(f.view.hints.source == nil)
        }
    }

    @Test func removedModelCannotRedirectReturnOrMouseUp() async throws {
        try await withAppKit {
            let f = PanelFixture()
            f.open(try snapshot())
            try f.select("row-0")
            let replacement = try snapshot(replace: 0)
            try f.press("row-0") { f.view.update(replacement, login: .init()) }
            #expect(f.focus == nil && f.view.hints.source == nil)
            #expect(f.view.rows.first?.name == "replacement")
        }
    }

    @Test func keyboardNavigationScrollsToBothEnds() async throws {
        try await withAppKit {
            let f = PanelFixture()
            f.open(try snapshot())
            f.view.focusNext(backwards: true, rowsOnly: true)
            #expect(try f.focus === f.button("row-31"))
            #expect(try f.visible.contains(f.button("row-31").frame))
            f.view.focusNext(backwards: false, rowsOnly: true)
            #expect(try f.focus === f.button("row-0"))
            #expect(f.visible.minY == 0)
        }
    }

    @Test func manualScrollKeepsVisibleIdentityAndPartialOffset() async throws {
        try await withAppKit {
            let f = PanelFixture()
            f.open(try snapshot())
            try f.select("row-0")
            let prior = try f.button("row-14")
            f.view.scroll.contentView.scroll(to: .init(x: 0, y: prior.frame.minY + 9))
            #expect(!f.visible.intersects(try f.button("row-0").frame))
            f.view.update(try snapshot(promote: 30), login: .init())
            let moved = try f.button("row-15")
            #expect(prior.command == moved.command)
            #expect(f.visible.minY == moved.frame.minY + 9)
            #expect(f.focus?.command == .amount(f.view.rows[1].id))
        }
    }

    @Test func midnightResetsEvenWhenIntermediateLoadingIsCoalesced() async throws {
        try await withAppKit {
            let f = PanelFixture()
            f.open(try snapshot())
            try f.select("row-22")
            let next = try snapshot(tomorrow: true)
            try f.press("row-22") {
                f.view.update(.init(refreshing: true), login: .init())
                f.view.update(next, login: .init())
            }
            #expect(f.view.display.updated == next.updated)
            #expect(f.focus == nil && f.visible.minY == 0)
        }
    }

    @Test func closeAndReopenInvalidatesPendingGesture() async throws {
        try await withAppKit {
            let f = PanelFixture()
            let initial = try snapshot()
            let next = try snapshot(promote: 31)
            f.open(initial)
            try f.press("row-0") {
                f.view.update(.init(refreshing: true), login: .init())
                f.window.orderOut(nil)
            }
            #expect(f.rebuilds == 1)
            f.open(next)
            #expect(!f.view.display.refreshing && f.view.display.today == next.today)
            try f.press("row-0") {}
            #expect(f.view.rows.first?.name == "model-31")
        }
    }

    @Test func coverageAndSettingsRemainInteractiveDuringRefresh() async throws {
        try await withAppKit {
            let f = PanelFixture()
            let initial = try snapshot()
            let busy = UsageDisplay(statistics: initial.statistics, refreshing: true)
            f.open(initial)
            try f.press("coverage") { f.view.update(busy, login: .init()) }
            #expect(f.view.page == .coverage)
            #expect(try !f.button("refresh").isEnabled)
            try f.press("back") { f.view.update(initial, login: .init()) }
            #expect(f.view.page == .breakdown)
            try f.press("settings") { f.view.update(busy, login: .init()) }
            #expect(f.view.page == .settings)
            try f.press("login") { f.view.update(initial, login: .init(pendingApproval: true)) }
            #expect(f.commands == [.settings])
            try f.press("login") { f.view.update(busy, login: .init(pendingApproval: true)) }
            try f.press("quit") { f.view.update(initial, login: .init()) }
            #expect(f.commands == [.settings, .approval, .quit])
        }
    }
}
