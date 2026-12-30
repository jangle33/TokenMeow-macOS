import AppKit
import Testing
@testable import TokenMeow
@testable import TokenMeowCore

/// Borderless native buttons in an offscreen window. No system status item
/// or screen capture is involved, including for the performance sample.
@MainActor
private final class MenuStrip: FlippedView {
    let buttons: [NSButton]
    let dark: Bool
    private(set) var draws = 0

    init(dark: Bool) {
        self.dark = dark
        buttons = CatPose.allCases.enumerated().map { index, pose in
            let button = NSButton(frame: CGRect(x: index * 112, y: 0, width: 112, height: 24))
            button.isBordered = false
            button.imagePosition = .imageLeading
            button.contentTintColor = dark ? .white : .black
            button.image = Ink.menuCat(CatFrame(pose: pose))
            button.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
            button.attributedTitle = Ink.amountTitle("99.99M", width: 128, size: 13, style: .menu)
            return button
        }
        super.init(frame: NSRect(x: 0, y: 0, width: 448, height: 24))
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        buttons.forEach { addSubview($0) }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        draws += 1
        NSColor(hex: dark ? 0x222225 : 0xf5f5f6).setFill()
        bounds.fill()
    }
}

@MainActor
struct CatNativePreviewTests {
    private func render(_ view: NSView, scale: Int) throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * scale,
            pixelsHigh: Int(view.bounds.height) * scale, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    private func save(_ rep: NSBitmapImageRep, _ name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["TOKENMEOW_PREVIEWS"] else { return }
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"), options: .atomic)
    }

    private func previewFrame(_ pose: CatPose, _ phase: Int) -> CatFrame {
        CatFrame(pose: pose, phase: CatAnimator.gesture(pose).contains(phase) ? phase : 0)
    }

    // Render the exact mask at native pixel densities as well. AppKit may
    // cache the offscreen buttons' template at the window's backing scale.
    private func stencil(dark: Bool, scale: Int, phase: Int) throws -> NSBitmapImageRep {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 124 * scale,
            pixelsHigh: 23 * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let c = try #require(NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext)
        c.translateBy(x: 0, y: CGFloat(23 * scale))
        c.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        c.setFillColor(NSColor(hex: dark ? 0x222225 : 0xf5f5f6).cgColor)
        c.fill(CGRect(x: 0, y: 0, width: 124, height: 23))
        for (i, pose) in CatPose.allCases.enumerated() {
            c.saveGState()
            c.translateBy(x: CGFloat(31 * i + 6), y: 3)
            let slot = CGRect(x: 0, y: 0, width: 19, height: 17)
            c.clip(to: slot)
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            Ink.drawMenuMask(previewFrame(pose, phase), in: c)
            c.setBlendMode(.sourceIn)
            c.setFillColor((dark ? NSColor.white : .black).cgColor)
            c.fill(slot)
            c.endTransparencyLayer()
            c.restoreGState()
        }
        return bitmap
    }

    // Each appearance has its own window. Give pending refresh callbacks
    // a main-actor turn between these independent, synchronous AppKit passes.
    @Test func fixedMenuCanvasStaticPosesAndAnimationFrames() async throws {
        for dark in [false, true] {
            await Task.yield()
            try await withAppKit {
                let window = UsagePanel()
                let strip = MenuStrip(dark: dark)
                window.setContentSize(strip.bounds.size)
                window.contentView = strip
                let theme = dark ? "dark" : "light"
                let original = strip.buttons.map(\.intrinsicContentSize)
                for phase in [0, -1, 1] {
                    for (button, pose) in zip(strip.buttons, CatPose.allCases) {
                        let frame = previewFrame(pose, phase)
                        let image = Ink.menuCat(frame)
                        button.image = image
                        #expect(image.isTemplate && image.size == CGSize(width: 19, height: 17))
                        #expect(image.accessibilityDescription == pose.description)
                        #expect(button.title.trimmingCharacters(in: .whitespaces) == "99.99M")
                        #expect(button.frame.size == CGSize(width: 112, height: 24))
                    }
                    #expect(strip.buttons.map(\.intrinsicContentSize) == original)
                    for scale in [1, 2, 6] {
                        try save(stencil(dark: dark, scale: scale, phase: phase), "stencil-\(theme)-\(scale)x-phase\(phase)")
                    }
                    for scale in [1, 2] {
                        let bitmap = try render(strip, scale: scale)
                        try save(bitmap, "menu-\(theme)-\(scale)x-phase\(phase)")
                        var signatures = Set<Data>()
                        let bytes = try #require(bitmap.bitmapData)
                        for column in 0..<4 {
                            var pixels = Data()
                            for row in 0..<bitmap.pixelsHigh {
                                let start = row * bitmap.bytesPerRow + column * 112 * scale * 4
                                pixels.append(bytes.advanced(by: start), count: 112 * scale * 4)
                            }
                            signatures.insert(pixels)
                        }
                        #expect(signatures.count == 4)
                    }
                }
                for amount: Int128 in [999_999, 1_077_500, 293_000_000, .max] {
                    for button in strip.buttons {
                        button.attributedTitle = Ink.amountTitle(TokenText.compact(amount), width: 76, size: 13, style: .menu)
                        #expect(button.attributedTitle.size().width <= 76)
                    }
                    #expect(Set(strip.buttons.map { $0.intrinsicContentSize.width }).count == 1)
                }
                try save(render(strip, scale: 2), "menu-\(theme)-narrow")
            }
        }
    }

