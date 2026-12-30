import AppKit

extension Ink {
    /// Companion poses for OrangeNap, drawn directly in the flipped panel.
    /// Keep the illustration independent of the much smaller menu stencil.
    static func drawCat(_ frame: CatFrame, in rect: CGRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.saveGState()
        defer { c.restoreGState() }
        c.translateBy(x: rect.minX, y: rect.minY)
        c.scaleBy(x: rect.width / 220, y: rect.height / 110)
        c.setLineJoin(.round)
        c.setLineCap(.round)
        let fur = 0xffb762, white = 0xffead1, stripe = 0xe27936, outline = 0x923e18
        let blush = 0xff9c73, dark = 0x58230f
        let typing = frame.pose == .typing
        let goal = frame.pose == .goal
        let phase = CGFloat(frame.phase)

        func start(_ x: CGFloat, _ y: CGFloat) { c.move(to: CGPoint(x: x, y: y)) }
        func line(_ x: CGFloat, _ y: CGFloat) { c.addLine(to: CGPoint(x: x, y: y)) }
        func arc(_ a: CGFloat, _ b: CGFloat, _ x: CGFloat, _ y: CGFloat) {
            c.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: a, y: b))
        }
        func paint(_ color: Int, _ border: CGFloat = 0) {
            c.closePath()
            c.setFillColor(NSColor(hex: color).cgColor)
            c.setStrokeColor(NSColor(hex: outline).cgColor)
            c.setLineWidth(border)
            c.drawPath(using: border > 0 ? .fillStroke : .fill)
        }
        func stroke(_ width: CGFloat, _ color: Int) {
            c.setLineWidth(width)
            c.setStrokeColor(NSColor(hex: color).cgColor)
            c.strokePath()
        }
        func oval(_ x: CGFloat, _ y: CGFloat, _ a: CGFloat, _ b: CGFloat, _ color: Int, _ border: CGFloat = 0) {
            c.addEllipse(in: CGRect(x: x - a, y: y - b, width: a * 2, height: b * 2))
            paint(color, border)
        }
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat,
                 _ color: Int, _ border: CGFloat = 0) {
            c.addPath(CGPath(roundedRect: .init(x: x, y: y, width: w, height: h),
                             cornerWidth: r, cornerHeight: r, transform: nil))
            paint(color, border)
        }

        // A curled, striped tail behind the haunch.
        start(156, 78); arc(199, 83, 193, 52); arc(188, 32, 202, 34)
        arc(213, 35, 214, 56); arc(215, 99, 157, 94); paint(fur, 1.9)
        start(192, 46); arc(205, 51, 212, 42); line(214, 50); arc(205, 59, 193, 54); paint(stripe)
        start(193, 63); arc(206, 67, 213, 61); line(211, 70); arc(201, 76, 190, 70); paint(stripe)
        start(185, 75); arc(189, 83, 202, 83); arc(197, 88, 191, 89); arc(180, 88, 178, 80); paint(stripe)
        start(60, 85); arc(63, 35, 115, 28); arc(163, 19, 179, 57)
        arc(194, 92, 152, 91); line(73, 91)
        let body = c.path
        paint(fur, 2)
        c.saveGState()
        if let body { c.addPath(body); c.clip() }
        for (x, y) in [(102.0, 32.0), (125.0, 27.5), (148.0, 29.5)] {
            start(x, y); arc(x + 12, y + 9, x + 12, y + 23)
            arc(x + 15, y + 33, x + 19, y + 23); arc(x + 21, y + 10, x + 12, y - 1)
            arc(x + 6, y - 1, x, y); paint(stripe)
        }
        start(65, 88); line(82, 74); arc(102, 80, 114, 71); line(113, 76)
        arc(122, 77, 129, 69); arc(130, 79, 148, 80); line(165, 89); line(73, 90); paint(white)
        c.restoreGState()
        oval(164, 85, 19, 10, white, 1.8)
        start(169, 88); arc(172, 90, 172, 94); start(176, 87); arc(178, 89, 178, 91); stroke(1.4, outline)

        // A white muzzle, pink ear triangles and three forehead stripes.
        c.saveGState()
        if typing { c.translateBy(x: 5, y: -3 + abs(phase)) }
        start(19, 46); arc(11, 15, 20, 17); arc(28, 17, 43, 29)
        arc(60, 25, 76, 28); arc(98, 9, 100, 18); arc(104, 32, 99, 46)
        arc(119, 85, 60, 86); arc(0, 86, 19, 46); paint(fur, 2)
        start(21, 42); arc(17, 22, 21, 22); line(36, 32); arc(27, 35, 21, 42); paint(0xffc0a1)
        start(83, 31); line(96, 21); arc(99, 27, 96, 40); arc(91, 34, 83, 31); paint(0xffc0a1)
        for x: CGFloat in [46, 56, 66] {
            start(x, 29); arc(x + 3, 53, x + 7, 29); paint(stripe)
        }
        start(16, 66); arc(24, 56, 43, 59); arc(52, 60, 59, 47)
        arc(65, 60, 77, 59); arc(97, 56, 102, 66); arc(97, 85, 60, 85)
        arc(24, 85, 16, 66); paint(white)
        for side: CGFloat in [-1, 1] {
            let x = 59 + side * 20
            oval(x + side * 8, 65, 7, 3.8, blush)
            if goal {
                start(x - 6, 55); arc(x, 45, x + 6, 55); stroke(3.4, dark)
            } else {
                let gaze = typing ? 0 : phase * 2.4 + 1
                let y: CGFloat = typing ? 57 : 54
                oval(x + gaze, y, 5.2, 7, dark)
                oval(x + gaze - 1.5, y - 2.5, 1.65, 1.85, 0xfff5de)
                if typing { start(x - side * 6, 50); line(x + side * 6, 46); stroke(2.2, outline) }
            }
            let cheek = 59 + side * 34
            start(cheek, 60); arc(cheek + side * 8, 57, cheek + side * 17, 58)
            start(cheek, 65); arc(cheek + side * 10, 65, cheek + side * 16, 69); stroke(1.4, outline)
        }
        start(56, 61); arc(59, 59, 62, 61); line(59, 64); paint(0xcf643e, 1)
        start(53, 65); arc(56, 69, 59, 64); arc(62, 69, 65, 65); stroke(1.5, outline)
        oval(57, 22, 15, 10.5, 0xff951c, 1.7)
        oval(51, 19, 2, 1.5, 0xffca5b)
        start(56, 14); arc(60, 1, 73, 5); arc(68, 15, 56, 14); paint(0x99aa3e, 1.6)
        start(56, 16); line(55, 8); stroke(2, 0x865010)
        c.restoreGState()

        func paw(_ x: CGFloat, _ y: CGFloat) {
            oval(x, y, 13, 8.7, white, 1.8)
            for dx: CGFloat in [-4, 2] {
                start(x + dx, y + 3.5); arc(x + dx + 1.4, y + 5, x + dx + 1, y + 8); stroke(1.3, outline)
            }
        }
        if typing {
            box(12, 82, 117, 20, 6, 0xbf7148, 1.8)
            box(12, 80, 117, 17, 6, 0xffdbad, 1.8)
            for i in 0..<11 { box(17 + CGFloat(i) * 10, 84, 7, 4, 1, 0xb56c42) }
            for i in 0..<3 {
                let offset = CGFloat(i) * 10
                box(17 + offset, 90, 7, 4, 1, 0xb56c42)
                box(97 + offset, 90, 7, 4, 1, 0xb56c42)
            }
            box(47, 90, 47, 4, 1, 0xb56c42)
            let paws = frame.typingPaws
            paw(38, 79 + 6 * paws.left)
            paw(92, 79 + 6 * paws.right)
        } else {
            paw(32, 86)
            if goal {
                let y = 12 - 5 * phase
                box(143, y + 32, 6, 59, 3, 0xc78146, 1.6)
                box(115, y, 62, 45, 8, 0xffdf95, 2.5)
                box(119, y + 4, 54, 37, 5, 0xfff5d4)
                box(143, y + 9, 6, 17, 3, 0xd56221)
                oval(146, y + 33, 3.6, 3.6, 0xd56221)
                start(93, 83); arc(112, 82, 133, 64); line(142, 75)
                arc(120, 101, 91, 94); paint(fur, 1.7)
                paw(142, 69 - 3 * phase)
            } else { paw(84, 86) }
        }
    }
}
