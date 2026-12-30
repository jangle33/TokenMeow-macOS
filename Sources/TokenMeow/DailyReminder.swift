import Foundation
import TokenMeowCore

struct ReminderSettings: Equatable {
    var enabled = false
    var threshold: Int64 = 1_000_000
    var unit: ReminderUnit = .token

    static func parse(_ input: String) -> Int64? {
        try? ReminderUnit.token.tokens(input)
    }
}

struct ReminderStatus {
    enum Receipt: String { case local, submitted, failed }
    var settings = ReminderSettings()
    var access = ReminderAccess.querying
    var requestIssue: String?
    var receipt: Receipt?
    var reached = false
    var uncertain = false

    enum PermissionAction: String {
        case request = "申请通知权限"
        case retry = "重试申请"
        case settings = "前往系统设置"
    }

    var permissionAction: PermissionAction? {
        guard settings.enabled else { return nil }
        switch access {
        case .unknown: return .request
        case .unavailable: return .retry
        case .denied: return .settings
        case .allowed, .querying, .checking: return nil
        }
    }

    var message: String {
        guard settings.enabled else { return "开启后，达标时猫咪举牌，每天最多通知一次" }
        if uncertain { return "今日用量待核实，暂不提醒" }
        if reached {
            switch receipt {
            case .failed: return "今日已达标 · 通知发送失败，已在应用内提醒"
            case .submitted: return "今日已达标 · 已提交通知"
            case .local:
                if access == .denied || access == .unknown {
                    return "今日已达标 · 通知未授权，已在应用内提醒"
                }
                return "今日已达标 · 已在应用内提醒"
            case nil: return "今日已达标 · 仅举牌，不补发通知"
            }
        }
        return receipt != nil ? "今日已提醒，不再重复通知" : "新增用量达标时提醒，每天最多一次"
    }
}

/// The sign follows the latest trustworthy total. A separate local-date
/// receipt prevents another attempt after retries, restarts or clock rollback.
@MainActor
final class DailyReminder {
    struct Clock {
        var now: Date
        var calendar: Calendar
        static var system: Self { .init(now: .now, calendar: .current) }
    }

    private struct Reading {
        let date: String
        let asOf: Date
        let zone: TimeZone
        let online: Set<Source>
        let confirmed: Int128
        let visible: Int128

        init(_ stats: UsageStatistics) {
            let today = stats.today
            asOf = today.asOf
            zone = today.calendar.timeZone
            date = DailyReminder.key(asOf, zone)
            confirmed = stats.activity.confirmedToday
            visible = today.total?.tokens ?? 0
            online = today.liveSources
        }
    }

    private static let preference = "dailyReminder"
    private static let receipts = "dailyReminder.receipts"
    private let defaults: UserDefaults
    private let notifications: ReminderNotifications
    let clock: () -> Clock
    private var last: Reading?
    private var armedAt: Date?
    private var authorization: Task<Void, Never>?
    private var delivery: Task<Void, Never>?
    private var permissionRevision = 0
    private var accessInterruptions = 0
    private var activeReadRevision: Int?
    private(set) var status = ReminderStatus()
    var onChange: (() -> Void)?

    init(defaults: UserDefaults, notifications: ReminderNotifications, clock: @escaping () -> Clock = { .system }) {
        self.defaults = defaults
        self.notifications = notifications
        self.clock = clock
        if let config = defaults.dictionary(forKey: Self.preference),
           let text = config["threshold"] as? String, let value = ReminderSettings.parse(text) {
            let unit = (config["unit"] as? String).flatMap(ReminderUnit.init(rawValue:)) ?? .token
            status.settings = ReminderSettings(enabled: config["enabled"] as? Bool ?? false, threshold: value, unit: unit)
        }
    }

    // Gregorian civil date in the reporting zone, independent of the user's
    // display calendar. Returning to an already visited date reuses its receipt.
    nonisolated private static func key(_ date: Date, _ zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    private func current(_ reading: Reading) -> Bool {
        let time = clock()
        return time.calendar.timeZone == reading.zone && time.now >= reading.asOf &&
            Self.key(time.now, reading.zone) == reading.date
    }

    func configure(_ next: ReminderSettings) {
        let old = status.settings
        guard next.threshold > 0, old != next else { return }
        defaults.set(["threshold": String(next.threshold), "enabled": next.enabled, "unit": next.unit.rawValue],
                     forKey: Self.preference)
        status.settings = next
        // A display-only change must not invalidate an in-flight notification.
        guard old.enabled != next.enabled || old.threshold != next.threshold else { return }
        armedAt = clock().now
        delivery?.cancel()
        if !next.enabled {
            cancelAuthorization()
            status.access = .querying
            status.requestIssue = nil
        } else if !old.enabled {
            checkAuthorization(request: true)
        }
        evaluateSign()
    }

    private func cancelAuthorization() {
        // The newest task may still be waiting on an earlier system callback.
        // Discard both so that a later session cannot inherit that callback.
        authorization?.cancel()
        authorization = nil
        activeReadRevision = nil
    }

    func checkAuthorization() { checkAuthorization(request: false) }

    func requestAuthorization() {
        guard status.access == .unknown || status.access == .unavailable else { return }
        checkAuthorization(request: true)
    }

    private func checkAuthorization(request: Bool) {
        guard status.settings.enabled else { return }
        // A return from System Settings can supersede a captured result.
        // Queue one read behind the active one. More events before that read
        // starts share it. Explicit requests keep their own single decision.
        let previous = authorization
        if previous != nil {
            guard !request, status.access == .querying, activeReadRevision == permissionRevision else { return }
        }
        permissionRevision += 1
        let revision = permissionRevision
        status.access = request ? .checking : .querying
        if request { status.requestIssue = nil }
        authorization = Task { [weak self, notifications] in
            await previous?.value
            guard !Task.isCancelled else { return }
            self?.activeReadRevision = revision
            let value = await notifications.authorization(request: request)
            guard let self, !Task.isCancelled, activeReadRevision == revision else { return }
            activeReadRevision = nil
            // A read queued before a crossing may observe a denial afterwards.
            // Count that result even if a newer read owns the panel update.
            if request || value != .allowed { accessInterruptions += 1 }
            guard revision == permissionRevision else { return }
            authorization = nil
            status.access = value
            if value == .allowed || value == .denied {
                status.requestIssue = nil
            } else if request {
                status.requestIssue = value == .unavailable ? "上次申请失败，可重试" : "上次申请未得到决定，可重试"
            }
            onChange?()
        }
        if previous == nil { onChange?() }
    }

    private var receipts: [String: String] {
        get { defaults.dictionary(forKey: Self.receipts) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: Self.receipts) }
    }

