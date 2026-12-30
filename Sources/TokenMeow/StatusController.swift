import AppKit
import ServiceManagement
import OSLog
import TokenMeowCore

let activity = Logger(subsystem: "app.tokenmeow.TokenMeow", category: "lifecycle")

final class UsagePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var handleKey: ((NSEvent) -> Bool)?
    var lostKey: (() -> Void)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        animationBehavior = .none
        sharingType = .none
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handleKey?(event) == true { return }
        super.sendEvent(event)
    }
    override func resignKey() {
        super.resignKey()
        lostKey?()
    }
    override func orderOut(_ sender: Any?) {
        (contentView as? PanelContent)?.dismiss()
        super.orderOut(sender)
    }
}

@MainActor
final class StatusController: NSObject {
    private static let catOnlyKey = "menuBarCatOnly"
    private let defaults: UserDefaults
    let item: NSStatusItem
    let panel = UsagePanel()
    let content: PanelContent
    var onSettings: (() -> Void)?
    var onRefresh: (() -> Void)?
    private var display = UsageDisplay()
    private var login = LoginInfo()
    private var anchor: CGRect = .zero
    private var area: CGRect = .zero
    private var closing = false
    private var outsideClick: Any?
    private var localEvents: Any?
    private var statusTracking: AmountTracking?
    private let animator = CatAnimator()
    private let motion: CatMotion

    init(artwork: NSImage, defaults: UserDefaults = .standard,
         makeItem: (CGFloat) -> NSStatusItem = { NSStatusBar.system.statusItem(withLength: $0) }) {
        self.defaults = defaults
        motion = CatMotion(defaults: defaults)
        // Read before creating the item, including on the first loading frame.
        let catOnly = defaults.bool(forKey: Self.catOnlyKey)
        item = makeItem(catOnly ? NSStatusItem.squareLength : NSStatusItem.variableLength)
        content = PanelContent(artwork: artwork)
        content.catOnly = catOnly
        super.init()
        panel.contentView = content
        content.onResize = { [weak self] size in self?.place(size) }
        content.onCommand = { [weak self] action in self?.command(action) }
        panel.lostKey = { [weak self] in
            guard let self, panel.isVisible else { return }
            // The status button handles its own mouse-down toggle.
            if NSEvent.pressedMouseButtons & 1 != 0 && buttonFrame.contains(NSEvent.mouseLocation) { return }
            close()
        }
        panel.handleKey = { [weak self] in self?.key($0) ?? false }
        if let button = item.button {
            statusTracking = AmountTracking(button, hints: content.hints)
            animator.onFrame = { [weak self, weak button] frame in
                button?.image = Ink.menuCat(frame)
                self?.content.showCat(frame)
            }
            button.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
            button.target = self
            button.action = #selector(toggle)
            button.sendAction(on: .leftMouseDown)
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(motionChanged),
                name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
            update(display)
        }
    }

    /// The menu has one text policy for the button, hover card and accessibility.
    /// The panel always gets the full snapshot, including in cat-only mode.
    @discardableResult
    static func bindMenu(_ button: NSButton, display: UsageDisplay, catOnly: Bool = false) -> String {
        let action = "点击打开或收起面板"
        button.toolTip = nil
        button.attributedAlternateTitle = NSAttributedString(string: "")
        button.setAccessibilityHelp(action)
        if catOnly {
            // NSStatusBarButton resets its image position when its title clears.
            button.attributedTitle = NSAttributedString(string: "")
            button.imagePosition = .imageOnly
            button.setAccessibilityTitle(nil)
            button.setAccessibilityLabel("Token喵，" + display.cat.description)
            button.setAccessibilityValue(nil)
            return display.cat.description + "\n" + action
        }
        button.attributedTitle = Ink.amountTitle(display.today, width: 128, size: 13, style: .menu)
        button.imagePosition = .imageLeading
        button.setAccessibilityLabel("Token喵，今日用量，" + display.cat.description)
        let hint = display.statusHint
        button.setAccessibilityValue(hint)
        return hint
    }

    func update(_ next: UsageDisplay) {
        content.hints.dismiss()
        display = next
        updateMotion(refreshSettings: false)
        if let button = item.button {
            let hint = Self.bindMenu(button, display: display, catOnly: content.catOnly)
            statusTracking?.text = hint
        }
        if panel.isVisible { content.update(display, login: login) }
    }

    @objc nonisolated private func motionChanged() {
        Task { @MainActor [weak self] in self?.updateMotion() }
    }

    private func updateMotion(refreshSettings: Bool = true) {
        content.motionEnabled = motion.enabled
        content.reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        animator.show(display.cat, enabled: content.motionEnabled, reduced: content.reducedMotion)
        if refreshSettings && panel.isVisible && content.page == .settings { content.update(display, login: login) }
    }

