import Foundation
import Testing
@testable import TokenMeow
@testable import TokenMeowCore

private func message(_ id: String, _ second: Double, _ amount: Int) -> String {
    let date = Examples.now.addingTimeInterval(second).ISO8601Format()
    return """
    {"type":"assistant","timestamp":"\(date)","requestId":"req-\(id)","message":{"id":"\(id)","model":"Atlas","stop_reason":"end_turn","usage":{"input_tokens":\(amount),"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0}}}

    """
}

@MainActor
struct BoundaryTests {
    @Test func twoMissingMidnightsKeepOldIdentity() async throws {
        let f = ReminderFixture()
        defer { f.clean() }
        try await f.enable()
        let old = reminderEvent("old", -172_800, 32_000, .claudeCode)
        var activity = CatActivity()
        for t in [-172_800.0, -86_400, 0] {
            let stats = try reminderReport(t, t == -172_800 ? [old] : [], claude: .available)
            _ = f.observe(stats)
            activity.update(stats)
        }
        let moved = reminderEvent("old", 1, 32_000, .claudeCode)
        let stats = try reminderReport(2, [moved], claude: .available)
        let display = f.observe(stats)
        activity.update(stats)
        #expect(stats.today.total?.tokens == 32_000 && stats.last30Days.total?.count == 1)
        #expect(display.cat == .goal && display.reminder.receipt == nil)
        #expect(activity.tokens == 0 && activity.pose == .resting)
        #expect(f.client.posts.isEmpty)
    }

    @Test func reappearingMessageAfterConflictingSnapshotAndColdStart() async throws {
        for restart in [false, true] {
            for live in [0, 1, 33_000] {
                let f = ReminderFixture()
                defer { f.clean() }
                try await f.enable(live == 0 ? 32_000 : 33_000)
                let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                let dir = root.appendingPathComponent("projects")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: root) }
                let file = dir.appendingPathComponent("events.jsonl")
                let locations = Locations(codex: root.appendingPathComponent("empty"), claudeProjects: dir,
                                          orca: root.appendingPathComponent("none"), cache: root.appendingPathComponent("cache"))
                var collector: Collector? = Collector(locations: locations)
                var cat = CatActivity()
                func step(_ t: Double, _ rows: String) async throws -> UsageStatistics {
                    try Data(rows.utf8).write(to: file, options: .atomic)
                    let snapshot = await collector!.refresh()
                    let stats = try snapshot.statistics(asOf: Examples.now.addingTimeInterval(t), calendar: Examples.calendar)
                    _ = f.observe(stats)
                    cat.update(stats)
                    return stats
                }
                let old = message("past", -172_800, 32_000)
                let initial = try await step(-172_800, old)
                #expect(initial.today.total?.tokens == 32_000)
                let conflict = old + message("past", -172_799, 2)
                let hidden = try await step(-86_400, conflict)
                #expect(hidden.last30Days.total == nil)
                if restart {
                    collector = nil
                    collector = Collector(locations: locations)
                    cat = CatActivity()
                    f.restart()
                }
                let anchor = message("anchor", -1, 1)
                let absent = try await step(0, conflict + anchor)
                #expect(absent.today.total?.tokens == 1 && absent.last30Days.total?.count == 1)
                let moved = message("past", 1, 32_000)
                let current = anchor + moved + moved + (live == 0 ? "" : message("fresh", 1, live))
                let revision = try await step(2, current)
                let amount = Int128(32_001 + live)
                #expect(revision.today.total?.tokens == amount && revision.last30Days.total?.tokens == amount)
                #expect(revision.last7Days.total?.count == (live == 0 ? 2 : 3))
                #expect(revision.hourly.compactMap(\.total).map(\.tokens).reduce(0, +) == amount)
                #expect(revision.today.byModel.first?.amount.tokens == amount)
                #expect(cat.tokens == Int128(live))
                #expect(cat.pose == (live == 0 ? .resting : live == 1 ? .watching : .typing))
                #expect(f.reminder.status.reached == (live != 1))
                if live == 33_000 { try await waitForReminder { f.client.posts.count == 1 } }
                else { #expect(f.reminder.status.receipt == nil) }
                _ = try await step(3, current)
                #expect(f.client.posts.count == (live == 33_000 ? 1 : 0))
            }
        }
    }
}

extension BoundaryTests {
    @Test func offlineProjectionCarriesIdentityAcrossRestartWithoutChargingItTwice() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appendingPathComponent("projects")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        let file = dir.appendingPathComponent("events.jsonl")
        let locations = Locations(codex: root.appendingPathComponent("empty"), claudeProjects: dir,
                                  orca: root.appendingPathComponent("none"), cache: root.appendingPathComponent("cache"))
        try Data(message("old", -172_800, 32_000).utf8).write(to: file)
        let before = await Collector(locations: locations).refresh()
        #expect(before.events.map(\.tokens) == [32_000])
        try FileManager.default.removeItem(at: file)
        try Data(message("anchor", -1, 1).utf8).write(to: dir.appendingPathComponent("active.jsonl"))
        let f = ReminderFixture()
        defer { f.clean() }
        try await f.enable(32_000)
        let collector = Collector(locations: locations)
        var cat = CatActivity()
        func read(_ t: Double) async throws -> UsageStatistics {
            let snapshot = await collector.refresh()
            let stats = try snapshot.statistics(asOf: Examples.now.addingTimeInterval(t), calendar: Examples.calendar)
            _ = f.observe(stats)
            cat.update(stats)
            return stats
        }
        let first = try await read(0)
        #expect(first.today.total?.tokens == 1 && first.last7Days.total?.cachedTokens == 32_000)
        let rows = message("old", 1, 32_000) + message("real", 1, 1)
        try Data(rows.utf8).write(to: file)
        let next = try await read(2)
        #expect(next.today.total?.tokens == 32_002 && next.last30Days.total == next.today.total)
        #expect(cat.pose == .watching && cat.tokens == 1)
        #expect(f.reminder.status.reached && f.reminder.status.receipt == nil && f.client.posts.isEmpty)
    }
}
