import Foundation

struct CodexReader {
    let index: ThreadIndex
    let orca: Ownership

    private func owner(_ file: Segment, stale: Bool) -> String? {
        let declared = file.projection.stream.thread
        if stale { return file.registered ?? declared }
        return index.byPath[file.pathKey] ?? declared
    }

    // Only the end of another verified physical segment can establish a starting
    // balance. Neither an old header alone nor an equal token total is sufficient.
    private func continuesSplit(_ sample: Sample, base: Counts, file: Segment,
                                stream: String?, peers: [Segment]) -> Bool {
        guard let owner = index.byPath[file.pathKey], owner == file.projection.stream.thread,
              let stream, let id = sample.turn.id, let span = index.turns[stream]?[id],
              span.matches(sample, base: file.projection.stream.ordinalBase ?? 0) else { return false }
        let candidates = peers.filter { peer in
            guard peer.key != file.key, peer.compressed != file.compressed,
                  peer.registered == owner, peer.projection.stream.thread == owner,
                  let end = peer.projection.codex.last, end.turn.id == id,
                  end.time < sample.time, end.total == base, end.total.valid,
                  peer.projection.superseded?.contains(end.ordinal) != true,
                  index.stream(for: peer, owner: owner, sample: end) == stream else { return false }
            return span.matches(end, base: peer.projection.stream.ordinalBase ?? 0)
        }
        return candidates.count == 1
    }

    // Only a matching six-field cumulative parent snapshot can explain a non-local
    // starting balance. A spawned worker starts its own counters, even after copied rows.
    private func baselines(_ files: [Segment], live: Int) -> [String: [Counts: Date]] {
        let needed = Set(files.compactMap { $0.projection.stream.fork }).union(index.forks.values)
        var lookup = [String: [Counts: Date]]()
        for (position, file) in files.enumerated() {
            guard let id = owner(file, stale: position >= live), needed.contains(id) else { continue }
            for sample in file.projection.codex where sample.total.valid {
                if file.projection.superseded?.contains(sample.ordinal) == true { continue }
                if let previous = lookup[id]?[sample.total], previous < sample.time { continue }
                lookup[id, default: [:]][sample.total] = sample.time
            }
        }
        return lookup
    }