    @objc func toggle() {
        if panel.isVisible { close(); return }
        guard let button = item.button, let window = button.window,
              let screen = window.screen ?? NSScreen.main else { return }
        anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        area = screen.visibleFrame.insetBy(dx: 8, dy: 6)
        let height = min(area.height, max(0, anchor.minY - 5 - area.minY))
        let limit = CGSize(width: area.width, height: height > 265 ? height : area.height)
        login = .current()
        content.show(limit: limit, display: display, login: login)
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(nil)
        observeDismissal()
        button.highlight(true)
        if panel.isVisible { activity.debug("Panel opened") }
    }

    private func observeDismissal() {
        // A nonactivating panel may be visible before it has ever been key.
        // Only observe the fact of an outside click, never global keys or event data.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            self?.close()
        }
        localEvents = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown)) { [weak self] event in
            guard let self, panel.isVisible else { return event }
            if event.type == .keyDown {
                if event.window !== panel, key(event) { return nil }
            } else if event.window !== panel && event.window !== item.button?.window {
                close()
            }
            return event
        }
    }

    // The menu can change width with the panel open.
    private var buttonFrame: CGRect {
        guard let button = item.button, let window = button.window else { return anchor }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func place(_ size: CGSize) {
        anchor = buttonFrame
        let x = min(max(area.minX, anchor.midX - size.width / 2), area.maxX - size.width)
        let y = max(area.minY, min(anchor.minY - 5, area.maxY) - size.height)
        panel.setFrame(CGRect(origin: CGPoint(x: floor(x), y: floor(y)), size: size), display: true)
        panel.invalidateShadow()
    }

    func close() {
        content.hints.dismiss()
        guard !closing && panel.isVisible else { return }
        closing = true
        defer { closing = false }
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        if let localEvents { NSEvent.removeMonitor(localEvents) }
        outsideClick = nil
        localEvents = nil
        panel.orderOut(nil)
        item.button?.highlight(false)
        activity.debug("Panel closed")
    }

    private func command(_ action: PanelAction) {
        switch action {
        case .refresh:
            if !display.refreshing { onRefresh?() }
        case .settings:
            login = .current()
            onSettings?()
            content.update(display, login: login)
        case .catOnly:
            content.catOnly.toggle()
            // Dismiss old hovers and rebind the latest reading before resizing.
            update(display)
            item.length = content.catOnly ? NSStatusItem.squareLength : NSStatusItem.variableLength
            defaults.set(content.catOnly, forKey: Self.catOnlyKey)
        case .motion:
            motion.enabled.toggle()
            updateMotion()
        case .login:
            login = .toggle()
            content.update(display, login: login)
        case .approval:
            close()
            SMAppService.openSystemSettingsLoginItems()
        case .quit:
            NSApp.terminate(nil)
        default: break
        }
    }

    private func key(_ event: NSEvent) -> Bool {
        if content.page == .settings, content.reminderEditor.field.currentEditor() != nil {
            // A menu-bar application has no Edit menu to route field shortcuts.
            if event.modifierFlags.contains(.command) {
                let actions = ["a": #selector(NSText.selectAll(_:)), "c": #selector(NSText.copy(_:)),
                               "x": #selector(NSText.cut(_:)), "v": #selector(NSText.paste(_:))]
                if let key = event.charactersIgnoringModifiers, let action = actions[key] {
                    return NSApp.sendAction(action, to: panel.firstResponder, from: panel)
                }
            } else if ![48, 53].contains(event.keyCode) { return false }
        }
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers {
            case "q": command(.quit)
            case "r": command(.refresh)
            case ",": content.act(.settings)
            case "1", "2", "3":
                if content.page != .breakdown { content.act(.back) }
                let index = event.charactersIgnoringModifiers == "1" ? 0 : event.charactersIgnoringModifiers == "2" ? 1 : 2
                content.act(.period(UsagePeriod.allCases[index]))
            default: return false
            }
            return true
        }
        switch event.keyCode {
        case 53: close()
        case 48: content.focusNext(backwards: event.modifierFlags.contains(.shift), rowsOnly: false)
        case 125, 126: content.focusNext(backwards: event.keyCode == 126, rowsOnly: true)
        case 36, 49, 76: (panel.firstResponder as? PanelButton)?.performClick(nil)
        case 123, 124:
            guard content.page == .breakdown else { content.act(.back); return true }
            if content.moveInChart(backwards: event.keyCode == 123) { return true }
            let all = UsagePeriod.allCases
            let i = all.firstIndex(of: content.period) ?? 0
            content.act(.period(all[(i + (event.keyCode == 123 ? -1 : 1) + all.count) % all.count]))
        default: return false
        }
        return true
    }

    func stop() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        animator.stop()
        content.hints.dismiss()
        if panel.isVisible { close() }
        item.statusBar?.removeStatusItem(item)
    }
}
