import AppKit

@MainActor
final class Application: NSObject, NSApplicationDelegate {
    private let refresh = RefreshCycle()
    private var status: StatusController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let identifier = Bundle.main.bundleIdentifier {
            let current = NSRunningApplication.current
            let instances = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            if instances.contains(where: { other in
                guard other.processIdentifier != current.processIdentifier, !other.isTerminated else { return false }
                if let earlier = other.launchDate, let now = current.launchDate, earlier != now { return earlier < now }
                return other.processIdentifier < current.processIdentifier
            }) {
                NSApp.terminate(nil)
                return
            }
        }
        guard let url = Bundle.main.url(forResource: "OrangeNap", withExtension: "png"),
              let artwork = NSImage(contentsOf: url), artwork.isValid else {
            activity.error("Application artwork unavailable")
            let alert = NSAlert()
            alert.messageText = "Token喵 缺少插画资源"
            alert.informativeText = "请从完整的 TokenMeow.app 启动。"
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        let status = StatusController(artwork: artwork)
        self.status = status
        status.onRefresh = { [weak self] in self?.refresh.refresh() }
        status.content.onReminder = { [weak self] in self?.refresh.configureReminder($0) }
        status.content.onRequestPermission = { [weak self] in self?.refresh.requestPermission() }
        status.content.openNotificationSettings = {
            NotificationSettingsLink.open(bundleID: Bundle.main.bundleIdentifier) { NSWorkspace.shared.open($0) }
        }
        status.onSettings = { [weak self] in self?.refresh.checkPermission() }
        refresh.onDisplay = { [weak status] state in
            status?.update(state)
            if !state.refreshing, state.statistics != nil, status?.item.button?.window != nil {
                activity.debug("Menu item ready")
            }
        }
        refresh.start()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        status?.toggle()
        return false
    }

    func applicationDidResignActive(_ notification: Notification) {
        status?.close()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if let panel = status?.panel, panel.isVisible { panel.makeKey() }
        refresh.checkPermission()
    }

    func applicationWillTerminate(_ notification: Notification) {
        refresh.stop()
        status?.stop()
        activity.debug("Stopped")
    }
}

@main
enum TokenMeow {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = Application()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

/// Treat the app-specific URL as a hint. macOS may only open the pane, so
/// the denied state also shows the manual path, even when open returns true.
enum NotificationSettingsLink {
    @MainActor static func open(bundleID: String?, using openURL: (URL) -> Bool) -> Bool {
        var link = URLComponents()
        link.scheme = "x-apple.systempreferences"
        link.path = "com.apple.Notifications-Settings.extension"
        if let bundleID, !bundleID.isEmpty {
            link.queryItems = [URLQueryItem(name: "id", value: bundleID)]
        }
        guard let url = link.url else { return false }
        return openURL(url)
    }
}
