import UserNotifications

enum ReminderAccess {
    case querying, unknown, checking, allowed, denied, unavailable

    var explanation: String {
        switch self {
        case .querying: "正在查询通知权限…"
        case .unknown: "尚未授权 · 仅应用内提醒"
        case .checking: "正在申请通知权限…"
        case .allowed: "已允许系统通知"
        case .denied: "通知已关闭 · 仅应用内提醒"
        case .unavailable: "通知异常 · 仅应用内提醒"
        }
    }
}

@MainActor
protocol ReminderNotifications: AnyObject {
    func authorization(request: Bool) async -> ReminderAccess
    func post(day: String) async throws
}

// Keep the SDK objects on the queue that supplied them. The center may call
// any completion on a background queue, including during a cold launch.
protocol ReminderNotificationSettings {
    var authorizationStatus: UNAuthorizationStatus { get }
}

extension UNNotificationSettings: ReminderNotificationSettings {}

@MainActor
protocol ReminderCenter: AnyObject {
    associatedtype Settings: ReminderNotificationSettings
    var delegate: (any UNUserNotificationCenterDelegate)? { get set }
    func getNotificationSettings(completionHandler: @escaping @Sendable (Settings) -> Void)
    func requestAuthorization(options: UNAuthorizationOptions,
                              completionHandler: @escaping @Sendable (Bool, Error?) -> Void)
    func add(_ request: UNNotificationRequest, withCompletionHandler completionHandler: (@Sendable (Error?) -> Void)?)
}

extension UNUserNotificationCenter: ReminderCenter {}

private extension ReminderCenter {
    func readStatus() async -> UNAuthorizationStatus {
        await withCheckedContinuation { completion in
            getNotificationSettings { @Sendable settings in
                completion.resume(returning: settings.authorizationStatus)
            }
        }
    }
}

/// Only the application creates this adapter. The notification contains no
/// counts, source names, models, or identifying information from the ledger.
@MainActor
final class SystemReminderNotifications: NSObject, ReminderNotifications, UNUserNotificationCenterDelegate {
    private let makeCenter: () -> any ReminderCenter
    private lazy var center = makeCenter()
    private var promptWaiters: [CheckedContinuation<ReminderAccess, Never>]?

    init(center: @escaping () -> any ReminderCenter = { UNUserNotificationCenter.current() }) {
        makeCenter = center
    }

    func authorization(request: Bool) async -> ReminderAccess {
        center.delegate = self
        if request, promptWaiters != nil {
            return await withCheckedContinuation { promptWaiters?.append($0) }
        }
        let status = await center.readStatus()
        guard request, status == .notDetermined, !Task.isCancelled else { return Self.access(status) }

        // A user can disable and re-enable while the OS is still deciding.
        // Share that single system request even if the first caller was cancelled.
        if promptWaiters != nil {
            return await withCheckedContinuation { promptWaiters?.append($0) }
        }
        promptWaiters = []
        let result: ReminderAccess
        do {
            try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, Error>) in
                center.requestAuthorization(options: [.alert]) { @Sendable _, error in
                    if let error { completion.resume(throwing: error) }
                    else { completion.resume() }
                }
            }
            result = Self.access(await center.readStatus())
        } catch { result = .unavailable }
        for waiter in promptWaiters ?? [] { waiter.resume(returning: result) }
        promptWaiters = nil
        return result
    }

    private static func access(_ status: UNAuthorizationStatus) -> ReminderAccess {
        switch status {
        case .authorized, .provisional: return .allowed
        case .denied: return .denied
        case .notDetermined: return .unknown
        default: return .unavailable
        }
    }

    func post(day: String) async throws {
        let content = UNMutableNotificationContent()
        content.title = "Token喵 · 每日提醒"
        content.body = "今日 Token 用量已达到设定值。"
        let request = UNNotificationRequest(identifier: "TokenMeow.daily." + day, content: content, trigger: nil)
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, Error>) in
            center.add(request) { @Sendable error in
                if let error { completion.resume(throwing: error) }
                else { completion.resume() }
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                           willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}
