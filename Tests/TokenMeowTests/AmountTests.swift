import AppKit
import Testing
@testable import TokenMeow
@testable import TokenMeowCore

struct AmountTests {
    @Test func thresholdsRoundingAndTrimming() {
        let cases: [(Int128, String)] = [
            (0, "0"), (1, "1"), (999, "999"), (1_000, "1K"), (1_001, "1K"),
            (1_004, "1K"), (1_005, "1.01K"), (1_095, "1.1K"), (1_995, "2K"),
            (128_400, "128.4K"), (999_984, "999.98K"), (999_985, "999.99K"),
            (999_994, "999.99K"), (999_995, "999.99K"), (999_999, "999.99K"),
            (1_000_000, "1M"), (1_000_001, "1M"), (1_004_999, "1M"), (1_005_000, "1.01M"),
            (1_077_500, "1.08M"), (1_421_000, "1.42M"), (2_930_000, "2.93M"),
            (99_984_999, "99.98M"), (99_985_000, "99.99M"), (99_994_999, "99.99M"),
            (99_995_000, "99.99M"), (99_999_999, "99.99M"),
            (100_000_000, "1亿"), (100_000_001, "1亿"), (100_499_999, "1亿"),
            (100_500_000, "1.01亿"), (107_750_000, "1.08亿"), (293_000_000, "2.93亿"),
            (999_499_999, "9.99亿"), (999_500_000, "10亿"), (1_000_000_000, "10亿")
        ]
        for (tokens, expected) in cases {
            #expect(TokenText.compact(tokens) == expected)
        }
        #expect(TokenText.compact(nil) == "—")
        #expect(TokenText.compact(.min) == "—")
        #expect(TokenText.exact(-1) == "—")
        #expect(TokenText.exact(0) == "0 Token")
        #expect(TokenText.exact(999) == "999 Token")
        #expect(TokenText.exact(1_000) == "1,000 Token")
    }

    @Test func adjacentLargeIntegersAndUpperBound() {
        let n: Int128 = 1 << 53
        for tokens in [n - 1, n, n + 1] {
            #expect(TokenText.compact(tokens) == "90071992.55亿")
        }
        #expect(TokenText.exact(n + 1) == "9,007,199,254,740,993 Token")
        #expect(TokenText.compact(9_007_199_255_499_999) == "90071992.55亿")
        #expect(TokenText.compact(9_007_199_255_500_000) == "90071992.56亿")
        #expect(TokenText.compact(Int128(Int64.max)) == "92233720368.55亿")
        for value in [Int128.max - 1, Int128.max] {
            #expect(TokenText.compact(value) == "1701411834604692317316873037158.84亿")
        }
        #expect(TokenText.exact(.max) == "170,141,183,460,469,231,731,687,303,715,884,105,727 Token")
        #expect(TokenText.exact(.max - 1).hasSuffix("105,726 Token"))
    }

    @Test func percentagesRespectSmallSharesAndTies() {
        func percent(_ a: Int128, _ b: Int128) -> String {
            TokenText.percent(.init(numerator: a, denominator: b))
        }
        #expect(percent(0, 0) == "—")
        #expect(percent(0, 1) == "0%")
        #expect(percent(1, .max) == "<0.1%")
        #expect(percent(1, 2_000) == "0.1%")
        #expect(percent(.max / 2, .max) == "50%")
        #expect(percent(.max - 1, .max) == ">99.9%")
        #expect(percent(.max, .max) == "100%")
        // Adjacent numerators just below and at a half-tenth, beyond binary64 precision.
        let scale = Int128.max / 2_000
        #expect(percent(999 * scale - 1, 2_000 * scale) == "49.9%")
        #expect(percent(999 * scale, 2_000 * scale) == "50%")
    }

    @Test func equalAbbreviationsNeverBecomeKeysOrWeights() throws {
        let base: Int64 = 1 << 53
        let events = [base, base + 1, 1].enumerated().map { index, tokens in
            UsageEvent(id: "e\(index)", time: Examples.now, tool: .codex,
                       agent: Agent(.bot, "a\(index)", name: "助手"), model: "m\(index)", tokens: tokens,
                       issues: [], compressed: false, stream: nil)
        }
        let data = try Snapshot(events: events, coverage: [:]).statistics(asOf: Examples.now, calendar: Examples.calendar)
        let value = Int128(base)
        for period in UsagePeriod.allCases {
            let rows = data[period].byModel
            try #require(rows.count == 3)
            #expect(rows.map(\.amount.tokens) == [value + 1, value, 1])
            #expect(TokenText.compact(rows[0].amount.tokens) == TokenText.compact(rows[1].amount.tokens))
            #expect(rows.allSatisfy { $0.share.denominator == value * 2 + 2 && $0.share.numerator == $0.amount.tokens })
            #expect(TokenText.percent(rows[2].share) == "<0.1%")
            #expect(rows.reduce(Int128(0)) { $0 + $1.amount.tokens } == data[period].total?.tokens)
        }
    }

