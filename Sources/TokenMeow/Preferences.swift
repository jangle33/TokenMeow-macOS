import AppKit
import ServiceManagement
import TokenMeowCore

struct LoginInfo {
    var enabled = false
    var pendingApproval = false
    var unavailable = false
    var problem: String?

    var explanation: String {
        if let problem { return problem }
        if pendingApproval { return "请在系统设置的登录项中允许 Token喵" }
        if unavailable { return "请将应用移到“应用程序”后重试" }
        return enabled ? "登录这台 Mac 后自动启动" : "仅在手动打开时运行"
    }

    @MainActor
    static func current() -> Self {
        switch SMAppService.mainApp.status {
        case .enabled: .init(enabled: true)
        case .requiresApproval: .init(pendingApproval: true)
        case .notFound: .init(unavailable: true)
        case .notRegistered: .init()
        @unknown default: .init(unavailable: true)
        }
    }

    /// Registration changes are only made from the explicit settings action.
    @MainActor
    static func toggle() -> Self {
        let previous = current()
        guard !previous.unavailable, !previous.pendingApproval else { return previous }
        do {
            if previous.enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
            return current()
        } catch {
            var info = current()
            if !info.pendingApproval { info.problem = "系统未允许更改，请检查登录项权限" }
            return info
        }
    }
}

extension PanelContent {
    func makeFooter() {
        let m = metrics
        let y = bounds.height - m.footer + 6
        let info = page == .breakdown
        let current = display.statistics?[period]
        let hint = current?.coverageHint
        let caption = current.map {
            (hint.map { $0 + " · " } ?? "记录 ") + "\($0.observedDays.count)/\($0.days.count) 天"
        } ?? "数据来源"
        let label = info ? caption : "返回用量"
        let warning = info && (hint != nil || display.failed)
        let leftWidth = min(m.width - 2 * m.inset - 130, warning ? 140 : 109)
        let left = button("coverage", info ? "\(label) · 数据来源与覆盖" : label,
                          frame: CGRect(x: m.inset - 5, y: y, width: leftWidth, height: 32),
                          action: info ? .coverage : .back) { rect in
            if warning { Ink.round(rect.insetBy(dx: 0, dy: 3), 8, Ink.tint) }
            Ink.symbol(info ? "info.circle" : "chevron.left", in: CGRect(x: 3, y: 0, width: 18, height: 32),
                       size: 12, color: warning ? NSColor(hex: 0xb65c17) : Ink.secondary)
            Ink.label(label, CGRect(x: 24, y: 0, width: leftWidth - 25, height: 32),
                      leftWidth < 135 && warning ? 10.5 : 11.5, .medium, warning ? Ink.number : Ink.secondary)
        }
        if info { left.toolTip = "查看数据来源与覆盖\n" + (current?.summary ?? "") }
        let w = m.width - m.inset
        let time = display.updateLabel
        let active = display.refreshing
        let refreshWidth = min(106, m.width - 2 * m.inset - 138)
        let refresh = button("refresh", "立即更新 (⌘R) · \(time)",
                            frame: CGRect(x: w - refreshWidth - 31, y: y, width: refreshWidth, height: 32),
                            action: .refresh) { rect in
            Ink.label(time, CGRect(x: 0, y: 0, width: rect.width - 27, height: 32), 11, .regular, Ink.secondary, .right)
            Ink.symbol("arrow.clockwise", in: CGRect(x: rect.width - 22, y: 0, width: 21, height: 32),
                       size: 13, color: active ? Ink.orange : Ink.secondary)
        }
        refresh.isEnabled = !active
        let settings = page == .settings
        button("settings", settings ? "关闭设置" : "设置与退出",
               frame: CGRect(x: w - 24, y: y, width: 30, height: 32),
               action: settings ? .back : .settings) { rect in
            Ink.symbol(settings ? "xmark" : "gearshape", in: rect, size: 14)
        }
    }

    private var compactSettings: Bool { metrics.heightLimit < 500 }
    private var settingsRow: CGFloat { compactSettings ? 52 : 54 }
    private var menuRow: CGFloat { compactSettings ? 50 : settingsRow }
    private var menuTop: CGFloat { ReminderEditor.height + (compactSettings ? 0 : 6) }
    var settingsHeight: CGFloat {
        let local = menuTop + menuRow + 2 * settingsRow
        return local + (compactSettings ? 28 : 60) + 41
    }

