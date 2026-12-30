import AppKit
import TokenMeowCore

enum PanelAction: Equatable {
    case period(UsagePeriod), day(LocalDay), hour(HourSlot), peak(HourSlot), wholePeriod, amount(ModelKey)
    case coverage, settings, back, refresh, catOnly, motion, login, approval, quit, reminderToggle, reminderSave
    case reminderUnit(ReminderUnit), reminderPreset(Int), permission(ReminderStatus.PermissionAction)

    var isDay: Bool {
        if case .day = self { return true }
        return false
    }

    var isChartColumn: Bool {
        if case .hour = self { return true }
        return isDay
    }

    var hasHint: Bool { isChartColumn || isListItem }

    var isListItem: Bool {
        if case .amount = self { return true }
        return false
    }
}

enum Page { case breakdown, coverage, settings }

struct Metrics {
    let width: CGFloat
    let heightLimit: CGFloat
    private let preferredCatWidth: CGFloat
    let inset: CGFloat
    let numberSize: CGFloat

    init(limit: CGSize) {
        width = min(368, limit.width)
        heightLimit = min(604, limit.height)
        let small = heightLimit < 500
        inset = width < 330 ? 14 : 20
        preferredCatWidth = min(width * 0.64, heightLimit < 330 ? 0 : heightLimit < 380 ? 78 : small ? 124 : 228)
        numberSize = heightLimit < 330 ? 30 : small ? 37 : 49
    }

    private var captionHeight: CGFloat {
        let caption: CGFloat = heightLimit < 330 ? 24 : 34
        let height = showsComparison ? max(46, caption + (heightLimit < 500 ? 17 : 22)) : caption
        return height + (showsReminder ? 23 : 0)
    }
    private var chartOffset: CGFloat { heightLimit < 500 ? 40 : 46 }
    private var minimumChart: CGFloat { showsComparison ? 51 : 36 }
    private var listReserve: CGFloat {
        let rows: CGFloat = heightLimit >= 568 ? 3 : heightLimit >= 408 ? 2 : 1
        let expandedRows: CGFloat = showsComparison && rows == 3 ? 2 : 1
        return max(row * rows, expandedRows * row + detailHeight)
    }
    var catWidth: CGFloat {
        guard showsTrend && (showsComparison || showsReminder || detailHeight > 0) else { return preferredCatWidth }
        // Preserve the hourly heading and the expanded model on short screens.
        let plot = showsComparison ? (heightLimit < 500 ? (showsReminder ? 57 : 70) : 76) : minimumChart
        let list = showsComparison ? listReserve : row + detailHeight
        let fixed = ceil(6 + numberSize * 0.85) + captionHeight + chartOffset + plot + 46 + footer
        return min(preferredCatWidth, max(showsReminder ? 62 : 0, 2 * (heightLimit - fixed - list)))
    }
    var cat: CGRect {
        CGRect(x: (width - catWidth) / 2, y: 6, width: catWidth, height: catWidth / 2)
    }
    var number: CGRect {
        CGRect(x: inset, y: cat.maxY - numberSize * 0.15, width: width - 2 * inset, height: numberSize)
    }
    var showsComparison = false
    var showsReminder = false
    var periodsY: CGFloat { ceil(number.maxY + captionHeight) }
    var showsTrend = false
    var detailHeight: CGFloat = 0
    var chart: CGRect {
        let top = periodsY + chartOffset
        let height = min(126, max(minimumChart, heightLimit - top - footer - listReserve - 46))
        return CGRect(x: inset, y: top, width: width - 2 * inset, height: height)
    }
    var barY: CGFloat { showsTrend ? chart.maxY + 34 : periodsY + 49 }
    var listY: CGFloat { barY + 12 }
    let footer: CGFloat = 44
    let row: CGFloat = 44
}

