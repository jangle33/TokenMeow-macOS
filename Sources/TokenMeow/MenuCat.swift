import AppKit

extension Ink {
    // Reuse the two masks throughout a busy spell, including menu mode changes.
    private static let leftKey = makeMenuCat(CatFrame(pose: .typing, phase: 1))
    private static let rightKey = makeMenuCat(CatFrame(pose: .typing, phase: -1))

    /// A template mask keeps the system's menu contrast and pressed tint.
    /// All coordinates are points in the original 19 × 17 status-item slot.
    static func menuCat(_ frame: CatFrame = CatFrame(pose: .resting)) -> NSImage {
        if frame.pose == .typing {
            if frame.phase == 1 { return leftKey }
            if frame.phase == -1 { return rightKey }
        }
        return makeMenuCat(frame)
    }

    private static func makeMenuCat(_ frame: CatFrame) -> NSImage {
        let image = NSImage(size: NSSize(width: 19, height: 17), flipped: true) { _ in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            drawMenuMask(frame, in: c)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = frame.pose.description
        return image
    }

    nonisolated static func drawMenuMask(_ frame: CatFrame, in c: CGContext) {
        c.saveGState()
        defer { c.restoreGState() }
        c.setFillColor(NSColor.black.cgColor)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) {
            c.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h),
                             cornerWidth: r, cornerHeight: r, transform: nil))
            c.fillPath()
        }
        func line(_ x: CGFloat, _ y: CGFloat, _ a: CGFloat, _ b: CGFloat, _ width: CGFloat) {
            c.setLineWidth(width)
            c.move(to: CGPoint(x: x, y: y))
            c.addLine(to: CGPoint(x: a, y: b))
            c.strokePath()
        }
        let nap = frame.pose == .resting
        let busy = frame.pose == .typing
        let goal = frame.pose == .goal
        let beat = CGFloat(frame.phase)
        // Low ears and a flat chin for sleep, high ears when alert.
        c.saveGState()
        if goal { c.translateBy(x: -0.2, y: 5.9); c.scaleBy(x: 0.67, y: 0.68) }
        if busy { c.translateBy(x: 1.6, y: -0.6); c.scaleBy(x: 0.83, y: 0.73) }
        if nap { c.translateBy(x: 0, y: 3.4); c.scaleBy(x: 1, y: 0.77) }
        c.move(to: .init(x: 1.7, y: 7.5))
        c.addQuadCurve(to: .init(x: 2.5, y: 1), control: .init(x: 0.8, y: 0.1))
        c.addQuadCurve(to: .init(x: 7, y: 4), control: .init(x: 4, y: 1.1))
        c.addQuadCurve(to: .init(x: 12, y: 4), control: .init(x: 9.5, y: 3.4))
        c.addQuadCurve(to: .init(x: 16.5, y: 1), control: .init(x: 15, y: 1.1))
        c.addQuadCurve(to: .init(x: 17.3, y: 7.5), control: .init(x: 18.2, y: 0.1))
        c.addCurve(to: .init(x: 9.5, y: 16), control1: .init(x: 21, y: 14), control2: .init(x: 15, y: 16))
        c.addCurve(to: .init(x: 1.7, y: 7.5), control1: .init(x: 4, y: 16), control2: .init(x: -2, y: 14))
        c.fillPath()
        // The little mandarin and its leaf.
        if !goal && !busy {
            box(7.4, 1.45, 4.2, 3, 1.5)
            line(10, 1.8, 11.8, 0.7, 1.3)
        }
        c.setBlendMode(.clear)
        for side in [-1.0, 1.0] as [CGFloat] {
            let x = 9.5 + side * 3.75
            if nap {
                c.setLineWidth(1.7)
                c.move(to: .init(x: x - 1.65, y: 9.5))
                c.addQuadCurve(to: .init(x: x + 1.65, y: 9.5), control: .init(x: x, y: 11.4))
                c.strokePath()
            } else if busy {
                line(x - side * 1.3, 9.8, x + side * 1.4, 8.7, 2.35)
            } else {
                let glance = goal ? 0 : beat * 1.15
                box(x - 1.45 + glance, 7.7, 2.9, 4.2, 1.45)
            }
        }
        box(8.6, 11.5, 1.8, 1.5, 0.7)
        c.restoreGState()
        if busy {
            box(0.5, 13, 18, 4, 1.2)
            let paws = frame.typingPaws
            for (x, offset) in [(CGFloat(2), paws.left), (12.5, paws.right)] {
                let y = 10.6 + offset * 1.45
                c.setBlendMode(.clear)
                box(x - 0.8, y - 0.9, 6.1, 4.9, 2.4)
                c.setBlendMode(.normal)
                box(x, y, 4.5, 3.1, 1.55)
            }
            c.setBlendMode(.clear)
            for x: CGFloat in [2, 5, 8, 11, 14] { box(x, 15, 2, 1, 0.25) }
        } else if goal {
            let y = 1.3 - beat * 1.3
            box(13.2, 8, 1.8, 8, 0.9)
            box(10.3, 12.5, 5.6, 3.5, 1.7)
            c.setBlendMode(.clear)
            box(8.8, y - 1, 11, 11, 2.4)
            c.setBlendMode(.normal)
            box(9.8, y, 9.2, 9, 1.6)
            c.setBlendMode(.clear)
            box(13.4, y + 1, 2, 4, 0.8)
            box(13.4, y + 6.2, 2, 1.8, 0.9)
        }
    }
}
