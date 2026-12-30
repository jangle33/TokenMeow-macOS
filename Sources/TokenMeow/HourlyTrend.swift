import AppKit
import TokenMeowCore

extension HourSlot {
    private var marker: String { occurrence.map { $0 == 1 ? "①" : "②" } ?? "" }

    // Express both ends in this slot's offset. The first 01:00 at a fall
    // transition ends at 02:00 in its own offset, not at the second 01:00.
    var intervalLabel: String {
        let end = hour * 60 + minute + Int(range.upperBound.timeIntervalSince(range.lowerBound)) / 60
        return String(format: "%02d:%02d–%02d:%02d", hour, minute, end / 60, end % 60) + marker
    }

    var localLabel: String {
        guard let occurrence else { return intervalLabel }
        let offset = String(format: "%@%02d:%02d", utcOffset < 0 ? "−" : "+",
                            abs(utcOffset) / 3600, abs(utcOffset) / 60 % 60)
        return "\(intervalLabel) · 第 \(occurrence) 段 UTC\(offset)"
    }

    var tick: String { occurrence == nil ? String(format: "%02d", hour) : marker }
}

private extension PeriodState {
    var hourNote: String? {
        switch self {
        case .partial: "部分覆盖"
        case .cachedOnly: "仅缓存"
        case .unavailable: "来源不可用"
        case .observed, .empty: nil
        }
    }
}

extension HourUsage {
    var summaryLabel: String {
        phase == .current ? String(format: "%02d:%02d", slot.hour, slot.minute) +
            (slot.occurrence == nil ? "" : slot.tick) + " 至今" : slot.intervalLabel
    }

    var emptyLabel: String { phase == .future ? "尚未开始" : "无记录" }

    func hint(_ report: PeriodReport) -> String {
        let amount = total.map { TokenText.exact($0.tokens) } ?? emptyLabel
        var parts = [slot.localLabel]
        if phase == .current {
            let time = report.localEnd
            parts.append(String(format: "进行中 · 截至 %02d:%02d", time.hour ?? 0, time.minute ?? 0))
        }
        if isPeak { parts.append("高峰") }
        if let note = state?.hourNote { parts.append(note) }
        return amount + "\n" + parts.joined(separator: " · ")
    }
}

// The clock badge is independent of both chart symbols, including when the
// current interval has no samples or is the second occurrence of an hour.
struct HourLegend {
    let clock: String
    let badge: CGRect
    let empty: CGRect
    let future: CGRect

    init(current: HourSlot, in row: CGRect) {
        let suffix = current.occurrence == nil ? "" : current.tick
        clock = "当前 \(current.hour) 时" + suffix
        let width = min(row.width, 172)
        let x = row.maxX - width
        let height = min(row.height, 18)
        badge = CGRect(x: x, y: floor(row.midY - height / 2), width: width - 108, height: height)
        empty = CGRect(x: row.maxX - 96, y: row.minY, width: 47, height: row.height)
        future = CGRect(x: row.maxX - 42, y: row.minY, width: 42, height: row.height)
    }

    @MainActor func draw() {
        Ink.round(badge, 5, Ink.selection)
        Ink.label(clock, badge, 10.5, .semibold, Ink.number, .center)
        Ink.round(CGRect(x: empty.minX, y: floor(empty.midY) - 1, width: 7, height: 2), 1, Ink.secondary)
        Ink.label("无记录", empty, 10.5, .medium, Ink.secondary, .right)
        Ink.round(CGRect(x: future.minX, y: floor(future.midY) - 1, width: 3, height: 3), 1.5, Ink.secondary)
        Ink.label("未开始", future, 10.5, .medium, Ink.secondary, .right)
    }
}

