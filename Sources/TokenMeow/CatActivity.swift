import Foundation
import TokenMeowCore

enum CatPose: CaseIterable, Sendable {
    case resting, watching, typing, goal

    var description: String {
        switch self {
        case .resting: "休息，闭眼午睡"
        case .watching: "工作，睁眼观察"
        case .typing: "忙碌，正在敲键盘"
        case .goal: "今日已达标，举牌提醒"
        }
    }
}

extension PeriodReport {
    /// A missing, unrelated source does not invalidate another source's evidence.
    var liveSources: Set<Source> {
        Set(tools.compactMap { source, tool -> Source? in
            switch tool.availability {
            case .available, .partial, .noObservations:
                if let amount = tool.amount, amount.cachedTokens == amount.tokens { return nil }
                return source
            default: return nil
            }
        })
    }
}

/// Rolling activity is deliberately independent of totals, periods and model selection.
struct CatActivity {
    private struct Baseline {
        let day: Date
        let calendar: Calendar
        let cutoff: Date
        var online: Set<Source>
    }
    private var baseline: Baseline?
    // An identity can disappear across any number of midnight boundaries.
    // Keep one process-local fingerprint per identity, not one set per day.
    private var seen = Set<ActivityEvidence.Fingerprint>()
    private var accepted: [String: ActivityEvidence.Sample] = [:]
    private(set) var pose = CatPose.resting
    private(set) var tokens: Int128 = 0

    func isNew(_ id: String) -> Bool {
        !seen.contains(ActivityEvidence.Fingerprint(id))
    }

    mutating func interrupt() {
        baseline?.online.removeAll()
        clearActivity()
    }

    private mutating func clearActivity() {
        accepted.removeAll()
        pose = .resting
        tokens = 0
    }

    mutating func update(_ stats: UsageStatistics) {
        let today = stats.today
        let online = today.liveSources
        let previous = baseline
        baseline = Baseline(day: today.start, calendar: today.calendar, cutoff: today.asOf, online: online)
        let sameDay = previous?.day == today.start && previous?.calendar == today.calendar
        defer { seen.formUnion(stats.activity.ids) }
        guard let previous, sameDay,
              today.asOf >= previous.cutoff,
              today.asOf.timeIntervalSince(previous.cutoff) <= ActivityEvidence.window else {
            clearActivity()
            return
        }

        // Rebuild from evidence still present in the window. Changed or lost
        // observations expire immediately. Backfill cannot start a new burst.
        accepted = stats.activity.recent.filter { id, sample in
            guard previous.online.contains(sample.source), online.contains(sample.source) else { return false }
            if let old = accepted[id] { return old == sample }
            guard sample.time > previous.cutoff else { return false }
            return isNew(id)
        }
        tokens = accepted.values.reduce(Int128(0)) { $0 + Int128($1.tokens) }
        let threshold: Int128 = pose == .typing ? 20_000 : 30_000
        pose = tokens == 0 ? .resting : tokens >= threshold ? .typing : .watching
    }
}