    private func makeThresholdButtons(x: CGFloat, width: CGFloat, reminder: ReminderStatus) {
        let segment = (width - 3 * 4) / 4
        for (index, unit) in ReminderUnit.allCases.enumerated() {
            let selected = reminderEditor.unit == unit
            let item = button("unit-" + unit.rawValue, "单位 " + unit.title,
                              frame: CGRect(x: x + CGFloat(index) * (segment + 4), y: 74, width: segment, height: 28),
                              inList: true, action: .reminderUnit(unit)) { rect in
                Ink.round(rect, 7, selected ? Ink.number : Ink.tint)
                Ink.label(unit.title, rect, 12, selected ? .bold : .medium, selected ? Ink.paper : Ink.number, .center)
            }
            item.setAccessibilityValue(selected ? 1 : 0)
        }
        let presetWidth = (width - 36 - 3 * 4) / 4
        for (index, preset) in ReminderEditor.presets.enumerated() {
            let title = preset.0 + preset.1.title
            button("preset-" + String(index), "预填 " + title + " Token",
                   frame: CGRect(x: x + 36 + CGFloat(index) * (presetWidth + 4), y: 108, width: presetWidth, height: 26),
                   inList: true, action: .reminderPreset(index)) { rect in
                Ink.round(rect, 7, Ink.line)
                Ink.round(rect.insetBy(dx: 1, dy: 1), 6, Ink.raised)
                Ink.label(title, rect, 12, .semibold, Ink.number, .center)
            }
        }
        if let intent = reminder.permissionAction {
            button("notification-permission", intent.rawValue,
                   frame: CGRect(x: x + width - 100, y: 186, width: 100, height: 29),
                   inList: true, action: .permission(intent)) { rect in
                Ink.round(rect, 8, Ink.selection)
                Ink.label(intent.rawValue, rect, 12, .semibold, Ink.number, .center)
            }
        }
    }

    func makeSubpage() {
        let m = metrics
        let x = m.inset
        let width = m.width - 2 * x
        button("back", "返回用量", frame: CGRect(x: x - 6, y: 11, width: 32, height: 32), action: .back) {
            Ink.symbol("chevron.left", in: $0, size: 14)
        }
        func block(_ y: CGFloat, _ title: String, _ line: String, _ badge: String = "", highlight: Bool = false) {
            let frame = CGRect(x: x, y: y, width: width, height: 60)
            let view = InfoBlock(frame: frame, title: title, note: line, badge: badge, highlight: highlight)
            scroll.documentView?.addSubview(view)
        }
        if page == .settings {
            let compact = compactSettings
            let reminder = display.reminder
            reminderEditor.show(reminder, width: width, linkFailed: notificationLinkFailed)
            reminderEditor.setFrameOrigin(CGPoint(x: x, y: 0))
            if reminderEditor.superview == nil { scroll.documentView?.addSubview(reminderEditor) }
            let daily = button("reminder", "每日 Token 提醒 · " + reminder.message,
                               frame: CGRect(x: x, y: 0, width: width, height: 32), inList: true,
                               action: .reminderToggle) { rect in
                Ink.symbol("bell", in: CGRect(x: 0, y: 0, width: 19, height: 30), size: 13, color: Ink.number)
                Ink.label("每日 Token 提醒", rect.offsetBy(dx: 24, dy: 0), 14, .semibold)
                Ink.toggle(reminder.settings.enabled, in: rect)
            }
            daily.setAccessibilityValue(reminder.settings.enabled ? 1 : 0)
            daily.setAccessibilityHelp(reminderEditor.access.stringValue)
            button("reminder-save", "保存每日 Token 阈值", frame: CGRect(x: x + width - 55, y: 34, width: 55, height: 32),
                   inList: true, action: .reminderSave) { rect in
                Ink.round(rect, 8, Ink.number)
                Ink.label("保存", rect, 13, .semibold, Ink.paper, .center)
            }
            makeThresholdButtons(x: x, width: width, reminder: reminder)
            let state = login
            let row = settingsRow
            let top = menuTop
            let menuHeight = menuRow
            let menuFrame = CGRect(x: x, y: top, width: width, height: menuHeight - 1)
            let onlyCat = catOnly
            let menuNote = "点击猫咪仍可查看完整用量"
            let menu = button("cat-only", "菜单栏仅显示猫咪 · " + menuNote, frame: menuFrame,
                              inList: true, action: .catOnly) { rect in
                Ink.label("菜单栏仅显示猫咪", CGRect(x: 0, y: 4, width: rect.width - 45, height: 22), 14, .semibold)
                if !compact {
                    Ink.label(menuNote, CGRect(x: 0, y: 28, width: rect.width, height: 24), 11.5, .regular, Ink.secondary)
                }
                Ink.toggle(onlyCat, in: rect)
            }
            menu.setAccessibilityValue(onlyCat ? 1 : 0)
            let frame = CGRect(x: x, y: top + menuHeight, width: width, height: row - 1)
            let toggle = button("login", "登录时启动 · " + state.explanation, frame: frame, inList: true,
                                action: state.pendingApproval ? .approval : .login) { rect in
                Ink.label("登录时启动", CGRect(x: 0, y: 4, width: 120, height: 22), 14, .semibold)
                Ink.label(state.explanation, CGRect(x: 0, y: 28, width: rect.width, height: 24),
                          11.5, .regular, Ink.secondary)
                if state.pendingApproval {
                    Ink.label("打开系统设置 ›", CGRect(x: rect.width - 122, y: 4, width: 122, height: 22),
                              12, .medium, Ink.number, .right)
                } else {
                    Ink.toggle(state.enabled, in: rect)
                }
            }
            toggle.isEnabled = !state.unavailable
            toggle.setAccessibilityValue(state.enabled ? 1 : 0)
            let enabled = motionEnabled
            let note = reducedMotion ? "系统已开启减少动态效果，当前仅显示静态姿势"
                : enabled ? "忙碌时持续敲键，观察和举牌各播一次" : "只切换静态姿势"
            let motion = button("motion", "猫咪动效 · " + note, frame: frame.offsetBy(dx: 0, dy: row),
                                inList: true, action: .motion) { rect in
                Ink.label("猫咪动效", CGRect(x: 0, y: 4, width: 120, height: 22), 14, .semibold)
                Ink.label(note, CGRect(x: 0, y: 28, width: rect.width, height: 24), 11.5, .regular, Ink.secondary)
                Ink.toggle(enabled, in: rect)
            }
            motion.setAccessibilityValue(enabled ? 1 : 0)
            let localY = frame.minY + 2 * row
            if compact {
                let note = NSTextField(labelWithString: "每分钟刷新一次，用量记录仅保留在本机")
                note.font = Ink.font(11.5, .regular)
                note.textColor = Ink.secondary
                note.frame = CGRect(x: x, y: localY + 3, width: width, height: 19)
                scroll.documentView?.addSubview(note)
            } else {
                block(localY, "本地统计", "每分钟刷新一次，用量记录仅保留在本机")
            }
            button("quit", "退出 Token喵 (⌘Q)", frame: CGRect(x: x, y: settingsHeight - 41, width: width, height: 36),
                   inList: true, action: .quit) { rect in
                Ink.round(rect, 10, Ink.tint)
                Ink.label("退出 Token喵", rect, 13, .semibold, Ink.number, .center)
            }
            return
        }
        guard let report = display.statistics?[period] else {
            block(0, "本地记录", display.failed ? "读取失败，请稍后刷新" : "正在读取…")
            return
        }
        let days = "\(report.observedDays.count) / \(report.days.count) 天"
        block(0, period.title + " · 有记录", report.summary, days, highlight: true)
        for (index, source) in [Source.codex, .claudeCode].enumerated() {
            let coverage = report.tools[source]
            let status = coverage?.availability ?? .notDetected
            var note = "本期暂无可见记录"
            if let coverage, let amount = coverage.amount {
                note = "\(coverage.observedDays.count) 天有记录 · \(amount.count) 笔"
                if amount.provisionalTokens > 0 { note += " · 含暂计" }
                if amount.cachedTokens > 0 { note += " · 含缓存" }
            } else if status == .inaccessible {
                note = "无法访问本地记录，请检查读取权限"
            } else if status == .notDetected {
                note = "未找到本地记录，用量未知"
            }
            block(CGFloat(70 + index * 61), source.title, note, status.title)
        }
        block(192, "Orca", "辅助核对本地记录，不重复计量", report.orca.title)
        let unknown = report.byModel.contains { $0.id.name == nil }
        block(253, unknown ? "含未知模型" : "按本地日历统计", "有记录的日期也可能存在缺口，缺失不记为零")
    }
}