extension PanelContent {
    func makeHourlyTrend(_ hours: [HourUsage], _ report: PeriodReport) {
        let layout = ChartLayout(frame: metrics.chart, count: hours.count, hourly: true)
        let peaks = hours.filter(\.isPeak)
        let peak = peaks.first?.total?.tokens
        let height = layout.plot.height
        for (i, hour) in hours.enumerated() {
            let slot = hour.slot
            let selected = selectedHour == slot
            let item = button("hour-\(i)", hour.hint(report), frame: layout.column(i), action: .hour(slot)) { rect in
                let width = rect.width - 3
                if selected || hour.phase == .current {
                    Ink.round(CGRect(x: 0, y: 0, width: rect.width, height: height + 1),
                              4, selected ? Ink.selection : Ink.tint)
                }
                if let amount = hour.total?.tokens, let peak {
                    let h = max(3, ((height - 5) * CGFloat(Double(amount) / Double(peak))).rounded())
                    let bar = CGRect(x: 1.5, y: height - h, width: width, height: h)
                    let color = hour.isPeak ? Ink.activeBar : Ink.bar
                    Ink.round(bar, min(3, h / 2), color)
                    if hour.state == .partial || hour.state == .cachedOnly {
                        // Keep coverage visible even when only one hour is affected.
                        let stripes = NSBezierPath()
                        for y in stride(from: bar.minY, to: bar.maxY + width, by: 6) {
                            stripes.move(to: CGPoint(x: bar.minX, y: y))
                            stripes.line(to: CGPoint(x: bar.maxX, y: y - width))
                        }
                        NSGraphicsContext.saveGraphicsState()
                        NSBezierPath(roundedRect: bar, xRadius: 3, yRadius: 3).addClip()
                        Ink.paper.withAlphaComponent(0.45).setStroke()
                        stripes.stroke()
                        NSGraphicsContext.restoreGraphicsState()
                    }
                } else if hour.phase == .future {
                    Ink.round(CGRect(x: rect.midX - 1.5, y: height - 4, width: 3, height: 3), 1.5, Ink.secondary)
                } else {
                    Ink.round(CGRect(x: 2, y: height - 3, width: rect.width - 4, height: 2), 1, Ink.secondary)
                }
                if selected {
                    Ink.round(CGRect(x: rect.midX - 3, y: 0, width: 6, height: 3), 1.5, Ink.activeBar)
                }
            }
            item.setAccessibilityValue(selected ? 1 : 0)
            item.setAccessibilityHelp(selected ? "已选中，再按一次返回今日" : "查看该时段的模型用量")
        }
        if let first = peaks.first, let peak {
            // Repeated presses visit all ties in chronological order.
            let next = peaks.firstIndex { $0.slot == selectedHour }.map { ($0 + 1) % peaks.count } ?? 0
            let target = peaks[next].slot
            let label = "高峰 " + peaks.map(\.slot.localLabel).joined(separator: "、") + " · " + TokenText.exact(peak)
            let width = min(184, layout.frame.width - 102)
            let frame = CGRect(x: layout.frame.maxX - width, y: layout.frame.minY,
                               width: width, height: layout.headingHeight - 1)
            let text: String
            if peaks.count == 1 {
                text = "高峰 " + first.summaryLabel
            } else if peaks.count == 2 && peaks.allSatisfy({ $0.slot.occurrence == nil && $0.slot.minute == 0 }) {
                text = "并列高峰 " + peaks.map(\.slot.tick).joined(separator: "、") + " 时"
            } else {
                text = "并列高峰 · \(peaks.count) 个时段"
            }
            let item = button("hour-peak", label, frame: frame, action: .peak(target)) { rect in
                Ink.round(rect, 8, Ink.tint)
                let (title, value) = rect.insetBy(dx: 7, dy: 0).divided(atDistance: 110, from: .minXEdge)
                Ink.label(text, title, 11, .semibold, Ink.number)
                Ink.amount(TokenText.compact(peak), in: value, size: 12)
            }
            item.setAccessibilityHelp("查看高峰时段 " + target.localLabel)
        }
        if let hourSelection {
            makeSelection(layout, hint: hourSelection.hint(report), title: "返回今日")
        }
    }

    func drawHourlyTrend(_ hours: [HourUsage], _ report: PeriodReport) {
        let layout = ChartLayout(frame: metrics.chart, count: hours.count, hourly: true)
        let plot = layout.plot
        let heading = CGRect(x: plot.minX, y: layout.frame.minY, width: plot.width, height: layout.headingHeight - 1)
        Ink.label("每小时", heading, 12.5, .semibold)
        if let note = report.state.hourNote {
            Ink.label(note, heading.offsetBy(dx: 45, dy: 0), 11, .medium, Ink.secondary)
        }
        if report.total == nil { Ink.label("暂无高峰", heading, 11, .medium, Ink.secondary, .right) }
        for y in [plot.midY, plot.maxY] {
            Ink.round(CGRect(x: plot.minX, y: floor(y), width: plot.width, height: 1), 0, Ink.line)
        }
        for (i, hour) in hours.enumerated() {
            let column = layout.column(i)
            let current = hour.phase == .current
            let repeated = hour.slot.occurrence != nil
            // Reserve adjacent ticks for the repeated pair and the current hour.
            let neighbor = [i - 1, i + 1].contains { j in
                hours.indices.contains(j) && (hours[j].slot.occurrence != nil || hours[j].phase == .current)
            }
            guard repeated || current || !neighbor && (hour.slot.hour.isMultiple(of: 4) || i == hours.count - 1)
            else { continue }
            let width: CGFloat = repeated ? 13 : 18
            let x = min(plot.maxX - width, max(plot.minX, column.midX - width / 2))
            let tick = CGRect(x: x, y: plot.maxY + 1, width: width, height: layout.axisHeight)
            if current { Ink.round(tick, 5, Ink.selection) }
            Ink.label(hour.slot.tick, tick, 10.5, current ? .bold : .medium, current ? Ink.number : Ink.secondary, .center)
        }
        if let hourSelection {
            let (detail, guide) = layout.detail.divided(atDistance: 15, from: .minYEdge)
            let (time, value) = detail.divided(atDistance: 96, from: .minXEdge)
            Ink.label(hourSelection.summaryLabel, time, 12.5, .semibold)
            if let amount = hourSelection.total {
                Ink.amount(TokenText.compact(amount.tokens), in: value, size: 13)
            } else {
                Ink.label(hourSelection.emptyLabel, value, 12, .medium, Ink.secondary, .right)
            }
            if let current = hours.first(where: { $0.phase == .current }) {
                HourLegend(current: current.slot, in: guide).draw()
            }
        } else {
            Ink.label("今日模型用量", layout.summary, 13, .semibold)
            if let current = hours.first(where: { $0.phase == .current }) {
                HourLegend(current: current.slot, in: layout.summary).draw()
            }
        }
    }
}
