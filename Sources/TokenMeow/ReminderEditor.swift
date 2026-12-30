import AppKit

/// The field and draft live independently of the controls rebuilt on refresh.
final class ReminderEditor: FlippedView, NSTextFieldDelegate {
    static let height: CGFloat = 244
    static let presets: [(String, ReminderUnit)] = [
        ("100", .tenThousand), ("500", .tenThousand), ("1000", .tenThousand), ("1", .hundredMillion)
    ]

    let field = NSTextField()
    let preview = NSTextField(labelWithString: "")
    let hint = NSTextField(labelWithString: "")
    let access = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    private var status = ReminderStatus()
    private(set) var unit = ReminderUnit.token
    private var loaded = false
    var onSave: (() -> Void)?

    init() {
        super.init(frame: .zero)
        field.delegate = self
        field.target = self
        field.action = #selector(save)
        field.isBezeled = false
        field.drawsBackground = false
        field.textColor = Ink.text
        field.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.lineBreakMode = .byClipping
        field.placeholderString = "输入阈值"
        addSubview(field)
        for text in [preview, hint, access, detail] {
            text.font = Ink.font(11.5, .medium)
            text.textColor = Ink.secondary
            addSubview(text)
        }
        preview.textColor = Ink.number
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ value: ReminderStatus, width: CGFloat, linkFailed: Bool) {
        if !loaded || value.settings.threshold != status.settings.threshold || value.settings.unit != status.settings.unit {
            loaded = true
            unit = value.settings.unit
            replaceText(unit.text(for: value.settings.threshold))
        }
        status = value
        setFrameSize(CGSize(width: width, height: Self.height))
        field.frame = CGRect(x: 8, y: 42, width: width - 122, height: 20)
        field.font = .monospacedDigitSystemFont(ofSize: width < 290 ? 11 : 14, weight: .medium)
        field.setAccessibilityLabel("每日提醒阈值，单位 \(unit.title)")
        preview.frame = CGRect(x: 0, y: 139, width: width, height: 21)
        hint.frame = CGRect(x: 0, y: 160, width: width, height: 19)
        access.frame = CGRect(x: 0, y: 189, width: width - (value.permissionAction == nil ? 0 : 106), height: 23)
        detail.frame = CGRect(x: 0, y: 216, width: width, height: 19)
        access.stringValue = value.settings.enabled ? value.access.explanation : "开启提醒时会先检查系统通知权限"
        if value.settings.enabled && value.access == .denied {
            detail.stringValue = (linkFailed ? "未能打开，请到" : "") + "系统设置 → 通知 → Token喵"
        } else if let issue = value.requestIssue {
            detail.stringValue = issue
        } else if !value.settings.enabled {
            detail.stringValue = "也可先保存阈值，稍后再开启"
        } else {
            detail.stringValue = value.access == .allowed ? "通知中不含具体用量和模型名称" : "授权仅影响系统通知，不会更改阈值"
        }
        detail.textColor = value.requestIssue != nil || (linkFailed && value.access == .denied) ? .systemRed : Ink.secondary
        updateHint()
        needsDisplay = true
    }

    private func replaceText(_ text: String) {
        guard field.stringValue != text else { return }
        field.stringValue = text
        if let editor = field.currentEditor() {
            editor.string = text
            editor.selectedRange = NSRange(location: text.utf16.count, length: 0)
        }
    }

    func choose(_ unit: ReminderUnit, amount: String? = nil) {
        self.unit = unit
        if let amount { replaceText(amount) }
        field.setAccessibilityLabel("每日提醒阈值，单位 \(unit.title)")
        updateHint()
        needsDisplay = true
    }

    private func updateHint() {
        do {
            let value = try unit.tokens(field.stringValue)
            let saved = value == status.settings.threshold && unit == status.settings.unit
            preview.stringValue = (saved ? "已保存  " : "待保存  ") + TokenText.exact(Int128(value))
            hint.stringValue = saved ? status.message :
                (status.settings.enabled ? "回车或点保存后生效" : "回车、点保存或开启提醒后生效")
            hint.textColor = Ink.secondary
        } catch {
            preview.stringValue = "已保存  " + TokenText.exact(Int128(status.settings.threshold))
            hint.stringValue = error.message
            hint.textColor = .systemRed
        }
        preview.font = Ink.font(13, .semibold)
        if preview.intrinsicContentSize.width > bounds.width { preview.font = Ink.font(11.5, .semibold) }
        field.setAccessibilityHelp(preview.stringValue + "，" + hint.stringValue)
    }

    func controlTextDidChange(_ notification: Notification) { updateHint() }
    @objc private func save() { onSave?() }

    func commit(toggle: Bool) -> ReminderSettings? {
        var settings = status.settings
        // Turning off never commits a draft, even if it is invalid.
        if !toggle || !settings.enabled {
            guard let value = try? unit.tokens(field.stringValue) else {
                updateHint()
                window?.makeFirstResponder(field)
                return nil
            }
            settings.threshold = value
            settings.unit = unit
        }
        if toggle { settings.enabled.toggle() }
        unit = settings.unit
        replaceText(unit.text(for: settings.threshold))
        updateHint()
        return settings
    }

    override func draw(_ dirtyRect: NSRect) {
        Ink.round(CGRect(x: 0, y: 34, width: bounds.width - 62, height: 34), 8, Ink.tint)
        Ink.label(unit.title, CGRect(x: bounds.width - 113, y: 34, width: 42, height: 34), 12, .semibold, Ink.number, .right)
        Ink.label("常用", CGRect(x: 0, y: 108, width: 34, height: 26), 12, .medium, Ink.secondary)
        for y in [183, bounds.height - 1] {
            Ink.round(CGRect(x: 0, y: y, width: bounds.width, height: 1), 0, Ink.line)
        }
    }
}