    private func evaluateSign() {
        let threshold = Int128(status.settings.threshold)
        let reading = last.flatMap { current($0) ? $0 : nil }
        status.receipt = reading.flatMap { receipts[$0.date] }.flatMap(ReminderStatus.Receipt.init)
        status.reached = status.settings.enabled && (reading?.confirmed ?? 0) >= threshold
        status.uncertain = status.settings.enabled && !status.reached &&
            (reading == nil || reading?.online.isEmpty == true || (reading?.visible ?? 0) >= threshold)
        if !status.reached { delivery?.cancel() }
    }

    func clockChanged() {
        evaluateSign()
    }

    func invalidate() {
        last = nil
        evaluateSign()
    }

    /// Called before CatActivity records this snapshot's identities. An old
    /// message moved into today can change the sign, never start a notification.
    func observe(_ stats: UsageStatistics, history: CatActivity) {
        let previous = last
        let reading = Reading(stats)
        // A pre-edit read can still be in flight. Keep the activation fence
        // until a snapshot actually covers it, unless the clock moved back.
        defer {
            if let edit = armedAt, reading.asOf >= edit || clock().now < edit { armedAt = nil }
        }
        last = reading
        evaluateSign()
        let threshold = Int128(status.settings.threshold)
        guard status.reached, status.receipt == nil, let previous, previous.zone == reading.zone,
              previous.asOf < reading.asOf, previous.date <= reading.date,
              previous.date != reading.date || previous.confirmed < threshold else { return }
        let since = max(previous.asOf, armedAt ?? .distantPast)
        var fresh: Int128 = 0
        for (id, sample) in stats.activity.recent where sample.time > since {
            guard previous.online.contains(sample.source), reading.online.contains(sample.source),
                  history.isNew(id) else { continue }
            fresh += Int128(sample.tokens)
        }
        // Mixed revisions must neither account for the crossing by themselves
        // nor be needed to push a small live increment over the line.
        let prior = previous.date == reading.date ? previous.confirmed : 0
        guard reading.confirmed - fresh < threshold, fresh >= threshold - prior else { return }
        claim(reading)
    }

    private func claim(_ reading: Reading) {
        // The in-app reminder counts even if the OS cannot display a banner.
        // Reserve before suspending. Never queue yesterday's permission prompt
        // or replay a failed/uncertain submission on restart.
        receipts[reading.date] = ReminderStatus.Receipt.local.rawValue
        status.receipt = .local
        guard status.access != .checking else { return }
        delivery?.cancel()
        // An outstanding or newer settings check takes precedence over a
        // delivery read, including when the trailing check has yet to start.
        let revision = permissionRevision
        let interruptions = accessInterruptions
        let independent = authorization == nil
        delivery = Task { [weak self, notifications] in
            let access = await notifications.authorization(request: false)
            // Each passive read clears its task or is superseded before it
            // finishes. Follow replacements without starting any extra reads.
            while !Task.isCancelled, self?.status.access == .querying, let pending = self?.authorization {
                await pending.value
            }
            guard let self, !Task.isCancelled, status.reached, current(reading),
                  let latest = last, latest.date == reading.date, current(latest) else { return }
            if independent && revision == permissionRevision {
                status.access = access
                if access == .allowed || access == .denied { status.requestIssue = nil }
            } else if status.access != .allowed { return }
            guard access == .allowed else { onChange?(); return }
            // A later grant never revives an interrupted crossing.
            guard accessInterruptions == interruptions else { return }
            // Once handed to the center, an edit can no longer retract this
            // attempt. Only the preflight belongs to the cancellable slot.
            delivery = nil
            let outcome: ReminderStatus.Receipt
            do {
                try await notifications.post(day: reading.date)
                outcome = .submitted
            } catch { outcome = .failed }
            receipts[reading.date] = outcome.rawValue
            // Persist for the original day, but publish only if the latest
            // trusted reading still qualifies for that same day's sign.
            guard status.reached, let last, last.date == reading.date,
                  current(reading), current(last) else { return }
            status.receipt = outcome
            onChange?()
        }
    }

    func stop() {
        cancelAuthorization()
        invalidate()
    }
}
