import AppKit
import TokenMeowCore

@MainActor
final class RefreshCycle: NSObject {
    private let read: @Sendable () async throws -> UsageStatistics
    private let reminder: DailyReminder?
    private var periodic: Timer?
    private var midnight: Timer?
    private var task: Task<Void, Never>?
    private var repeatAfterFlight = false
    private var state = UsageDisplay()
    private var recent = CatActivity()
    private var goalDay: LocalDay?
    var onDisplay: ((UsageDisplay) -> Void)?

    override convenience init() {
        let collector = Collector()
        let reminder = DailyReminder(defaults: .standard, notifications: SystemReminderNotifications())
        self.init(reminder: reminder) {
            let snapshot = await collector.refresh()
            return try snapshot.statistics()
        }
    }

    init(reminder: DailyReminder? = nil, read: @escaping @Sendable () async throws -> UsageStatistics) {
        self.read = read
        self.reminder = reminder
        super.init()
        reminder?.onChange = { [weak self] in self?.publish() }
    }

    func configureReminder(_ settings: ReminderSettings) {
        reminder?.configure(settings)
        publish()
    }

    func checkPermission() { reminder?.checkAuthorization() }
    func requestPermission() { reminder?.requestAuthorization() }

    private func publish() {
        if let reminder {
            state.reminder = reminder.status
            if let report = state.statistics?.today {
                setGoalReached(reminder.status.reached, for: LocalDay(report.asOf, in: report.calendar))
                return
            }
        }
        state.cat = goalDay == nil ? recent.pose : .goal
        onDisplay?(state)
    }

    func start(interval: TimeInterval = 60) {
        let center = NotificationCenter.default
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange,
                     .NSSystemClockDidChange, NSLocale.currentLocaleDidChangeNotification] {
            center.addObserver(self, selector: #selector(clockChanged), name: name, object: nil)
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(clockChanged),
                                                         name: NSWorkspace.didWakeNotification, object: nil)
        let timer = Timer(timeInterval: interval, target: self, selector: #selector(automatic), userInfo: nil, repeats: true)
        timer.tolerance = interval * 0.05
        RunLoop.main.add(timer, forMode: .common)
        periodic = timer
        checkPermission()
        scheduleMidnight()
        refresh()
    }

    private func scheduleMidnight() {
        midnight?.invalidate()
        guard let next = Calendar.current.dateInterval(of: .day, for: .now)?.end else { return }
        let timer = Timer(fireAt: next, interval: 0, target: self, selector: #selector(clockChanged),
                          userInfo: nil, repeats: false)
        midnight = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func automatic() {
        activity.debug("Automatic refresh")
        refresh()
    }

    @objc nonisolated private func clockChanged() {
        Task { @MainActor [weak self] in self?.calendarChanged() }
    }

    func calendarChanged() {
        guard periodic != nil else { return }
        scheduleMidnight()
        recent.interrupt()
        reminder?.clockChanged()
        let clock = reminder?.clock() ?? .system
        if let report = state.statistics?.today,
           !clock.calendar.isDate(report.asOf, inSameDayAs: clock.now) || report.calendar != clock.calendar {
            state.statistics = nil
            state.updated = nil
            goalDay = nil
        }
        if task != nil {
            repeatAfterFlight = true
            publish()
        }
        else { refresh() }
    }

    /// A reminder belongs to one reported local date. A late event from
    /// yesterday cannot raise or dismiss today's sign.
    func setGoalReached(_ reached: Bool, for day: LocalDay) {
        guard let report = state.statistics?.today,
              LocalDay(report.asOf, in: report.calendar) == day else { return }
        goalDay = reached ? day : nil
        state.cat = reached ? .goal : recent.pose
        onDisplay?(state)
    }

    func refresh() {
        guard task == nil else { return }
        state.refreshing = true
        state.failed = false
        let read = self.read
        task = Task { [weak self] in
            let result = await Task.detached(priority: .utility, operation: read).result
            guard let self, !Task.isCancelled else { return }
            task = nil
            if repeatAfterFlight {
                repeatAfterFlight = false
                refresh()
                return
            }
            state.refreshing = false
            switch result {
            case let .success(stats):
                reminder?.observe(stats, history: recent)
                recent.update(stats)
                if goalDay != LocalDay(stats.today.asOf, in: stats.today.calendar) { goalDay = nil }
                state.statistics = stats
                state.updated = stats.today.asOf
                if stats.last30Days.total != nil { activity.debug("Observed local history") }
                else { activity.debug("No visible history") }
            case .failure:
                reminder?.invalidate()
                recent.interrupt()
                state.failed = true
                activity.error("Could not compute calendar statistics")
            }
            publish()
        }
        // Claim the in-flight slot before publishing to synchronous observers.
        publish()
    }

    func stop() {
        periodic?.invalidate()
        periodic = nil
        midnight?.invalidate()
        task?.cancel()
        task = nil
        repeatAfterFlight = false
        reminder?.stop()
        recent = CatActivity()
        goalDay = nil
        state.cat = .resting
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
}
