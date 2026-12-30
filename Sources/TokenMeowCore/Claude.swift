import Foundation

enum ClaudeReader {
    private struct Row {
        let sample: ClaudeSample
        let stale: Bool
        let compressed: Bool
    }

    static func events(_ files: FileSet, report: inout Coverage,
                       withheld: inout [ActivityEvidence.Fingerprint]) -> [UsageEvent] {
        var rows: [Row] = []
        var byMessage: [String: Set<String>] = [:]
        var byRequest: [String: Set<String>] = [:]
        var liveMessages: Set<String> = []
        var liveRequests: Set<String> = []
        for (position, file) in (files.live + files.stale).enumerated() {
            let stale = position >= files.live.count
            for sample in file.projection.claude {
                // A removed copy must not manufacture a conflict with a current
                // terminal revision. Zero copies are never evidence of replacement.
                if stale {
                    let replaced = sample.message.map(liveMessages.contains) ??
                        sample.request.map(liveRequests.contains) ?? false
                    if replaced { report.duplicates += 1; continue }
                } else if sample.canReplaceHistory {
                    if let message = sample.message { liveMessages.insert(message) }
                    if let request = sample.request { liveRequests.insert(request) }
                }
                if let message = sample.message, let request = sample.request {
                    byMessage[message, default: []].insert(request)
                    byRequest[request, default: []].insert(message)
                }
                rows.append(Row(sample: sample, stale: stale, compressed: file.compressed))
            }
        }
        var groups: [String: [Row]] = [:]
        for row in rows {
            let sample = row.sample
            let request = sample.request ?? sample.message.flatMap { byMessage[$0]?.first }
            let message = sample.message ?? request.flatMap { byRequest[$0]?.first }
            guard let id = message.map({ "m:" + $0 }) ?? request.map({ "r:" + $0 }) else {
                report.note(.missingID)
                continue
            }
            if let message, let request, (byMessage[message]?.count ?? 0) > 1 || (byRequest[request]?.count ?? 0) > 1 {
                if sample.usable { withheld.append(.init("claude:" + id)) }
                report.note(.ambiguousID)
                continue
            }
            groups[id, default: []].append(row)
        }

        var events: [UsageEvent] = []
        for (id, group) in groups {
            report.duplicates += group.count - 1
            // Zeroed copies can retain nested cache_creation and iterations. Never add those.
            let complete = group.filter { $0.sample.usable }
            guard !complete.isEmpty else { report.note(.invalidUsage); continue }
            let inputs = Set(complete.map { Array($0.sample.components.prefix(3)) })
            let agents = Set(complete.compactMap { $0.sample.agent })
            let models = Set(complete.compactMap { $0.sample.model })
            let finals = complete.filter { $0.sample.final }
            let maxOutput = complete.map { $0.sample.components[3] }.max()
            let candidates = finals.isEmpty ? complete.filter { $0.sample.components[3] == maxOutput } : finals
            guard inputs.count == 1, agents.count <= 1, models.count <= 1,
                  candidates.allSatisfy({ $0.sample.components[3] == maxOutput }) else {
                withheld.append(.init("claude:" + id))
                report.note(.conflictingSnapshots)
                continue
            }
            let ordered = complete.sorted { ($0.sample.time, $0.sample.components[3]) < ($1.sample.time, $1.sample.components[3]) }
            if zip(ordered, ordered.dropFirst()).contains(where: { $0.sample.components[3] > $1.sample.components[3] }) {
                withheld.append(.init("claude:" + id))
                report.note(.conflictingSnapshots)
                continue
            }
            guard let best = candidates.min(by: {
                ($0.stale ? 1 : 0, $0.sample.time, $0.compressed ? 1 : 0) <
                    ($1.stale ? 1 : 0, $1.sample.time, $1.compressed ? 1 : 0)
            }) else { continue }
            let sample = best.sample
            var issues: Set<Issue> = []
            if best.stale { issues.insert(.staleHistory) }
            if finals.isEmpty { issues.insert(.missingFinal) }
            if models.isEmpty { issues.insert(.modelUnknown) }
            let child = complete.contains { $0.sample.child }
            if child && agents.isEmpty { issues.insert(.identityUnknown) }
            for issue in issues { report.note(issue) }
            report.observe(sample.time)
            // The winning snapshot stores top-level input, creation, read, output.
            // 5m/1h buckets and streaming copies are not additional increments.
            let parts = sample.components
            events.append(UsageEvent(id: "claude:" + id, time: sample.time, tool: .claudeCode,
                agent: Agent(child ? .claudeSubagent : .claude, agents.first),
                model: models.first, tokens: parts.reduce(0, +), issues: issues,
                compressed: best.compressed, stream: agents.first,
                split: .measured(newInput: parts[0], cacheRead: parts[2], cacheWrite: parts[1], output: parts[3])))
        }
        return events
    }
}