    @Test func posesKeepPanelLayoutAndTodayReading() async throws {
        let appearances: [(String, Bool, NSAppearance.Name)] = [
            ("light", false, .aqua), ("dark", false, .darkAqua), ("narrow-dark", true, .darkAqua)
        ]
        for (theme, narrow, appearance) in appearances {
            await Task.yield()
            try await withAppKit {
                let preview = NativePreviewTests()
                let f = try preview.fixture(width: narrow ? 294 : 368, height: narrow ? 420 : 604)
                f.view.appearance = NSAppearance(named: appearance)
                var display = try Examples.trend()
                f.open(display)
                let layout = f.view.frame
                let number = f.view.metrics.number
                for (index, pose) in CatPose.allCases.enumerated() {
                    display.cat = pose
                    f.view.update(display, login: .init())
                    #expect(f.view.frame == layout && f.view.metrics.number == number)
                    #expect(f.view.display.today == "128.4K")
                    #expect(f.view.comparisonLabel.stringValue.contains("减少 30.5%"))
                    for phase in [0, -1, 1] {
                        f.view.showCat(previewFrame(pose, phase))
                        if phase == 0 || theme == "light" || (theme == "dark" && pose == .typing) {
                            try save(render(f.view, scale: 2), "cat-\(theme)-\(index)-phase\(phase)")
                        }
                    }
                }
                f.view.act(.period(.last7Days))
                try f.button("day-5").performClick(nil)
                try f.button("row-0").performClick(nil)
                let expanded = f.view.expandedModel
                display.cat = .typing
                f.view.update(display, login: .init())
                #expect(f.view.selectedDay?.tick == "1/4" && f.view.expandedModel == expanded && expanded != nil)
                #expect(f.view.display.today == "128.4K")
                try save(render(f.view, scale: 2), "cat-selected-" + theme)
            }
        }
    }

    @Test func menuAndPanelPressTheSameKeyInEveryTypingPhase() async throws {
        try await withAppKit {
            let f = try NativePreviewTests().fixture()
            var display = try Examples.trend()
            display.cat = .typing
            f.open(display)
            let rect = f.view.metrics.cat
            for phase in [0, 1, -1] {
                let mask = try stencil(dark: false, scale: 6, phase: phase)
                f.view.showCat(CatFrame(pose: .typing, phase: phase))
                let panel = try render(f.view, scale: 2)
                for left in [true, false] {
                    // The raised paw fills the space just under the chin in
                    // the mask. The lowered paw covers a brown key in the panel.
                    let x = (68 + (left ? 4.25 : 14.75)) * 6
                    let gap = try #require(mask.colorAt(x: Int(x), y: Int((3 + 10.9) * 6)))
                    let keyX = rect.minX + rect.width * (left ? 38 : 92) / 220
                    let keyY = rect.minY + rect.height * 85.5 / 110
                    let key = try #require(panel.colorAt(x: Int(keyX * 2), y: Int(keyY * 2)))
                    let lowered = left == (phase >= 0)
                    #expect((gap.redComponent > 0.5) == lowered)
                    #expect((key.greenComponent > 0.8) == lowered)
                }
            }
        }
    }