/// Content and controls shared by the regular app and native view tests.
final class PanelContent: FlippedView {
    var onCommand: ((PanelAction) -> Void)?
    var onReminder: ((ReminderSettings) -> Void)?
    var onRequestPermission: (() -> Void)?
    var openNotificationSettings: (() -> Bool)?
    private(set) var notificationLinkFailed = false
    lazy var reminderEditor: ReminderEditor = {
        let editor = ReminderEditor()
        editor.onSave = { [weak self] in self?.act(.reminderSave) }
        return editor
    }()
    let reminderBanner = NSTextField(labelWithString: "")
    var onResize: ((CGSize) -> Void)?
    private(set) var page = Page.breakdown
    private(set) var period = UsagePeriod.today
    private(set) var selectedDay: LocalDay?
    private(set) var selection: DayUsage?
    private(set) var selectedHour: HourSlot?
    private(set) var hourSelection: HourUsage?
    let selectionHint = NSView()
    lazy var selectionTracking = AmountTracking(selectionHint, hints: hints)
    private(set) var controls: [PanelButton] = []
    private(set) var rows: [ModelUsage] = []
    private(set) var expandedModel: ModelKey?
    private(set) var display = UsageDisplay()
    private(set) var metrics = Metrics(limit: .init(width: 368, height: 604))
    private let artwork: NSImage
    var catOnly = false
    var motionEnabled = true
    var reducedMotion = false
    private var catFrame = CatFrame(pose: .resting)

    func showCat(_ frame: CatFrame) {
        guard catFrame != frame else { return }
        catFrame = frame
        // Keep the current beat for a late open without invalidating a hidden panel.
        if page == .breakdown, window?.isVisible == true { setNeedsDisplay(metrics.cat) }
    }
    private let document = FlippedView()
    let scroll = NSScrollView()
    private(set) var login = LoginInfo()
    let hints = AmountHints()
    let totalHint = NSView()
    let comparisonLabel = NSTextField(labelWithString: "")
    private lazy var totalTracking = AmountTracking(totalHint, hints: hints)
    private let barHint = NSView()
    private var report: PeriodReport? { display.statistics?[period] }
    private var tracking: PanelButton?
    private var pending: (display: UsageDisplay, login: LoginInfo)?
    private var sendingCommand = false

