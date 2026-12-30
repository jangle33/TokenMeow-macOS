import AppKit
import Testing
@testable import TokenMeow
@testable import TokenMeowCore

@MainActor
struct LegendTests {
    @Test func clockNeverSharesAFrameWithEmptyAndFutureKeys() async throws {
        try await withAppKit {
            let preview = NativePreviewTests()
            var pacific = Examples.calendar
            pacific.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
            for narrow in [false, true] {
                let f = try preview.fixture(width: narrow ? 294 : 368, height: narrow ? 420 : 604)
                for (date, count, expected) in [("2026-12-30T14:32:00+08:00", 24, "当前 14 时"),
                                                ("2026-03-08T03:20:00-07:00", 23, "当前 3 时"),
                                                ("2026-11-01T01:20:00-08:00", 25, "当前 1 时②")] {
                    let now = try Date(date, strategy: .iso8601)
                    let calendar = count == 24 ? Examples.calendar : pacific
                    let report = try Snapshot(events: [], coverage: [:]).statistics(asOf: now, calendar: calendar)
                    f.open(UsageDisplay(statistics: report))
                    #expect(report.hourly.count == count)
                    let current = try #require(report.hourly.first { $0.phase == .current })
                    let layout = ChartLayout(frame: f.view.metrics.chart, count: count, hourly: true)
                    for rect in [layout.summary, layout.detail.divided(atDistance: 15, from: .minYEdge).remainder] {
                        let legend = HourLegend(current: current.slot, in: rect)
                        #expect(legend.clock == expected)
                        #expect(rect.contains(legend.badge) && rect.contains(legend.future))
                        #expect(legend.badge.maxX + 12 <= legend.empty.minX && legend.empty.maxX < legend.future.minX)
                        let width = (legend.clock as NSString).size(withAttributes: [.font: Ink.font(10.5, .semibold)]).width
                        #expect(ceil(width) <= legend.badge.width)
                        if rect == layout.summary { #expect(legend.badge.minX >= rect.minX + 80) }
                    }
                }
            }
        }
    }
}
