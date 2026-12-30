import Foundation

/// Retain one actor per configuration. Disk access and decoding happen off the UI actor.
public actor Collector {
    private let locations: Locations
    private var store: Store?

    public init(locations: Locations = .current()) { self.locations = locations }

    /// Returns a complete snapshot, not an additive delta. Filter by time only after refresh.
    public func refresh() -> Snapshot {
        let cache = store ?? Store(locations: locations)
        store = cache
        var codex = Coverage(), claude = Coverage()
        let orca = Ownership(locations.orca)
        let index = ThreadIndex(locations.codex, report: &codex)
        let files = cache.read(["sessions", "archived_sessions"].map { locations.codex.appendingPathComponent($0) },
                               source: .codex, report: &codex, registrations: index.byPath,
                               ownership: orca)
        let reader = CodexReader(index: index, orca: orca)
        var events = reader.events(files, report: &codex)
        // A successful SQL query can still be missing previously verified assignments.
        // Report the gap after matching so it does not suppress unrelated live senders.
        var attribution = orca.report
        if let missing = codex.issues[.missingDispatch], attribution.issues[.missingDispatch] == nil {
            attribution.note(.missingDispatch, missing)
            if attribution.availability == .available { attribution.availability = .partial }
        }
        let messages = cache.read([locations.claudeProjects], source: .claudeCode, report: &claude)
        var withheld = [ActivityEvidence.Fingerprint]()
        events.append(contentsOf: ClaudeReader.events(messages, report: &claude, withheld: &withheld))
        codex.finish()
        claude.finish()
        events.sort { ($0.time, $0.id) < ($1.time, $1.id) }
        return Snapshot(events: events, coverage: [.codex: codex, .claudeCode: claude, .orca: attribution], withheld: withheld)
    }
}