    @Test func motionPreferenceAndReducedMotionAreIndependent() async throws {
        try await withAppKit {
            let suite = FileManager.default.temporaryDirectory.appendingPathComponent("CatPreferences-" + UUID().uuidString).path
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let preference = CatMotion(defaults: defaults)
            #expect(preference.enabled)
            let preview = NativePreviewTests()
            let f = try preview.fixture(width: 294, height: 420)
            f.view.appearance = NSAppearance(named: .darkAqua)
            let display = try Examples.trend()
            f.open(display)
            f.view.onCommand = { [weak f] action in
                guard action == .motion, let f else { return }
                preference.enabled.toggle()
                f.view.motionEnabled = preference.enabled
                f.view.update(display, login: .init())
            }
            f.view.act(.settings)
            try f.press("motion") {}
            let fresh = try #require(UserDefaults(suiteName: suite))
            #expect(!CatMotion(defaults: fresh).enabled)
            #expect(try f.button("motion").title.contains("静态姿势"))
            try preview.capture(f.view, "cat-settings-off")
            try f.button("motion").performClick(nil)
            f.view.reducedMotion = true
            f.view.update(display, login: .init())
            #expect(preference.enabled)
            #expect(try f.button("motion").title.contains("减少动态效果"))
            try preview.capture(f.view, "cat-settings-reduced")
        }
    }
}

extension CatNativePreviewTests {
    @Test func staticModeCancelsGesturesAndRepeatUpdatesStayStill() async throws {
        try await withAppKit {
            let animator = CatAnimator()
            defer { animator.stop() }
            var frames: [CatFrame] = []
            animator.onFrame = { frames.append($0) }
            for (enabled, reduced) in [(false, false), (true, true)] {
                frames.removeAll()
                for pose in CatPose.allCases {
                    animator.show(pose, enabled: enabled, reduced: reduced)
                    animator.show(pose, enabled: enabled, reduced: reduced)
                    #expect(!animator.running)
                }
                #expect(frames == CatPose.allCases.map { CatFrame(pose: $0) })
                animator.show(.typing, enabled: true, reduced: false)
                #expect(animator.running)
                animator.show(.typing, enabled: enabled, reduced: reduced)
                #expect(!animator.running && animator.frame == CatFrame(pose: .typing))
                animator.show(.typing, enabled: true, reduced: false)
                #expect(animator.running && animator.frame == CatFrame(pose: .typing, phase: 1))
            }
            animator.show(.resting, enabled: true, reduced: false)
            #expect(!animator.running)
            for pose in [CatPose.watching, .typing, .goal] {
                let steps = CatAnimator.gesture(pose)
                if pose == .typing { #expect(steps == [1, -1]) }
                else { #expect(steps.last == 0 && steps.count <= 6) }
                #expect(steps.contains(1))
            }
            if let directory = ProcessInfo.processInfo.environment["TOKENMEOW_PREVIEWS"] {
                try measureGestures(in: URL(fileURLWithPath: directory))
            }
        }
    }

    @Test func typingSurvivesRefreshAndRestartsOnlyWhenAllowed() async throws {
        try await withAppKit {
            let animator = CatAnimator()
            defer { animator.stop() }
            var phases = [Int]()
            animator.onFrame = { phases.append($0.phase) }
            animator.show(.typing, enabled: true, reduced: false)
            for beat in 0..<32 {
                animator.show(.typing, enabled: true, reduced: false)
                #expect(animator.running && phases.count == beat + 1)
                #expect(animator.frame?.phase == (beat.isMultiple(of: 2) ? 1 : -1))
                animator.advance()
            }
            for (enabled, reduced) in [(false, false), (true, true), (false, true)] {
                animator.show(.typing, enabled: enabled, reduced: reduced)
                let count = phases.count
                animator.advance()
                #expect(!animator.running && phases.last == 0 && phases.count == count)
                animator.show(.typing, enabled: true, reduced: false)
                animator.advance()
                #expect(animator.running && phases.suffix(2) == [1, -1])
            }
            animator.stop()
            let count = phases.count
            animator.advance()
            #expect(!animator.running && phases.count == count)
        }
    }

    @Test func finiteGesturesInterruptTypingAndSettleBeforeReturning() async throws {
        try await withAppKit {
            let animator = CatAnimator()
            defer { animator.stop() }
            var frames: [CatFrame] = []
            animator.onFrame = { frames.append($0) }
            for (pose, phases) in [(CatPose.goal, [0, 1, 0, 1, 0]),
                                   (.watching, [0, -1, 0, 1, 0]), (.resting, [0])] {
                animator.show(.typing, enabled: true, reduced: false)
                animator.advance()
                #expect(animator.frame == CatFrame(pose: .typing, phase: -1))
                frames.removeAll()
                animator.show(pose, enabled: true, reduced: false)
                for _ in 0..<8 {
                    animator.show(pose, enabled: true, reduced: false)
                    animator.advance()
                }
                #expect(frames == phases.map { CatFrame(pose: pose, phase: $0) })
                #expect(!animator.running)
            }
            animator.show(.goal, enabled: true, reduced: false)
            animator.advance()
            animator.show(.typing, enabled: true, reduced: false)
            animator.advance()
            #expect(animator.running && animator.frame == CatFrame(pose: .typing, phase: -1))
        }
    }

    @Test func latePanelOpenKeepsTheActiveKey() async throws {
        try await withAppKit {
            let f = try NativePreviewTests().fixture(width: 294, height: 420)
            var display = try Examples.trend()
            display.cat = .typing
            let animator = CatAnimator()
            defer { animator.stop() }
            animator.onFrame = { f.view.showCat($0) }
            animator.show(.typing, enabled: true, reduced: false)
            // Test invalidation before building the panel. After a rebuild its
            // subviews can already be dirty for reasons unrelated to the cat.
            try #require(!f.window.isVisible)
            f.view.needsDisplay = false
            let wasDirty = f.view.needsDisplay
            animator.advance()
            #expect(f.view.needsDisplay == wasDirty)
            for left in [false, true, false] {
                f.open(display)
                let rect = f.view.metrics.cat
                let panel = try render(f.view, scale: 2)
                for (x, down) in [(38.0, left), (92.0, !left)] {
                    let key = try #require(panel.colorAt(x: Int(2 * (rect.minX + x * rect.width / 220)),
                                                         y: Int(2 * (rect.minY + 85.5 * rect.height / 110))))
                    #expect((key.greenComponent > 0.8) == down)
                }
                f.view.dismiss()
                animator.advance()
            }
        }
    }

