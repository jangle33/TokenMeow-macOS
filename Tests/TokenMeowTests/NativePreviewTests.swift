import AppKit
import Testing
@testable import TokenMeowCore
@testable import TokenMeow

// The optional export reads only our AppKit view tree, never the screen.
@MainActor
struct NativePreviewTests {
    func fixture(width: CGFloat = 368, height: CGFloat = 604) throws -> PanelFixture {
        _ = NSApplication.shared
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let image = try #require(NSImage(contentsOf: root.appendingPathComponent("Assets/OrangeNap.png")))
        return PanelFixture(artwork: image, limit: CGSize(width: width, height: height))
    }

    func capture(_ view: NSView, _ name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["TOKENMEOW_PREVIEWS"] else { return }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: dir.appendingPathComponent(name + ".png"), options: .atomic)
    }

    @Test func modelListsAndEmptyWindows() async throws {
        try await withAppKit {
            let f = try fixture()
            let inputs: [(Int, Agent, String?, Int64)] = [
                (0, Agent(.bot, "a"), "Atlas", 51_200),
                (0, Agent(.worker, "b"), "Atlas", 32_400),
                (0, Agent(.claude), "Luna", 25_000),
                (0, Agent(.unknown), nil, 1_400),
                (1, Agent(.bot, "a"), "Luna", 150_000),
                (7, Agent(.bot, "a"), "Atlas", 1_000_000)
            ]
            let events = inputs.enumerated().map { index, input in
                let (ago, agent, model, amount) = input
                let date = Examples.calendar.date(byAdding: .day, value: -ago, to: Examples.now)!
                return UsageEvent(id: String(index), time: date, tool: agent.kind == .claude ? .claudeCode : .codex,
                                  agent: agent, model: model, tokens: amount, issues: [], compressed: false, stream: nil)
            }
            let stats = try Snapshot(events: events, coverage: [:]).statistics(asOf: Examples.now, calendar: Examples.calendar)
            let expected: [(UsagePeriod, Int128, [Int128])] = [
                (.today, 110_000, [83_600, 25_000, 1_400]),
                (.last7Days, 260_000, [83_600, 175_000, 1_400]),
                (.last30Days, 1_260_000, [1_083_600, 175_000, 1_400])
            ]
            let empty = try Examples.report(empty: true)
            f.open(.init(statistics: stats, updated: Examples.now))
            for (period, total, amounts) in expected {
                f.view.update(.init(statistics: stats, updated: Examples.now), login: .init())
                try f.button("period-\(period.rawValue)").performClick(nil)
                #expect(f.view.period == period && f.view.display.today == "110K")
                #expect(f.view.rows.count == 3)
                #expect(f.view.rows.map(\.amount.tokens).reduce(0, +) == total)
                #expect(f.view.totalHint.accessibilityLabel()?.contains(TokenText.exact(total)) == true)
                for (name, amount) in zip(["Atlas", "Luna", "未知模型"], amounts) {
                    let i = try #require(f.view.rows.firstIndex { $0.name == name })
                    let share = UsageShare(numerator: amount, denominator: total)
                    #expect(f.view.rows[i].share == share)
                    let button = try f.button("row-\(i)")
                    #expect(button.title.contains(TokenText.exact(amount)))
                    #expect(button.title.contains(TokenText.percent(share)))
                    #expect(button.accessibilityLabel()?.contains(name) == true)
                }
                try capture(f.view, "models-\(period.rawValue)")
                f.view.update(.init(statistics: empty, updated: Examples.now), login: .init())
                #expect(f.view.rows.isEmpty && f.view.totalHint.superview == nil)
                #expect(f.view.scroll.documentView?.subviews.first?.accessibilityLabel()?.contains("没有用量记录") == true)
                try capture(f.view, "empty-\(period.rawValue)")
            }
        }
    }
}

extension NativePreviewTests {
    // Preserve the actual relative window positions using only the two
    // AppKit views. No recording permission, desktop pixels or live inputs.
    func captureHover(_ f: PanelFixture, _ name: String) throws {
        let popup = try #require(f.view.hints.popup)
        let hint = try #require(popup.contentView)
        #expect(popup.ignoresMouseEvents && popup.isVisible)
        guard let path = ProcessInfo.processInfo.environment["TOKENMEOW_PREVIEWS"] else { return }
        let bounds = f.window.frame.union(popup.frame)
        let image = NSImage(size: bounds.size)
        image.lockFocus()
        do {
            defer { image.unlockFocus() }
            for view in [f.view, hint] {
                let frame = try #require(view.window?.frame)
                view.layoutSubtreeIfNeeded()
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                bitmap.draw(in: frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY))
            }
        }
        let tiff = try #require(image.tiffRepresentation)
        let rep = try #require(NSBitmapImageRep(data: tiff))
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"), options: .atomic)
    }

    @Test func nativeChartAndSelectionSequence() async throws {
        try await withAppKit {
            let state = try Examples.trend()
            let f = try fixture()
            f.view.appearance = NSAppearance(named: .aqua)
            f.open(state)
            f.showTransparent()
            defer { f.window.orderOut(nil) }
            try capture(f.view, "01-today")
            for period in [UsagePeriod.last7Days, .last30Days] {
                let prefix = period == .last7Days ? "02-week" : "03-month"
                let target = period.rawValue - 2
                try f.button("period-\(period.rawValue)").performClick(nil)
                let rows = f.view.rows
                #expect(rows.count == 3)
                try capture(f.view, prefix)
                try f.hover(target)
                #expect(f.view.hints.popup?.contentView?.accessibilityLabel() == "184,700 Token\n2027 年 1 月 4 日")
                try captureHover(f, prefix + "-hover")
                try f.button("day-\(target)").performClick(nil)
                #expect(f.view.rows.map(\.amount.tokens) == [110_820, 73_880])
                try capture(f.view, prefix + "-selected")
                try f.hover(period.rawValue - 4)
                #expect(f.view.hints.popup?.contentView?.accessibilityLabel() == "无记录\n2027 年 1 月 2 日")
                try captureHover(f, prefix + "-hover-gap")
                try f.button("day-\(period.rawValue - 4)").performClick(nil)
                #expect(f.view.rows.isEmpty)
                try capture(f.view, prefix + "-gap")
                try f.button("whole-period").performClick(nil)
                #expect(f.view.rows == rows && f.view.selection == nil)
                try capture(f.view, prefix + "-returned")
            }
            let narrow = try fixture(width: 294, height: 420)
            narrow.view.appearance = NSAppearance(named: .darkAqua)
            narrow.open(state)
            narrow.view.act(.period(.last30Days))
            try capture(narrow.view, "04-month-narrow-dark")
            try narrow.press("day-0") {}
            #expect(narrow.view.selectedDay?.tick == "12/7")
            try capture(narrow.view, "04-month-narrow-dark-first")
            try narrow.press("day-29") {}
            #expect(narrow.view.selectedDay?.tick == "1/5")
            try capture(narrow.view, "04-month-narrow-dark-last")
        }
    }
}