    init(artwork: NSImage) {
        self.artwork = artwork
        super.init(frame: .zero)
        totalHint.clipsToBounds = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = document
        addSubview(scroll)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                               name: NSScrollView.willStartLiveScrollNotification, object: scroll)
    }

    @objc private func scrolled(_ notification: Notification) { hints.dismiss() }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(limit: CGSize, display: UsageDisplay, login: LoginInfo) {
        dismiss()
        metrics = Metrics(limit: limit)
        selectedDay = nil
        selectedHour = nil
        expandedModel = nil
        install(display, login: login)
        page = .breakdown
        rebuild(reset: true)
    }

    // The controller always retains the latest display, even with the panel
    // closed. An old mouse-up must not act on a subsequently reopened panel.
    func dismiss() {
        hints.dismiss()
        tracking = nil
        pending = nil
    }

    func beginTracking(_ button: PanelButton) -> Bool {
        guard tracking == nil, button.isDescendant(of: self) else { return false }
        hints.dismiss()
        tracking = button
        return true
    }

    func endTracking(_ button: PanelButton, activated: Bool) {
        guard tracking === button else { return }
        tracking = nil
        apply(activated && stillValid(button.command) ? button.command : nil)
    }

    private func sameDay(_ next: UsageDisplay) -> Bool {
        let before = display.statistics?.today
        let after = next.statistics?.today
        return before?.start == after?.start && before?.calendar == after?.calendar
    }

    private func stillValid(_ command: PanelAction) -> Bool {
        guard let pending else { return true }
        let next = pending.display.statistics?[period]
        switch command {
        case .amount:
            // The new list is looked up by model after installing the pending snapshot.
            return sameDay(pending.display) && next != nil
        case let .day(day):
            guard let next else { return pending.display.refreshing }
            return next.daily.contains { LocalDay($0.start, in: next.calendar) == day }
        case let .hour(slot), let .peak(slot):
            return sameDay(pending.display) && pending.display.statistics?.hourly.contains {
                $0.slot == slot && (command == .hour(slot) || $0.isPeak)
            } == true
        case .permission(let action): return pending.display.reminder.permissionAction == action
        case .reminderSave, .reminderToggle:
            return pending.display.reminder.settings == display.reminder.settings
        case .refresh: return !pending.display.refreshing
        case .login, .approval:
            return !pending.login.unavailable && login.pendingApproval == pending.login.pendingApproval
                && login.enabled == pending.login.enabled
        default: return true
        }
    }

    private func install(_ display: UsageDisplay, login: LoginInfo) {
        self.display = display
        self.login = login
        if display.cat != catFrame.pose { showCat(CatFrame(pose: display.cat)) }
    }

    func update(_ display: UsageDisplay, login: LoginInfo) {
        hints.dismiss()
        pending = (display, login)
        if tracking == nil && !sendingCommand { apply(nil) }
    }

    func act(_ action: PanelAction) {
        guard tracking == nil else { return }
        apply(action)
    }

    // Consume the original semantic action and the newest snapshot together.
    // Settings and manual refresh can synchronously publish another snapshot.
    private func apply(_ action: PanelAction?) {
        var reset = false
        var redrawEditor = false
        switch action {
        case let .period(value):
            if value != period {
                period = value
                selectedDay = nil
                selectedHour = nil
                reset = true
            }
        case let .day(day):
            selectedDay = selectedDay == day ? nil : day
            reset = true
        case let .hour(slot):
            selectedHour = selectedHour == slot ? nil : slot
            reset = true
        case let .peak(slot):
            selectedHour = slot
            reset = true
        case .wholePeriod:
            selectedHour = nil
            selectedDay = nil
            reset = true
        case let .amount(key):
            expandedModel = expandedModel == key ? nil : key
        case .coverage:
            page = .coverage
            reset = true
        case .back:
            page = .breakdown
            reset = true
        case let .reminderUnit(unit):
            reminderEditor.choose(unit)
            redrawEditor = true
        case let .reminderPreset(index):
            let (amount, unit) = ReminderEditor.presets[index]
            reminderEditor.choose(unit, amount: amount)
            redrawEditor = true
        case let .permission(intent):
            guard display.reminder.permissionAction == intent else { break }
            sendingCommand = true
            if intent == .settings {
                notificationLinkFailed = openNotificationSettings?() != true
                redrawEditor = true
            } else {
                onRequestPermission?()
            }
            sendingCommand = false
        case .reminderSave, .reminderToggle:
            guard let settings = reminderEditor.commit(toggle: action == .reminderToggle) else { break }
            sendingCommand = true
            onReminder?(settings)
            sendingCommand = false
        case .settings, .refresh, .catOnly, .motion, .login, .approval, .quit:
            if action == .settings {
                page = .settings
                reset = true
            }
            sendingCommand = true
            if let action { onCommand?(action) }
            sendingCommand = false
        case nil: break
        }
        if let pending {
            if !sameDay(pending.display) {
                selectedHour = nil
                if page == .breakdown { reset = true }
            }
            install(pending.display, login: pending.login)
            self.pending = nil
            rebuild(reset: reset)
        } else if reset || action?.isListItem == true || redrawEditor {
            rebuild(reset: reset)
        }
        let reveal = reset ? expandedModel.map(PanelAction.amount) : action
        if case .amount = reveal, let button = controls.first(where: { $0.command == reveal }) {
            var frame = button.frame
            frame.size.height = min(frame.height + metrics.detailHeight, scroll.documentVisibleRect.height)
            document.scrollToVisible(frame)
        }
    }

    private func rebuild(reset: Bool) {
        hints.dismiss()
        let focus = window?.firstResponder as? PanelButton
        let viewport = scroll.documentVisibleRect
        // Preserve the first visible model and its partial offset across reordering.
        let visible = controls.filter { $0.command.isListItem && viewport.intersects($0.frame) }
        let anchors = reset ? [] : visible.filter { $0 === focus } + visible
        if focus != nil { window?.makeFirstResponder(nil) }
        controls.forEach { $0.removeFromSuperview() }
        controls.removeAll()
        totalHint.removeFromSuperview()
        comparisonLabel.removeFromSuperview()
        reminderBanner.removeFromSuperview()
        barHint.removeFromSuperview()
        selectionHint.removeFromSuperview()
        metrics.showsTrend = report != nil
        metrics.showsReminder = display.reminder.reached
        metrics.showsComparison = period == .today && report != nil
        // A clock change may clear the old statistics before the new read
        // finishes. Keep only the date key through this intermediate state.
        selection = nil
        if let report, let selectedDay {
            selection = report.daily.first { LocalDay($0.start, in: report.calendar) == selectedDay }
            if selection == nil { self.selectedDay = nil }
        }
        hourSelection = display.statistics?.hourly.first { $0.slot == selectedHour }
        selectedHour = hourSelection?.slot
        rows = hourSelection?.byModel ?? selection?.byModel ?? report?.byModel ?? []
        let expanded = rows.first { $0.id == expandedModel }
        if expanded == nil && report != nil { expandedModel = nil }
        let details = expanded.map {
            ModelDetails(parts: $0.amount.composition, width: metrics.width - 2 * metrics.inset, hints: hints)
        }
        metrics.detailHeight = details?.frame.height ?? 0
        let m = metrics
        let content = rows.isEmpty ? min(100, m.heightLimit - m.listY - m.footer)
            : CGFloat(rows.count) * m.row + m.detailHeight
        let normal = page == .breakdown
        let subpageHeight: CGFloat = page == .coverage ? 329 : settingsHeight
        var height = min(m.heightLimit, normal ? m.listY + content + m.footer : 55 + subpageHeight + m.footer)
        if normal && height == m.heightLimit && !rows.isEmpty {
            // Avoid cutting through text where the last visible line meets the footer.
            let available = height - m.listY - m.footer - m.detailHeight
            if available >= m.row {
                height -= available.truncatingRemainder(dividingBy: m.row)
            }
        }
        let size = CGSize(width: m.width, height: floor(height))
        setFrameSize(size)
        let top = normal ? m.listY : 55
        scroll.frame = NSRect(x: 0, y: top, width: m.width, height: max(1, size.height - top - m.footer))
        let docHeight = normal ? content : subpageHeight
        document.frame = CGRect(x: 0, y: 0, width: m.width, height: max(scroll.frame.height, docHeight))
        // Keep the same field editor (including caret and uncommitted paste)
        // across automatic reads and asynchronous permission callbacks.
        for view in document.subviews where page != .settings || view !== reminderEditor {
            view.removeFromSuperview()
        }
        if normal {
            makeHeader()
            if m.showsTrend, let report { makeTrend(report) }
            makeRows(details)
        } else {
            makeSubpage()
        }
        makeFooter()
        restorePosition(viewport: viewport, anchors: anchors, focus: focus, reset: reset)
        needsDisplay = true
        onResize?(size)
    }

    private func restorePosition(viewport: NSRect, anchors: [PanelButton], focus: PanelButton?, reset: Bool) {
        // Model identifiers describe layout slots. Static commands may share an action.
        func replacement(for old: PanelButton) -> PanelButton? {
            // A tied peak changes its target after each activation.
            if case .peak = old.command { return controls.first { $0.identifier == old.identifier } }
            return controls.first {
                $0.command == old.command && (old.command.hasHint || $0.identifier == old.identifier)
            }
        }
        var y = reset ? 0 : viewport.minY
        for anchor in anchors {
            guard let next = replacement(for: anchor) else { continue }
            y += next.frame.minY - anchor.frame.minY
            break
        }
        let limit = max(0, document.bounds.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: .init(x: 0, y: min(max(0, y), limit)))
        scroll.reflectScrolledClipView(scroll.contentView)
        if focus?.command == .wholePeriod, selection == nil, hourSelection == nil, page == .breakdown {
            window?.makeFirstResponder(controls.first { $0.command.isChartColumn })
            return
        }
        guard let focus, let button = replacement(for: focus), button.isEnabled else { return }
        if focus.command.isListItem && reset { return }
        window?.makeFirstResponder(button)
        if focus.command.isListItem && viewport.contains(focus.frame) {
            button.scrollToVisible(button.bounds)
        }
    }

    @discardableResult
    func button(_ id: String, _ label: String, frame: CGRect, inList: Bool = false,
                action: PanelAction, draw: @escaping (NSRect) -> Void) -> PanelButton {
        let button = PanelButton(frame: frame, id: id, label: label, owner: self, command: action, paint: draw)
        (inList ? document : self).addSubview(button)
        controls.append(button)
        return button
    }

    func focusNext(backwards: Bool, rowsOnly: Bool) {
        let current = window?.firstResponder as? PanelButton
        // One Tab stop for the plot. Arrow keys also reach empty and future slots.
        let selected = selectedDay.map(PanelAction.day) ?? selectedHour.map(PanelAction.hour)
        let column = current?.command.isChartColumn == true ? current :
            controls.first { $0.command == selected } ?? controls.first { $0.command.isChartColumn }
        var candidates: [NSView] = controls.filter {
            if rowsOnly { return $0.isEnabled && $0.command.isListItem }
            return $0.isEnabled && (!$0.command.isChartColumn || $0 === column)
        }
        if !rowsOnly, let save = candidates.firstIndex(where: { ($0 as? PanelButton)?.command == .reminderSave }) {
            candidates.insert(reminderEditor.field, at: save)
        }
        advanceFocus(in: candidates, backwards: backwards)
    }

    func moveInChart(backwards: Bool) -> Bool {
        guard let current = window?.firstResponder as? PanelButton, current.command.isChartColumn else { return false }
        advanceFocus(in: controls.filter { $0.command.isChartColumn }, backwards: backwards)
        return true
    }

    private func advanceFocus(in candidates: [NSView], backwards: Bool) {
        guard !candidates.isEmpty else { return }
        let current = page == .settings && reminderEditor.field.currentEditor() != nil ? reminderEditor.field : window?.firstResponder
        let i = candidates.firstIndex { $0 === current } ?? (backwards ? 0 : -1)
        let next = candidates[(i + (backwards ? -1 : 1) + candidates.count) % candidates.count]
        window?.makeFirstResponder(next)
        next.scrollToVisible(next.bounds)
        hints.dismiss()
        if let button = next as? PanelButton, button.command.hasHint {
            hints.enter(button, text: button.title, immediate: button.command.isChartColumn)
        }
        (current as? NSView)?.needsDisplay = true
        next.needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let m = metrics
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 20, yRadius: 20)
        Ink.paper.setFill()
        shape.fill()
        Ink.border.setStroke()
        shape.stroke()
        Ink.round(CGRect(x: m.inset, y: bounds.height - m.footer, width: m.width - 2 * m.inset, height: 1), 0, Ink.line)
        if page != .breakdown {
            Ink.label(page == .settings ? "设置" : "数据来源与覆盖", CGRect(x: 50, y: 0, width: bounds.width - 100, height: 55),
                      15, .semibold, Ink.text, .center)
            return
        }
        if m.catWidth > 0 {
            if catFrame.pose == .resting {
                artwork.draw(in: m.cat, from: .zero, operation: .sourceOver, fraction: 1,
                             respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            } else {
                Ink.drawCat(catFrame, in: m.cat)
            }
        }
        let value = report == nil && display.refreshing ? "…" : TokenText.compact(report?.total?.tokens)
        Ink.amount(value, in: m.number, size: m.numberSize, hero: true)
        // The amount overlaps the cat slightly. Everything below it can be
        // skipped on a paw update, including the chart and its text layout.
        guard dirtyRect.maxY > m.number.maxY else { return }
        let caption = report?.dateLabel ?? (display.failed ? "读取失败" : "正在读取本地用量")
        Ink.label(caption, CGRect(x: 4, y: m.number.maxY + 2, width: m.width - 8, height: 18),
                  caption.count > 32 || m.width < 320 ? 11 : 12, .medium, Ink.secondary, .center)
        Ink.round(.init(x: m.inset, y: m.periodsY, width: m.width - m.inset * 2, height: 35), 11, Ink.tint)
        if m.showsTrend, let report { drawTrend(report) }
        guard !rows.isEmpty else { return }
        let bar = CGRect(x: m.inset, y: m.barY, width: m.width - 2 * m.inset, height: 6)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: bar, xRadius: 3, yRadius: 3).addClip()
        Ink.tint.setFill()
        bar.fill()
        var x = bar.minX
        let visible = min(rows.count, Ink.palette.count)
        for i in 0..<visible {
            let last = i == visible - 1
            let width = last ? bar.maxX - x : bar.width * rows[i].share.fraction
            Ink.palette[i].setFill()
            CGRect(x: x, y: bar.minY, width: max(0, width - (!last && width > 5 ? 1.5 : 0)),
                   height: bar.height).fill()
            x += width
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func makeHeader() {
        let m = metrics
        if m.showsReminder {
            let label = reminderBanner
            label.frame = CGRect(x: m.inset, y: m.periodsY - 26, width: m.width - 2 * m.inset, height: 18)
            label.stringValue = display.reminder.message
            label.font = Ink.font(11.5, .semibold)
            label.textColor = Ink.number
            label.alignment = .center
            label.setAccessibilityLabel(display.cat.description + "，" + label.stringValue)
            label.toolTip = "每日阈值 · " + TokenText.exact(Int128(display.reminder.settings.threshold))
            addSubview(label)
        }
        if m.showsComparison, let text = display.comparison {
            let label = comparisonLabel
            label.frame = CGRect(x: m.inset, y: ceil(m.number.maxY) + 23, width: m.width - 2 * m.inset, height: 18)
            label.stringValue = text
            label.alignment = .center
            label.font = Ink.font(12, .semibold)
            label.textColor = Ink.secondary
            label.toolTip = nil
            if !display.refreshing, !display.failed,
               case let .change(_, baseline) = display.statistics?.todayComparison {
                label.textColor = Ink.number
                label.toolTip = "昨日同一时刻 · " + TokenText.exact(baseline)
            }
            label.setAccessibilityHelp(label.toolTip)
            addSubview(label)
        }
        if let total = report?.total {
            totalHint.frame = m.number
            totalTracking.text = TokenText.exact(total.tokens) + "\n" + period.title + "用量"
            totalHint.setAccessibilityElement(true)
            totalHint.setAccessibilityRole(.staticText)
            totalHint.setAccessibilityLabel(totalTracking.text)
            totalHint.setAccessibilityValue(TokenText.exact(total.tokens))
            addSubview(totalHint)
        }
        if !rows.isEmpty {
            var summary = rows.prefix(Ink.palette.count - 1).map {
                $0.name + "  " + TokenText.percent($0.share)
            }
            let rest = rows.dropFirst(Ink.palette.count - 1)
            if let last = rest.first {
                let title = rest.count == 1 ? last.name : "其余 \(rest.count) 个模型"
                summary.append(title + "  " + TokenText.exact(rest.reduce(0) { $0 + $1.amount.tokens }))
            }
            barHint.frame = CGRect(x: m.inset, y: m.barY - 3, width: m.width - m.inset * 2, height: 12)
            barHint.toolTip = summary.joined(separator: "\n")
            addSubview(barHint)
        }
        let width = (m.width - m.inset * 2 - 6) / 3
        for (i, value) in UsagePeriod.allCases.enumerated() {
            let selected = period == value
            let frame = CGRect(x: m.inset + 3 + CGFloat(i) * width, y: m.periodsY + 3, width: width, height: 29)
            let b = button("period-\(value.rawValue)", value.title, frame: frame, action: .period(value)) { rect in
                if selected {
                    Ink.round(rect.offsetBy(dx: 0, dy: 1), 8, Ink.line)
                    Ink.round(rect, 8, Ink.raised)
                }
                Ink.label(value.title, rect, 12.5, selected ? .bold : .medium,
                          selected ? Ink.number : Ink.secondary, .center)
            }
            b.setAccessibilityValue(selected ? 1 : 0)
        }
    }

    private func makeRows(_ details: ModelDetails?) {
        let m = metrics
        var y: CGFloat = 0
        if rows.isEmpty {
            let title: String
            if let hourSelection {
                title = hourSelection.phase == .future ? "这个时段尚未开始" : "这个时段暂无用量记录"
            } else if selection != nil {
                title = "这一天没有用量记录"
            } else {
                title = report?.summary ?? (display.failed ? "暂时无法统计" : "正在整理用量…")
            }
            let subtitle = display.failed ? "请点下方刷新按钮重试" : report == nil ? "首次读取可能需要几秒" : "可在下方查看来源与覆盖情况"
            document.addSubview(MessageBlock(width: m.width, height: min(scroll.frame.height, 100), title: title, subtitle: subtitle))
        }
        for (index, row) in rows.enumerated() {
            let expanded = row.id == expandedModel
            let color = Ink.palette[min(index, Ink.palette.count - 1)]
            let value = TokenText.compact(row.amount.tokens)
            let percent = TokenText.percent(row.share)
            let basis = hourSelection != nil ? "本时段" : selection == nil ? "本期" : "当日"
            let tip = "\(TokenText.exact(row.amount.tokens))\n\(row.name) · 占\(basis) \(percent)"
            let frame = CGRect(x: m.inset - 6, y: y, width: m.width - 2 * m.inset + 12, height: m.row)
            let b = button("row-\(index)", tip, frame: frame, inList: true, action: .amount(row.id)) { rect in
                if index > 0 { Ink.round(CGRect(x: 6, y: 0, width: rect.width - 12, height: 1), 0, Ink.line) }
                Ink.symbol(expanded ? "chevron.down" : "chevron.right",
                           in: CGRect(x: 1, y: 0, width: 16, height: rect.height), size: 10)
                Ink.round(CGRect(x: 20, y: rect.midY - 4.5, width: 9, height: 9), 4.5, color)
                Ink.label(row.name, CGRect(x: 36, y: 0, width: rect.width - 184, height: rect.height), 13.5, .semibold)
                Ink.amount(value, in: CGRect(x: rect.width - 144, y: 0, width: 78, height: rect.height), size: 16)
                Ink.label(percent, CGRect(x: rect.width - 61, y: 0, width: 55, height: rect.height),
                          12, .medium, Ink.secondary, .right)
            }
            b.setAccessibilityExpanded(expanded)
            b.setAccessibilityHelp(expanded ? "收起用量构成" : "查看用量构成")
            y += m.row
            if expanded, let details {
                details.setFrameOrigin(CGPoint(x: m.inset, y: y))
                document.addSubview(details)
                y += m.detailHeight
            }
        }
    }
}

private final class MessageBlock: FlippedView {
    let heading: String
    let subtitle: String
    init(width: CGFloat, height: CGFloat, title: String, subtitle: String) {
        heading = title
        self.subtitle = subtitle
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: height))
        setAccessibilityElement(true)
        setAccessibilityLabel(title + "，" + subtitle)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        Ink.label(heading, bounds.offsetBy(dx: 0, dy: -11), 14, .medium, Ink.text, .center)
        Ink.label(subtitle, bounds.offsetBy(dx: 0, dy: 12), 12, .regular, Ink.secondary, .center)
    }
}