    @Test @MainActor func typographyKeepsTheUnitAndFitsNarrowColumns() async throws {
        try await withAppKit {
            for (style, width, size) in [(Ink.AmountStyle.menu, 128.0, 13.0), (.hero, 266.0, 37.0),
                                        (.row, 74.0, 16.5), (.row, 72.0, 13.0)] {
                for value in [Int128(999_999), 99_999_999, 293_000_000, 1_000_000_000, .max] {
                    let amount = TokenText.compact(value)
                    let title = Ink.amountTitle(amount, width: width, size: size, style: style)
                    #expect(title.size().width <= width)
                    #expect(title.string.last == amount.last)
                    if value != .max { #expect(title.string.trimmingCharacters(in: .whitespaces) == amount) }
                    let digit = try #require(title.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
                    let unit = try #require(title.attribute(.font, at: title.length - 1, effectiveRange: nil) as? NSFont)
                    #expect(unit.pointSize < digit.pointSize && digit.pointSize >= 11)
                }
            }
        }
    }

    @Test @MainActor func exactModelValuesAndRetainedSnapshot() async throws {
        try await withAppKit {
            _ = NSApplication.shared
            let panel = PanelContent(artwork: NSImage(size: .init(width: 20, height: 10)))
            let state = UsageDisplay(statistics: try Examples.report(extra: 10), failed: true)
            let today = try #require(state.statistics?.today.total?.tokens)
            #expect(state.statusHint.contains(TokenText.exact(today)))
            #expect(state.statusHint.contains("刷新失败"))
            #expect(!UsageDisplay(failed: true).statusHint.contains("0 Token"))
            panel.show(limit: .init(width: 294, height: 420), display: state, login: .init())
            for period in UsagePeriod.allCases {
                panel.act(.period(period))
                let total = try #require(state.statistics?[period].total)
                #expect(panel.totalHint.accessibilityLabel()?.contains(TokenText.exact(total.tokens)) == true)
                let buttons = panel.controls.filter { $0.command.isListItem }
                #expect(buttons.count == panel.rows.count)
                for (button, row) in zip(buttons, panel.rows) {
                    #expect(button.command == .amount(row.id))
                    #expect(button.toolTip?.contains(TokenText.exact(row.amount.tokens)) == true)
                    #expect(button.accessibilityLabel()?.contains(TokenText.exact(row.amount.tokens)) == true)
                }
            }
            panel.update(.init(failed: true), login: .init())
            #expect(panel.totalHint.superview == nil && panel.rows.isEmpty)
        }
    }

    @Test @MainActor func trackingCancelsBeforeDelayOnExitScrollRefreshAndClose() async throws {
        try await withAppKit {
            _ = NSApplication.shared
            let window = UsagePanel()
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            let panel = PanelContent(artwork: NSImage(size: .init(width: 20, height: 10)))
            let state = UsageDisplay(statistics: try Examples.report(extra: 20))
            window.contentView = panel
            panel.onResize = { [weak window] in window?.setContentSize($0) }
            panel.show(limit: .init(width: 294, height: 420), display: state, login: .init())
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            let hints = panel.hints
            @MainActor func track(_ view: NSView, entering: Bool) throws {
                view.updateTrackingAreas()
                let area = try #require(view.trackingAreas.first { $0.owner is AmountTracking || $0.owner is PanelButton })
                let owner = try #require(area.owner as? NSResponder)
                let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
                let event = try #require(NSEvent.enterExitEvent(
                    with: entering ? .mouseEntered : .mouseExited, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, trackingNumber: 1, userData: nil))
                if entering { owner.mouseEntered(with: event) } else { owner.mouseExited(with: event) }
            }
            let row = try #require(panel.controls.first { $0.identifier?.rawValue == "row-0" })
            try track(panel.totalHint, entering: true)
            #expect(hints.source === panel.totalHint)
            try track(row, entering: true)
            try track(panel.totalHint, entering: false)
            #expect(hints.source === row)
            try track(row, entering: false)
            #expect(hints.source == nil)
            try track(row, entering: true)
            panel.scroll.contentView.scroll(to: NSPoint(x: 0, y: 200))
            #expect(hints.source == nil)
            try track(panel.totalHint, entering: true)
            panel.update(state, login: .init())
            #expect(hints.source == nil)
            panel.focusNext(backwards: false, rowsOnly: true)
            #expect(hints.source === window.firstResponder)
            panel.focusNext(backwards: true, rowsOnly: false)
            #expect(hints.source == nil)
            try track(panel.totalHint, entering: true)
            window.orderOut(nil)
            #expect(hints.source == nil && hints.popup == nil)
        }
    }

    @Test @MainActor func popupStaysOnSourceScreenAndClearOfTarget() async throws {
        try await withAppKit {
            for x: CGFloat in [-1440, 0, 1680] {
                for width: CGFloat in [308, 1440] {
                    let safe = CGRect(x: x, y: -350, width: width, height: 460)
                    for center in [safe.minX + 32, safe.midX, safe.maxX - 32] {
                        for top in [safe.minY + 32, safe.midY, safe.maxY, safe.maxY + 32] {
                            let source = CGRect(x: center - 32, y: top - 30, width: 64, height: 30)
                            let size = CGSize(width: 258, height: 86)
                            let panel = CGRect(x: center - 147, y: safe.minY, width: 294, height: safe.height)
                            for outer in [nil, panel] {
                                let rect = try #require(AmountHints.placement(size, near: source, in: safe, panel: outer))
                                #expect(safe.contains(rect) && !rect.intersects(source))
                            }
                        }
                    }
                }
            }
        }
    }
}