    func events(_ files: FileSet, report: inout Coverage) -> [UsageEvent] {
        // A newly archived copy and the original may be visible together. Prefer an
        // indexed physical path over inferred metadata, and live evidence over cache.
        func ordered(_ files: [Segment]) -> [Segment] {
            files.sorted {
                (index.byPath[$0.pathKey] == nil ? 1 : 0, $0.compressed ? 1 : 0, $0.key) <
                (index.byPath[$1.pathKey] == nil ? 1 : 0, $1.compressed ? 1 : 0, $1.key)
            }
        }
        let all = ordered(files.live) + ordered(files.stale)
        let parents = baselines(all, live: files.live.count)
        let segments = Dictionary(grouping: all, by: \.pathKey)
        let paths = Set(files.live.map(\.pathKey))
        let missing = index.byPath.keys.filter { !paths.contains($0) }.count
        if missing > 0 { report.note(.missingLog, missing) }
        var seen: [String: Int] = [:]
        var result: [UsageEvent] = []
        for (position, file) in all.enumerated() {
            let metadata = file.projection.stream
            let stale = position >= files.live.count
            let indexed = stale ? file.registered : index.byPath[file.pathKey]
            let thread = owner(file, stale: stale)
            let knownTurns = thread.flatMap { index.turns[$0] } ?? [:]
            let edge = thread.flatMap { index.parents[$0] }
            let indexedFork = thread.flatMap { index.forks[$0] }
            let fork = indexedFork ?? metadata.fork
            let child = edge != nil || metadata.parent != nil
            var common: Set<Issue> = []
            if stale { common.insert(.staleHistory) }
            if indexed == nil { common.insert(.unavailableIndex) }
            if thread.map(index.disputedParents.contains) == true { common.insert(.unverifiedParent) }
            if let edge, let declared = metadata.parent, edge != declared { common.insert(.unverifiedParent) }
            if let indexedFork, let declared = metadata.fork, indexedFork != declared { common.insert(.unverifiedParent) }
            if let indexed, let declared = metadata.thread, indexed != declared { common.insert(.inconsistentAttribution) }
            var previous: Counts?
            var inherited: Counts?
            let firstLocalOrdinal = knownTurns.values.map(\.start).min()
            for item in file.projection.codex {
                let stream = index.stream(for: file, owner: thread, sample: item)
                let span = stream.flatMap { key in item.turn.id.flatMap { index.turns[key]?[$0] } }
                let matched = span?.matches(item, base: metadata.ordinalBase ?? 0) == true
                let inParent = metadata.parentHeader.map { $0 <= item.ordinal } == true
                let boundary = metadata.historyStart ?? (inParent ? firstLocalOrdinal : nil)
                if let boundary, item.ordinal < boundary, span == nil {
                    inherited = item.total
                    continue
                }
                if inParent && boundary == nil && span == nil {
                    report.note(.inheritedHistory)
                    continue
                }
                var issues = common
                if item.turn.id == nil { issues.insert(.missingTurn) }
                else if span == nil { issues.insert(.unindexedTurn) }
                else if !matched { issues.insert(.ordinalMismatch) }
                if item.turn.model == nil { issues.insert(.modelUnknown) }

                let total = item.total
                let before = previous
                // Advance on a valid cumulative snapshot even if the last-step evidence
                // is missing. A later step must never absorb an unverifiable gap.
                guard total.cache_write_input_tokens == 0, item.last?.cache_write_input_tokens ?? 0 == 0 else {
                    report.note(.unsupportedWrite)
                    continue
                }
                guard total.valid else { report.note(.invalidUsage); continue }
                if let before, total.total_tokens < before.total_tokens {
                    report.note(.counterMismatch)
                    continue
                }
                if let before, total.total_tokens == before.total_tokens {
                    if total != before { report.note(.counterMismatch) }
                    report.unchangedCounters += 1
                    continue
                }
                previous = total
                if file.projection.superseded?.contains(item.ordinal) == true { continue }
                if total.total_tokens == 0 { report.unchangedCounters += 1; continue }
                guard let last = item.last, last.valid, last.total_tokens > 0 else {
                    report.note(.counterMismatch)
                    continue
                }
                if let before {
                    guard total.subtract(before) == last else {
                        report.note(.counterMismatch)
                        continue
                    }
                } else if total != last {
                    let base = total.subtract(last)
                    let fromParent = fork.map { parents[$0]?[base].map { $0 <= item.time } == true || inherited == base } ?? false
                    guard !common.contains(.unverifiedParent), base.valid,
                          fromParent || continuesSplit(item, base: base, file: file, stream: stream,
                                                       peers: segments[file.pathKey] ?? [])
                    else { report.note(.unknownBaseline); continue }
                }

                // Deduplicate copied files, not equal amounts on different turns. A missing
                // index does not prevent use of a self-consistent physical log.
                let scope = item.turn.id ?? stream ?? file.pathKey
                let key = "codex:\(scope):\(item.time.timeIntervalSince1970.bitPattern):\(total.total_tokens)"
                // last was validated against the cumulative counters above.
                // Cached input and reasoning output are already included.
                let split = TokenSplit.measured(newInput: last.input_tokens - last.cached_input_tokens,
                                                cacheRead: last.cached_input_tokens,
                                                cacheWrite: last.cache_write_input_tokens, output: last.output_tokens)
                if let index = seen[key] {
                    report.duplicates += 1
                    // A retired copy cannot override a live correction. Equally
                    // current copies may agree on usage but disagree on its parts.
                    if result[index].issues.contains(.staleHistory) == stale, result[index].split != split {
                        result[index].split = .conflicting
                    }
                    continue
                }
                seen[key] = result.count
                let agent: Agent
                let corroborated = matched || thread.map { orca.confirms($0, turn: item.turn.id) } == true
                let reassigned = stale && index.byPath[file.pathKey].map { $0 != indexed } == true
                if !corroborated && (indexed == nil || reassigned || common.contains(.inconsistentAttribution)) {
                    issues.insert(.identityUnknown)
                    // A declared parent proves a nested Codex run, not its Orca principal.
                    if metadata.parent != nil {
                        issues.insert(.unverifiedParent)
                        agent = Agent(.codexChild)
                    } else { agent = Agent(metadata.independent ? .codexStandalone : .unknown) }
                } else if let thread, let direct = orca.direct(
                    thread, turn: item.turn.id, at: item.time, history: file.workerHistory,
                    indexedTurn: matched && index.uniquelyIndexes(item.turn.id, in: stream), issues: &issues) {
                    agent = direct
                } else if thread.map(index.reviews.contains) == true {
                    agent = Agent(.codexReview, thread)
                } else if let edge, orca.isDirect(edge), !issues.contains(.unverifiedParent) {
                    agent = Agent(.orcaChild, thread)
                } else if child {
                    if edge == nil { issues.insert(.unverifiedParent) }
                    agent = Agent(.codexChild, thread)
                } else if metadata.independent || thread.map(index.standalone.contains) == true {
                    agent = Agent(.codexStandalone, thread)
                } else {
                    agent = Agent(.unknown, thread)
                    issues.insert(.identityUnknown)
                }
                for issue in issues { report.note(issue) }
                report.observe(item.time)
                result.append(UsageEvent(id: key, time: item.time, tool: .codex, agent: agent,
                    model: item.turn.model, tokens: last.total_tokens, issues: issues,
                    compressed: file.compressed, stream: stream, split: split))
            }
        }
        return result
    }
}
