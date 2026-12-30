import AppKit
import TokenMeowCore

/// A single model's disjoint amounts. Details share the model list's scroll
/// view so even a short display can reach every unclassified amount.
final class ModelDetails: FlippedView {
    private let tracking: [AmountTracking]

    init(parts: TokenComposition, width: CGFloat, hints: AmountHints) {
        var cells = [ComponentCell]()
        var y: CGFloat = 0
        if parts.measured > 0 {
            let values = [("新输入", parts.newInput), ("缓存读取", parts.cacheRead),
                          ("缓存写入", parts.cacheWrite), ("输出", parts.output)]
            for (i, item) in values.enumerated() {
                let rect = CGRect(x: CGFloat(i) * width / 4, y: 0, width: width / 4, height: 48)
                cells.append(ComponentCell(label: item.0, amount: item.1, frame: rect, horizontal: false))
            }
            y = 48
        }
        for (reason, tokens) in [("缺少明细", parts.missing), ("明细冲突", parts.conflicting)] where tokens > 0 {
            let rect = CGRect(x: 0, y: y, width: width, height: 26)
            cells.append(ComponentCell(label: "未拆分 · " + reason, amount: tokens, frame: rect, horizontal: true))
            y += rect.height
        }
        tracking = cells.map {
            let area = AmountTracking($0, hints: hints)
            area.text = $0.hint
            return area
        }
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: y + 6))
        for cell in cells { addSubview(cell) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        Ink.round(CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height - 6), 9, Ink.tint)
    }
}

private final class ComponentCell: FlippedView {
    let label: String
    let amount: Int128
    let horizontal: Bool
    var hint: String { TokenText.exact(amount) + "\n" + label }

    init(label: String, amount: Int128, frame: CGRect, horizontal: Bool) {
        self.label = label
        self.amount = amount
        self.horizontal = horizontal
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(label)
        setAccessibilityValue(TokenText.exact(amount))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let value = TokenText.compact(amount)
        let w = bounds.width
        if horizontal {
            Ink.label(label, bounds.insetBy(dx: 10, dy: 0), 11.5, .medium, Ink.secondary)
            Ink.amount(value, in: CGRect(x: 120, y: 0, width: w - 130, height: bounds.height), size: 13)
        } else {
            if frame.minX > 0 { Ink.round(CGRect(x: 0, y: 10, width: 1, height: 28), 0, Ink.line) }
            Ink.label(label, CGRect(x: 0, y: 4, width: w, height: 17), 11, .medium, Ink.secondary, .center)
            let number = Ink.amountTitle(value, width: w - 6, size: 14, style: .row)
            let size = number.size()
            number.draw(at: CGPoint(x: floor((w - size.width) / 2), y: floor(32 - size.height / 2)))
        }
    }
}
