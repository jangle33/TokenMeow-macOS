import AppKit

extension NSColor {
    convenience init(hex: Int) {
        self.init(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                  blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

@MainActor
enum Ink {
    private static func tone(_ light: Int, _ dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            NSColor(hex: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        }
    }

    static let paper = tone(0xfff7e9, 0x30221d)
    static let text = tone(0x522910, 0xffedd6)
    static let secondary = tone(0x8a5737, 0xe9c3a2)
    static let number = tone(0x7c3616, 0xffc38c)
    static let line = tone(0xf2d9ba, 0x66483b)
    static let tint = tone(0xf9e6cf, 0x513628)
    static let border = tone(0xfffcf6, 0x785745)
    static let raised = tone(0xfffcf6, 0x72472c)
    static let bar = tone(0xdc6b1c, 0xff9b50)
    static let activeBar = tone(0x823008, 0xffe7ad)
    static let selection = tone(0xffdbac, 0x8a4a22)
    static let orange = NSColor(hex: 0xf58126)
    static let palette = [0xfb8227, 0xffb565, 0xc98340, 0x97a067, 0xe69776, 0xb98761, 0xf0c992]
        .map(NSColor.init(hex:))

    static func round(_ rect: NSRect, _ radius: CGFloat, _ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    static func font(_ size: CGFloat, _ weight: NSFont.Weight, rounded: Bool = false) -> NSFont {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        if rounded, let descriptor = font.fontDescriptor.withDesign(.rounded) {
            return NSFont(descriptor: descriptor, size: size) ?? font
        }
        return font
    }

    static func label(_ value: String, _ rect: NSRect, _ size: CGFloat, _ weight: NSFont.Weight = .regular,
                      _ color: NSColor = text, _ alignment: NSTextAlignment = .left) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        let string = NSAttributedString(string: value, attributes: [
            .font: font(size, weight), .foregroundColor: color, .paragraphStyle: style
        ])
        let h = ceil(string.size().height)
        string.draw(in: NSRect(x: rect.minX, y: floor(rect.midY - h / 2), width: max(0, rect.width), height: h))
    }

    enum AmountStyle { case menu, hero, row }

    static func amountTitle(_ value: String, width: CGFloat, size: CGFloat, style: AmountStyle) -> NSAttributedString {
        let menu = style == .menu
        let hero = style == .hero
        let unit = value.count > 1 && value.last.map { "KM亿".contains($0) } == true
        func title(_ text: String, _ s: CGFloat) -> NSAttributedString {
            let weight: NSFont.Weight = hero ? .black : .bold
            let attrs: [NSAttributedString.Key: Any] = menu
                ? [.font: NSFont.monospacedDigitSystemFont(ofSize: s, weight: .semibold)]
                : [.font: font(s, weight, rounded: true), .foregroundColor: hero ? number : Ink.text,
                   .kern: hero ? -0.9 : -0.15]
            let result = NSMutableAttributedString(string: (menu ? " " : "") + text, attributes: attrs)
            if unit {
                let range = NSRange(location: result.length - 1, length: 1)
                let suffix = font(s * (hero ? 0.74 : 0.87), menu ? .semibold : weight, rounded: !menu)
                let lift = s * (value.last == "亿" ? 0.065 : 0.02)
                result.addAttributes([.font: suffix, .kern: 0, .baselineOffset: lift], range: range)
                result.addAttribute(.kern, value: s * 0.04, range: NSRange(location: range.location - 1, length: 1))
            }
            return result
        }
        let preferred = title(value, size)
        if preferred.size().width <= width { return preferred }
        let minimum: CGFloat = hero ? 18 : 11
        let smaller = max(minimum, floor(size * width / preferred.size().width * 2) / 2)
        let fitted = title(value, smaller)
        if fitted.size().width <= width { return fitted }
        let smallest = title(value, minimum)
        if smallest.size().width <= width { return smallest }
        // Very long 亿 values still have an unabridged exact hover and AX value.
        let integer = value.prefix { $0.isASCII && $0.isNumber }
        guard unit, integer.count > 1 else { return smallest }
        for count in (1..<integer.count).reversed() {
            let shortened = title(String(integer.prefix(count)) + "…" + value.suffix(1), minimum)
            if shortened.size().width <= width { return shortened }
        }
        return smallest
    }

    static func amount(_ value: String, in rect: NSRect, size: CGFloat, hero: Bool = false) {
        let string = amountTitle(value, width: rect.width, size: size, style: hero ? .hero : .row)
        let s = string.size()
        string.draw(at: NSPoint(x: floor(hero ? rect.midX - s.width / 2 : rect.maxX - s.width),
                                y: floor(rect.midY - s.height / 2)))
    }

    static func symbol(_ name: String, in rect: NSRect, size: CGFloat = 14, color: NSColor = secondary) {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
            .applying(.init(paletteColors: [color]))
        guard let icon = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return }
        let s = icon.size
        icon.draw(in: NSRect(x: floor(rect.midX - s.width / 2), y: floor(rect.midY - s.height / 2),
                             width: s.width, height: s.height),
                  from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class PanelButton: NSButton {
    let command: PanelAction
    private weak var owner: PanelContent?
    private var trackingClick = false
    private var activated = false
    private let paint: (NSRect) -> Void
    private var hovered = false
    private var tracking: NSTrackingArea?

    init(frame: NSRect, id: String, label: String, owner: PanelContent, command: PanelAction,
         paint: @escaping (NSRect) -> Void) {
        self.owner = owner
        self.command = command
        self.paint = paint
        super.init(frame: frame)
        clipsToBounds = true
        identifier = NSUserInterfaceItemIdentifier(id)
        title = label
        if !command.hasHint { toolTip = label }
        setAccessibilityLabel(label)
        isBordered = false
        focusRingType = .none
        target = self
        action = #selector(activate)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // Preserve the discoverable help text without registering a second
    // delayed system tooltip on top of the amount card.
    override var toolTip: String? {
        get { command.hasHint ? title : super.toolTip }
        set { super.toolTip = newValue }
    }
    // NSButton runs a nested event loop. A release outside the button returns
    // from mouseDown without sending an action, but still ends the transaction.
    private func track(_ operation: () -> Void) {
        guard let owner, isEnabled, owner.beginTracking(self) else { return }
        trackingClick = true
        activated = false
        defer {
            trackingClick = false
            owner.endTracking(self, activated: activated)
        }
        operation()
    }

    override func mouseDown(with event: NSEvent) { track { super.mouseDown(with: event) } }
    override func performClick(_ sender: Any?) { track { super.performClick(sender) } }

    @objc private func activate() {
        if trackingClick { activated = true }
        else if isEnabled, superview != nil { owner?.act(command) }
    }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
        mouseMoved(with: event)
    }
    override func mouseMoved(with event: NSEvent) {
        if command.hasHint && !trackingClick {
            owner?.hints.enter(self, text: title, immediate: command.isChartColumn)
        }
    }
    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
        owner?.hints.leave(self)
    }
    override func resetCursorRects() {
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }
    override func draw(_ dirtyRect: NSRect) {
        if isEnabled && (hovered || isHighlighted) {
            Ink.round(bounds.insetBy(dx: 0, dy: 1), 8, Ink.orange.withAlphaComponent(isHighlighted ? 0.17 : 0.08))
        }
        paint(bounds)
        if window?.firstResponder === self {
            Ink.orange.setStroke()
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
            path.lineWidth = 1.5
            path.stroke()
        }
    }
}