    // Only an explicit offline preview export runs the real timers. The
    // regression suite checks the state transitions without timing assumptions.
    private func measureGestures(in directory: URL) throws {
        let strip = MenuStrip(dark: false)
        let window = UsagePanel()
        window.setContentSize(strip.bounds.size)
        window.contentView = strip
        let bitmap = try render(strip, scale: 2)
        let animator = CatAnimator()
        defer { animator.stop() }
        var observations = [String]()
        var phases = [Int]()
        var elapsed = [Double]()
        let clock = ProcessInfo.processInfo
        var start = clock.systemUptime
        animator.onFrame = { frame in
            let t = clock.systemUptime
            strip.buttons[0].image = Ink.menuCat(frame)
            strip.cacheDisplay(in: strip.bounds, to: bitmap)
            phases.append(frame.phase)
            elapsed.append((clock.systemUptime - t) * 1000)
            observations.append("\(frame.pose) phase=\(frame.phase) at=\(Int((t - start) * 1000))ms")
        }
        for pose in CatPose.allCases {
            phases.removeAll()
            start = clock.systemUptime
            animator.show(pose, enabled: true, reduced: false)
            if animator.running { CFRunLoopRunInMode(.defaultMode, 1.25, false) }
            if pose == .typing {
                let count = phases.count
                #expect(animator.running && count > 6)
                animator.show(pose, enabled: true, reduced: false)
                #expect(phases.count == count)
                CFRunLoopRunInMode(.defaultMode, 1, false)
                #expect(animator.running && phases.count > count)
                #expect(phases == phases.indices.map { $0.isMultiple(of: 2) ? 1 : -1 })
                animator.show(pose, enabled: false, reduced: false)
                #expect(phases.last == 0)
            } else {
                #expect(phases == [0] + CatAnimator.gesture(pose))
            }
            #expect(!animator.running)
            let idle = strip.draws
            let idleStart = clock.systemUptime
            animator.show(pose, enabled: pose != .typing, reduced: false)
            CFRunLoopRunInMode(.defaultMode, 1, false)
            let ms = Int((clock.systemUptime - idleStart) * 1000)
            observations.append("\(pose) idle=\(ms)ms extraDraws=\(strip.draws - idle) timer=\(animator.running)")
            #expect(strip.draws == idle)
        }
        #expect(strip.draws >= elapsed.count)
        observations.append("2x offscreen four-button strip draws=\(elapsed.count), ms=\(elapsed)")
        try observations.joined(separator: "\n").write(to: directory.appendingPathComponent("performance.txt"),
                                                     atomically: true, encoding: .utf8)
    }
}
