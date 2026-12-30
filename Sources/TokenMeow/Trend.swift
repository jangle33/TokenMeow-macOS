import AppKit
import TokenMeowCore

struct ChartLayout {
    let frame: CGRect
    let count: Int

    var hourly = false
    var hasHeading: Bool { hourly || frame.height >= 95 }
    var headingHeight: CGFloat { hasHeading ? (hourly && frame.height < 75 ? 18 : 22) : 0 }
    var axisHeight: CGFloat { hourly ? 15 : 20 }
    var plot: CGRect {
        let y = frame.minY + headingHeight
        return CGRect(x: frame.minX, y: y, width: frame.width, height: frame.maxY - y - axisHeight)
    }

    // Round consecutive boundaries, never individual widths. Even the space
    // between two very short bars belongs to one of their date buttons.
    func column(_ index: Int) -> CGRect {
        func edge(_ i: Int) -> CGFloat {
            frame.minX + (frame.width * CGFloat(i) / CGFloat(count)).rounded()
        }
        return CGRect(x: edge(index), y: plot.minY, width: edge(index + 1) - edge(index),
                      height: frame.maxY - plot.minY)
    }

    var summary: CGRect { CGRect(x: frame.minX, y: frame.maxY + 2, width: frame.width, height: 28) }
    var detail: CGRect { summary.divided(atDistance: 94, from: .maxXEdge).remainder }
    var back: CGRect { summary.divided(atDistance: 80, from: .maxXEdge).slice }
}

extension PanelContent {
    func makeTrend(_ report: PeriodReport) {
        if period == .today, let hours = display.statistics?.hourly {
            return makeHourlyTrend(hours, report)
        }
        let layout = ChartLayout(frame: metrics.chart, count: report.daily.count)
        let peak = report.daily.compactMap(\.total?.tokens).max()
        for (i, usage) in report.daily.enumerated() {
            let day = LocalDay(usage.start, in: report.calendar)
            let selected = selectedDay == day
            let frame = layout.column(i)
            let height = layout.plot.height
            let amount = usage.total?.tokens
            let item = button("day-\(i)", usage.hint(in: report.calendar), frame: frame, action: .day(day)) { rect in
                let width = min(22, rect.width - 2)
                let x = (rect.width - width) / 2
                if selected {
                    Ink.round(CGRect(x: 0, y: 0, width: rect.width, height: height + 2), 4, Ink.selection)
                }
                if let amount, let peak {
                    let h = max(4, ((height - 5) * CGFloat(Double(amount) / Double(peak))).rounded())
                    let bar = CGRect(x: x, y: height - h, width: width, height: h)
                    Ink.round(bar, min(4, h / 2, width / 2), selected ? Ink.activeBar : Ink.bar)
                } else {
                    let mark = min(10, width)
                    Ink.round(CGRect(x: (rect.width - mark) / 2, y: height - 3, width: mark, height: 2),
                              1, selected ? Ink.activeBar : Ink.secondary)
                }
                if selected {
                    Ink.round(CGRect(x: (rect.width - 6) / 2, y: 0, width: 6, height: 3), 1.5, Ink.activeBar)
                }
            }
            item.setAccessibilityValue(selected ? 1 : 0)
            item.setAccessibilityHelp(selected ? "已选中，再按一次返回全期" : "查看当日模型用量")
        }
        guard let selection else { return }
        makeSelection(layout, hint: selection.hint(in: report.calendar), title: "返回全期")
    }

    func makeSelection(_ layout: ChartLayout, hint: String, title: String) {
        selectionHint.frame = layout.detail
        selectionTracking.text = hint
        selectionHint.setAccessibilityElement(true)
        selectionHint.setAccessibilityRole(.staticText)
        selectionHint.setAccessibilityLabel(selectionTracking.text)
        addSubview(selectionHint)
        button("whole-period", title, frame: layout.back, action: .wholePeriod) { rect in
            Ink.round(rect.insetBy(dx: 0, dy: 2), 8, Ink.tint)
            Ink.symbol("arrow.uturn.backward", in: CGRect(x: 4, y: 0, width: 18, height: rect.height),
                       size: 10, color: Ink.number)
            Ink.label(title, rect.insetBy(dx: 2, dy: 0).offsetBy(dx: 8, dy: 0), 12, .semibold, Ink.number, .center)
        }
    }

    func drawTrend(_ report: PeriodReport) {
        if period == .today, let hours = display.statistics?.hourly {
            return drawHourlyTrend(hours, report)
        }
        let layout = ChartLayout(frame: metrics.chart, count: report.daily.count)
        let plot = layout.plot
        if layout.hasHeading {
            let heading = CGRect(x: plot.minX, y: layout.frame.minY, width: plot.width, height: 18)
            Ink.label("每日用量", heading, 12.5, .semibold)
            let note = report.observedDays.count < report.daily.count ? "— 无记录" : "单位 · Token"
            Ink.label(note, heading, 11, .medium, Ink.secondary, .right)
        }
        for y in [plot.midY, plot.maxY] {
            Ink.round(CGRect(x: plot.minX, y: floor(y), width: plot.width, height: 1), 0, Ink.line)
        }
        // Draw ticks outside the clipped buttons. Month labels span several
        // columns, but each column remains a separate native hit target.
        let ticks = period == .last7Days ? Array(report.daily.indices) : [0, 6, 12, 17, 23, 29]
        for i in ticks {
            let usage = report.daily[i]
            let day = LocalDay(usage.start, in: report.calendar)
            let width: CGFloat = min(38, period == .last7Days ? floor(plot.width / 7) : 38)
            let x = min(plot.maxX - width, max(plot.minX, floor(layout.column(i).midX - width / 2)))
            let label = CGRect(x: x, y: plot.maxY + 2, width: width, height: 18)
            if period == .last30Days {
                let mark = CGRect(x: floor(layout.column(i).midX), y: plot.maxY + 1, width: 1, height: 3)
                Ink.round(mark, 0, Ink.secondary)
            }
            let active = day == selectedDay
            Ink.label(day.tick, label, 11, active ? .bold : .medium, active ? Ink.number : Ink.secondary, .center)
        }
        if let selection, let selectedDay {
            let (date, value) = layout.detail.divided(atDistance: 82, from: .minXEdge)
            Ink.label(selectedDay.short, date, 13, .semibold)
            if let amount = selection.total {
                Ink.amount(TokenText.compact(amount.tokens), in: value, size: 16)
            } else {
                Ink.label("无记录", value, 13, .medium, Ink.secondary, .right)
            }
        } else {
            Ink.label("全期模型用量", layout.summary, 13, .semibold)
            let gaps = report.observedDays.count < report.daily.count
            let guide = !layout.hasHeading && gaps ? "— 无记录 · 点选看明细" : "点选日期查看明细"
            Ink.label(guide, layout.summary, 11.5, .medium, Ink.secondary, .right)
        }
    }
}
