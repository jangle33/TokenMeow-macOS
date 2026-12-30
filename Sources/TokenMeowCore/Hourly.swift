import Foundation

/// An actual, half-open interval on the local clock. The two occurrences of a
/// repeated hour have distinct instants, even when their clock labels match.
public struct HourSlot: Sendable, Equatable {
    public let range: Range<Date>
    public let zone: String
    public let hour: Int
    public let minute: Int
    public let utcOffset: Int
    public private(set) var occurrence: Int?

    static func day(containing now: Date, calendar: Calendar) throws -> [HourSlot] {
        guard let day = calendar.dateInterval(of: .day, for: now), day.start <= now, now < day.end
        else { throw StatisticsError.invalidCalendarRange }
        let zone = calendar.timeZone
        var cursor = day.start
        var transition = zone.nextDaylightSavingTimeTransition(after: cursor)
        var slots = [HourSlot]()
        while cursor < day.end {
            let time = calendar.dateComponents([.hour, .minute, .second], from: cursor)
            guard let hour = time.hour, let minute = time.minute, let second = time.second
            else { throw StatisticsError.invalidCalendarRange }
            // Stop at an offset change, then realign to the next civil hour.
            // This also handles a half-hour jump and a missing midnight.
            let remaining = 3600 - minute * 60 - second
            var end = min(day.end, cursor.addingTimeInterval(TimeInterval(remaining)))
            if let change = transition, change <= end {
                end = change
                transition = zone.nextDaylightSavingTimeTransition(after: change)
            }
            guard end > cursor else { throw StatisticsError.invalidCalendarRange }
            slots.append(HourSlot(range: cursor..<end, zone: zone.identifier, hour: hour,
                                  minute: minute, utcOffset: zone.secondsFromGMT(for: cursor)))
            cursor = end
        }
        for group in Dictionary(grouping: slots.indices, by: { slots[$0].hour }).values where group.count > 1 {
            for (index, slot) in group.enumerated() { slots[slot].occurrence = index + 1 }
        }
        return slots
    }
}

public struct HourUsage: Sendable, Equatable {
    public enum Phase: Sendable { case elapsed, current, future }

    public let slot: HourSlot
    public let phase: Phase
    /// Future intervals have no observation or coverage assessment yet.
    public let state: PeriodState?
    public let total: UsageAmount?
    public let byModel: [ModelUsage]
    /// All ties for the highest visible amount as of the snapshot.
    public let isPeak: Bool
}
