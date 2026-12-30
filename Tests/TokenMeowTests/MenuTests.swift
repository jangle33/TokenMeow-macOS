import AppKit
import Testing
import TokenMeowCore
@testable import TokenMeow

struct MenuTests {
    @Test func statusAlwaysUsesToday() throws {
        let stats = try Examples.report()
        let display = UsageDisplay(statistics: stats, updated: Examples.now)
        #expect(display.today == "128.4K")
        #expect(display.statusHint.contains("128,400 Token"))
        #expect(display.updateLabel == "14:32 更新")
        #expect(stats.last7Days.dateLabel == "12 月 24 日 – 12 月 30 日 · Token")
        #expect(TokenText.compact(stats.last30Days.total?.tokens) == "2.93M")
        #expect(TokenText.compact(293_000_000) == "2.93亿")
        #expect(!TokenText.compact(.max).isEmpty)
        #expect(TokenText.exact(1_000_004) == "1,000,004 Token")
        #expect(UsageDisplay(refreshing: true).today == "…")
        #expect(UsageDisplay(failed: true).today == "—")
        #expect(UsageDisplay(statistics: try Examples.report(empty: true)).today == "—")
        #expect(UsageDisplay(statistics: try Examples.report(partial: true)).today == "108.6K")
    }

    @Test func modelTotalsAndCoverage() throws {
        let stats = try Examples.report()
        for period in UsagePeriod.allCases {
            let models = stats[period].byModel
            #expect(Set(models.map(\.name)) == ["GPT-5.4", "GPT-5.4 mini", "Sonnet 4.6"])
            #expect(models.map(\.amount.tokens).reduce(0, +) == stats[period].total?.tokens)
        }
        #expect(stats.today.byModel[0].amount.tokens == 57_400)
        #expect(TokenText.percent(stats.today.byModel[0].share) == "44.7%")
        let partial = try Examples.report(partial: true)
        #expect(partial.today.observedDays.count == 1)
        #expect(partial.today.coverageHint == "来源不全")
        #expect(stats.today.coverageHint == nil)
    }

    @Test @MainActor func nativePanelCommandsAndLimits() async throws {
        try await withAppKit {
            _ = NSApplication.shared
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
            let image = try #require(NSImage(contentsOf: root.appendingPathComponent("Assets/OrangeNap.png")))
            let panel = PanelContent(artwork: image)
            let display = UsageDisplay(statistics: try Examples.report(extra: 100), updated: Examples.now)
            var commands: [PanelAction] = []
            panel.onCommand = { commands.append($0) }
            @MainActor func click(_ name: String) throws {
                let button = try #require(panel.controls.first { $0.identifier?.rawValue == name })
                let action = try #require(button.action)
                #expect(button.sendAction(action, to: button.target))
            }
            panel.show(limit: .init(width: 294, height: 420), display: display, login: .init())
            #expect(panel.frame.width == 294 && panel.frame.height <= 420)
            #expect(panel.scroll.documentView!.frame.height == panel.metrics.row * 103)
            #expect(panel.rows.count == 103)
            #expect(panel.controls.first { $0.identifier?.rawValue == "row-0" }?.toolTip?.contains("57,400 Token") == true)
            try click("row-102")
            #expect(panel.rows.count == 103)
            try click("period-7")
            #expect(panel.period == .last7Days)
            try click("period-30")
            #expect(panel.period == .last30Days)
            #expect(!panel.controls.contains { $0.identifier?.rawValue.hasPrefix("tab-") == true })
            try click("coverage")
            #expect(panel.page == .coverage)
            try click("back")
            try click("refresh")
            #expect(commands.count == 1)
            panel.update(.init(refreshing: true), login: .init())
            #expect(panel.controls.first { $0.identifier?.rawValue == "refresh" }?.isEnabled == false)
            #expect(panel.rows.isEmpty)
            panel.update(.init(failed: true), login: .init(pendingApproval: true))
            try click("settings")
            #expect(panel.page == .settings)
            #expect(panel.controls.first { $0.identifier?.rawValue == "login" }?.toolTip?.contains("允许") == true)
            try click("login")
            guard case .approval = commands.last else { Issue.record("Expected an approval action"); return }
            panel.update(display, login: .init(unavailable: true))
            #expect(panel.controls.first { $0.identifier?.rawValue == "login" }?.isEnabled == false)
            #expect(Ink.menuCat().isTemplate)
        }
    }
}
