/// Only the two elapsed windows participate. A whole-source diagnostic may
/// refer to a different date or to attribution rather than token counts.
public enum TodayComparison: Sendable, Equatable {
    case change(delta: Int128, baseline: Int128)
    case noMatchingTime, noToday, noYesterday, zeroBaseline
    case sourceUnavailable, differentSources, cached, provisional

    static func compare(_ today: PeriodReport, with yesterday: [Source: UsageAmount]) -> Self {
        guard let current = today.total else {
            return today.state == .unavailable ? .sourceUnavailable : .noToday
        }
        guard !yesterday.isEmpty else { return .noYesterday }
        let prior = yesterday.values.reduce(into: UsageAmount()) { $0.merge($1) }
        guard prior.tokens > 0 else { return .zeroBaseline }
        guard current.cachedTokens == 0, prior.cachedTokens == 0 else { return .cached }
        guard current.provisionalTokens == 0, prior.provisionalTokens == 0 else { return .provisional }

        // Never silently drop a contributing tool or infer zero from silence.
        for (source, tool) in today.tools where tool.amount != nil || yesterday[source] != nil {
            guard tool.availability == .available || tool.availability == .partial else {
                return .sourceUnavailable
            }
            guard tool.amount != nil, yesterday[source] != nil else { return .differentSources }
        }
        return .change(delta: current.tokens - prior.tokens, baseline: prior.tokens)
    }
}