private extension Ink {
    static func toggle(_ enabled: Bool, in rect: NSRect) {
        let track = CGRect(x: rect.width - 36, y: 5, width: 36, height: 21)
        round(track, 11, enabled ? orange : NSColor(hex: 0xcebaa6))
        round(CGRect(x: track.minX + (enabled ? 17 : 2), y: 7, width: 17, height: 17), 9, .white)
    }
}

private final class InfoBlock: FlippedView {
    let heading: String
    let note: String
    let badge: String
    let highlight: Bool

    init(frame: CGRect, title: String, note: String, badge: String, highlight: Bool) {
        heading = title
        self.note = note
        self.badge = badge
        self.highlight = highlight
        super.init(frame: frame)
        toolTip = "\(heading) \(badge)\n\(note)"
        setAccessibilityElement(true)
        setAccessibilityLabel(toolTip)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let inset: CGFloat = highlight ? 12 : 0
        let w = bounds.width - 2 * inset
        if highlight { Ink.round(bounds, 12, Ink.tint) }
        else { Ink.round(CGRect(x: 0, y: bounds.maxY - 1, width: w, height: 1), 0, Ink.line) }
        Ink.label(heading, CGRect(x: inset, y: 7, width: w - 90, height: 22), 13.5, .semibold)
        Ink.label(badge, CGRect(x: inset, y: 7, width: w, height: 22), 12, .medium, Ink.number, .right)
        Ink.label(note, CGRect(x: inset, y: 30, width: w, height: 20), 11.5, .regular, Ink.secondary)
    }
}
