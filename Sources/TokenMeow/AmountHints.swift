import AppKit

/// Status buttons and the total are system views. Observe their visible
/// rectangles without placing a hit-testable view over either control.
final class AmountTracking: NSResponder {
    private weak var target: NSView?
    private weak var hints: AmountHints?
    var text = ""

    init(_ view: NSView, hints: AmountHints) {
        target = view
        self.hints = hints
        super.init()
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [
            .mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect
        ], owner: self, userInfo: nil))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) {
        guard let target else { return }
        let point = target.convert(event.locationInWindow, from: nil)
        if target.bounds.contains(point) { hints?.enter(target, text: text) }
        else { hints?.leave(target) }
    }
    override func mouseMoved(with event: NSEvent) { mouseEntered(with: event) }
    override func mouseExited(with event: NSEvent) {
        if let target { hints?.leave(target) }
    }
}

/// A single, non-interactive window serves the menu and every amount in the
/// panel. An exit from the previous view cannot cancel a newer hover.
@MainActor
final class AmountHints: NSObject {
    private(set) weak var source: NSView?
    private var pending: Timer?
    private var text = ""
    private(set) var popup: NSPanel?

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc private func screenChanged(_ notification: Notification) { dismiss() }

    func enter(_ target: NSView, text: String, immediate: Bool = false) {
        guard source !== target || (immediate && pending != nil), target.window?.isVisible == true,
              target.visibleRect.intersects(target.bounds), !text.isEmpty else { return }
        dismiss()
        source = target
        self.text = text
        let timer = Timer(timeInterval: 0.32, target: self, selector: #selector(present), userInfo: nil, repeats: false)
        pending = timer
        if immediate { timer.fire() }
        else { RunLoop.main.add(timer, forMode: .common) }
    }

    func leave(_ target: NSView) {
        if source === target { dismiss() }
    }

    func dismiss() {
        pending?.invalidate()
        pending = nil
        source = nil
        text = ""
        popup?.orderOut(nil)
        popup?.contentView = nil
    }

    @objc private func present(_ timer: Timer) {
        guard timer === pending else { return }
        pending = nil
        guard let source, let window = source.window, window.isVisible,
              let screen = window.screen else { dismiss(); return }
        // With unclipped AppKit views, visibleRect can span the entire parent.
        let clipped = source.bounds.intersection(source.visibleRect)
        guard !clipped.isEmpty else { dismiss(); return }
        let target = window.convertToScreen(source.convert(clipped, to: nil))
        let safe = screen.visibleFrame.insetBy(dx: 6, dy: 6)
        guard screen.frame.intersects(target), safe.width > 26 else { dismiss(); return }

        let card = HintCard(text: text, maxWidth: min(340, safe.width))
        let outer = window is UsagePanel ? window.frame : nil
        guard let frame = Self.placement(card.frame.size, near: target, in: safe, panel: outer) else {
            dismiss()
            return
        }
        let panel = popup ?? makePanel()
        popup = panel
        panel.alphaValue = window.alphaValue
        panel.setFrame(frame, display: false)
        panel.contentView = card
        panel.orderFrontRegardless()
        panel.invalidateShadow()
    }

    static func placement(_ size: CGSize, near target: CGRect, in safe: CGRect, panel: CGRect? = nil) -> CGRect? {
        guard size.width <= safe.width, size.height <= safe.height else { return nil }
        let gap: CGFloat = 7
        let x = min(max(safe.minX, floor(target.midX - size.width / 2)), safe.maxX - size.width)
        let y = min(max(safe.minY, floor(target.midY - size.height / 2)), safe.maxY - size.height)
        var positions = [CGPoint]()
        if let panel {
            // Prefer the roomier side for the entire list to keep the other
            // controls visible and avoid switching sides between rows.
            let right = safe.maxX - panel.maxX >= panel.minX - safe.minX
            positions.append(CGPoint(x: right ? panel.maxX + gap : panel.minX - gap - size.width, y: y))
        }
        positions += [
            CGPoint(x: x, y: min(safe.maxY - size.height, target.minY - gap - size.height)),
            CGPoint(x: x, y: max(safe.minY, target.maxY + gap)),
            CGPoint(x: target.maxX + gap, y: y),
            CGPoint(x: target.minX - size.width - gap, y: y)
        ]
        return positions.map { CGRect(origin: $0, size: size) }.first { safe.contains($0) && !$0.intersects(target) }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.level = .init(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        panel.animationBehavior = .none
        panel.collectionBehavior = [.moveToActiveSpace, .transient, .fullScreenAuxiliary, .ignoresCycle]
        panel.sharingType = .none
        return panel
    }
}

private final class HintCard: FlippedView {
    private let title: NSAttributedString
    private let note: NSAttributedString
    private let titleHeight: CGFloat

    init(text: String, maxWidth: CGFloat) {
        let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byCharWrapping
        style.alignment = .center
        title = NSAttributedString(string: String(lines[0]), attributes: [
            .font: Ink.font(15, .bold, rounded: true), .foregroundColor: NSColor(hex: 0xfff7e9), .paragraphStyle: style
        ])
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Ink.font(11.5, .medium), .foregroundColor: NSColor(hex: 0xffdbb2), .paragraphStyle: style
        ]
        var caption = lines.count > 1 ? String(lines[1]) : ""
        // Prefer breaking a long caption between fields, before falling back
        // to wrapping individual characters of an unbroken model name.
        if (caption as NSString).size(withAttributes: attributes).width > maxWidth - 28 {
            let fields = caption.components(separatedBy: " · ")
            if fields.count > 1 {
                let candidates = (1..<fields.count).map { index in
                    fields.prefix(index).joined(separator: " · ") + "\n" + fields.dropFirst(index).joined(separator: " · ")
                }
                caption = candidates.min {
                    ($0 as NSString).size(withAttributes: attributes).width < ($1 as NSString).size(withAttributes: attributes).width
                } ?? caption
            }
        }
        note = NSAttributedString(string: caption, attributes: attributes)
        let width = min(maxWidth - 26, ceil(max(title.size().width, note.size().width)) + 2)
        func height(_ string: NSAttributedString) -> CGFloat {
            ceil(string.boundingRect(with: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude),
                                     options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
        }
        titleHeight = height(title)
        let total = 16 + titleHeight + (note.length == 0 ? 0 : 3 + height(note))
        super.init(frame: CGRect(x: 0, y: 0, width: width + 26, height: total))
        setAccessibilityElement(true)
        setAccessibilityLabel(text)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        Ink.round(bounds, 11, NSColor(hex: 0x58301e))
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        title.draw(with: CGRect(x: 13, y: 8, width: bounds.width - 26, height: titleHeight),
                   options: options)
        if note.length > 0 {
            let y = titleHeight + 11
            note.draw(with: CGRect(x: 13, y: y, width: bounds.width - 26, height: bounds.height - y - 8),
                      options: options)
        }
    }
}
