import Foundation
import Testing
@testable import TokenMeow
@testable import TokenMeowCore

private func sample(_ id: String, _ second: Double, _ amount: Int64, _ source: Source = .codex,
                    _ issues: Set<TokenMeowCore.Issue> = []) -> UsageEvent {
    UsageEvent(id: id, time: Examples.now.addingTimeInterval(second), tool: source, agent: Agent(.unknown),
               model: "Atlas", tokens: amount, issues: issues, compressed: false, stream: nil)
}

private func report(_ second: Double, _ events: [UsageEvent], codex: Availability = .available,
                    calendar: Calendar = Examples.calendar) throws -> UsageStatistics {
    try Snapshot(events: events, coverage: [.codex: Coverage(availability: codex),
                                            .claudeCode: Coverage(availability: .available)])
        .statistics(asOf: Examples.now.addingTimeInterval(second), calendar: calendar)
}

private actor CatFeed {
    var pending: [UsageStatistics?]
    init(_ reports: [UsageStatistics?]) { pending = reports }
    func read() throws -> UsageStatistics {
        guard !pending.isEmpty, let next = pending.removeFirst() else { throw StatisticsError.invalidEvent }
        return next
    }
}

struct CatActivityTests {
    @Test func coldStartLateBackfillDuplicateAndIdle() throws {
        var cat = CatActivity()
        var events = [sample("old", -1, 90_000), sample("future", 110, 50_000)]
        cat.update(try report(0, events))
        #expect(cat.pose == .resting)
        events += [sample("late", -0.001, 40_000), sample("equal", 0, 40_000), sample("a", 60, 1)]
        let fresh = try report(60, events)
        cat.update(fresh)
        #expect(cat.pose == .watching && cat.tokens == 1)
        cat.update(fresh)
        cat.update(try report(120, events))
        #expect(cat.tokens == 1)
        cat.update(try report(239.999, events))
        #expect(cat.pose == .watching)
        cat.update(try report(240, events))
        #expect(cat.pose == .resting && cat.tokens == 0)
        #expect(fresh.today.total?.tokens == 170_001)
    }

    @Test func busyHysteresisAcrossBothSources() throws {
        var cat = CatActivity()
        cat.update(try report(0, [], codex: .noObservations))
        var events = [sample("a", 15, 10_000)]
        cat.update(try report(60, events, codex: .partial))
        #expect(cat.pose == .watching)
        events.append(sample("b", 85, 20_000, .claudeCode))
        cat.update(try report(120, events))
        #expect(cat.tokens == 30_000 && cat.pose == .typing)
        cat.update(try report(195, events))
        #expect(cat.tokens == 20_000 && cat.pose == .typing)
        events.append(sample("c", 196, 19_999))
        cat.update(try report(265, events))
        #expect(cat.tokens == 19_999 && cat.pose == .watching)
        events.append(sample("d", 266, 10_000))
        cat.update(try report(300, events))
        #expect(cat.tokens == 29_999 && cat.pose == .watching)
        cat.update(try report(446, events))
        #expect(cat.pose == .resting)
    }

    @Test func revisionsStaleCopiesAndProvisionalMessagesNeverStartBursts() throws {
        var cat = CatActivity()
        cat.update(try report(0, []))
        let cached = sample("stale", 10, 60_000, .codex, [.staleHistory])
        let draft = sample("draft", 11, 60_000, .claudeCode, [.missingFinal])
        cat.update(try report(60, [cached, draft, sample("a", 15, 80), sample("b", 16, 90, .claudeCode)]))
        #expect(cat.tokens == 170)
        let revised = [sample("stale", 10, 60_000), sample("draft", 65, 90_000, .claudeCode),
                       sample("a-new-key", 15, 50_000), sample("b", 75, 70_000, .claudeCode)]
        cat.update(try report(120, revised))
        #expect(cat.pose == .resting && cat.tokens == 0)
        cat.update(try report(180, revised + [sample("new", 180, 30_000)]))
        #expect(cat.pose == .typing)
        cat.update(try report(181, revised))
        #expect(cat.pose == .resting)
        cat.update(try report(220, []))
        cat.update(try report(240, [sample("b", 230, 80_000, .claudeCode)]))
        #expect(cat.pose == .resting && cat.tokens == 0)
        cat.interrupt()
        cat.update(try report(250, []))
        cat.update(try report(260, [sample("draft", 255, 50_000, .claudeCode), sample("fresh", 260, 1)]))
        #expect(cat.pose == .watching && cat.tokens == 1)
    }

    @Test func interruptedSourceNeedsItsOwnNewBaseline() throws {
        for offline in [Availability.cachedOnly, .notDetected, .inaccessible] {
            var cat = CatActivity()
            cat.update(try report(0, []))
            var events = [sample("a", 5, 50_000), sample("b", 8, 12, .claudeCode)]
            cat.update(try report(60, events))
            #expect(cat.pose == .typing)
            cat.update(try report(90, events, codex: offline))
            #expect(cat.pose == .watching && cat.tokens == 12)
            events.append(sample("restored", 110, 40_000))
            cat.update(try report(120, events))
            #expect(cat.tokens == 12)
            events.append(sample("fresh", 127, 30_000))
            cat.update(try report(150, events))
            #expect(cat.pose == .typing && cat.tokens == 30_012)
        }
    }

    @Test func localMidnightClockZoneAndLongGapsResetEvidence() throws {
        var cat = CatActivity()
        let midnight = Examples.calendar.startOfDay(for: Examples.now).addingTimeInterval(86_400)
            .timeIntervalSince(Examples.now)
        cat.update(try report(midnight - 50, []))
        cat.update(try report(midnight - 10, [sample("late", midnight - 25, 40_000)]))
        #expect(cat.pose == .typing)
        let events = [sample("early", midnight, 40_000)]
        cat.update(try report(midnight, events))
        #expect(cat.pose == .resting)
        cat.update(try report(midnight + 181, events + [sample("gap", midnight + 180, 50_000)]))
        #expect(cat.pose == .resting)
        cat.update(try report(30, [sample("rewind", 25, 50_000)]))
        #expect(cat.pose == .resting)
        cat.update(try report(60, [sample("active", 45, 50_000)]))
        #expect(cat.pose == .typing)
        cat.update(try report(59, [sample("active", 45, 50_000)]))
        #expect(cat.pose == .resting)
        var shifted = Examples.calendar
        shifted.timeZone = .gmt
        cat.update(try report(80, [sample("shift", 75, 50_000)], calendar: shifted))
        #expect(cat.pose == .resting)
    }

    @Test @MainActor func signOverridesActivityUntilDismissalOrNextDayAndWakeRebaselines() async throws {
        let a = sample("a", 15, 40_000)
        let b = sample("b", 90, 40_000)
        let feed = try CatFeed([report(0, []), report(60, [a]), report(120, [a, b]),
                                report(180, [a, b, sample("c", 160, 10)]), nil,
                                report(240, [sample("d", 200, 50_000)]), report(86_400, [])])
        let day = LocalDay(Examples.now, in: Examples.calendar)
        let tomorrow = LocalDay(Examples.now.addingTimeInterval(86_400), in: Examples.calendar)
        let cycle = RefreshCycle { try await feed.read() }
        defer { cycle.stop() }
        var state = UsageDisplay()
        var pending: AsyncStream<Void>.Continuation?
        cycle.onDisplay = {
            state = $0
            if !$0.refreshing { pending?.yield() }
        }
        func settle() async throws {
            // Resume on publication instead of polling alongside AppKit's
            // nested run loops. Keep the same per-read deadline.
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            let (signal, completion) = AsyncStream<Void>.makeStream()
            pending = completion
            let timeout = Task {
                try await Task.sleep(until: deadline, clock: .continuous)
                completion.finish()
            }
            defer {
                timeout.cancel()
                pending = nil
                completion.finish()
            }
            if state.refreshing {
                var iterator = signal.makeAsyncIterator()
                try #require(await iterator.next() != nil)
            }
            try #require(!state.refreshing)
        }

        cycle.start()
        try await settle()
        cycle.setGoalReached(true, for: tomorrow)
        #expect(state.cat == .resting)
        cycle.setGoalReached(true, for: day)
        cycle.refresh()
        try await settle()
        #expect(state.cat == .goal && state.today == "40K")
        cycle.setGoalReached(false, for: tomorrow)
        #expect(state.cat == .goal)
        cycle.setGoalReached(false, for: day)
        #expect(state.cat == .typing)
        cycle.calendarChanged()
        #expect(state.cat == .resting)
        try await settle()
        #expect(state.cat == .resting && state.today == "80K")
        cycle.refresh()
        try await settle()
        #expect(state.cat == .watching)
        cycle.refresh()
        try await settle()
        #expect(state.failed && state.cat == .resting)
        cycle.refresh()
        try await settle()
        #expect(!state.failed && state.cat == .resting)
        cycle.setGoalReached(true, for: day)
        #expect(state.cat == .goal)
        cycle.refresh()
        try await settle()
        #expect(state.cat == .resting)
        cycle.setGoalReached(true, for: day)
        #expect(state.cat == .resting)
    }
}

extension CatActivityTests {
    @Test func retimingAcrossReportWindowsMovesUsageWithoutStartingActivity() throws {
        let anchor = sample("yesterday", -86_500, 2_000, .claudeCode)
        for days in [1, 16, 45] {
            let old = sample("revision", -86_400 * Double(days) - 60, 32_000, .claudeCode)
            let moved = sample("revision", 91, 32_000, .claudeCode)
            var cat = CatActivity()
            let first = try report(0, [anchor, old])
            cat.update(first)
            #expect(first.today.total == nil)
            #expect(first.last7Days.total?.tokens == (days == 1 ? 34_000 : 2_000))
            #expect(first.last30Days.total?.tokens == (days <= 30 ? 34_000 : 2_000))

            let corrected = try report(120, [anchor, moved])
            cat.update(corrected)
            #expect(cat.tokens == 0 && cat.pose == .resting)
            #expect(corrected.today.total?.tokens == 32_000)
            #expect(corrected.todayComparison == .change(delta: 30_000, baseline: 2_000))
            for period in [corrected.last7Days, corrected.last30Days] {
                #expect(period.total?.tokens == 34_000 && period.total?.count == 2)
                #expect(period.daily.dropLast().last?.total?.tokens == 2_000)
                #expect(period.daily.last?.total?.tokens == 32_000)
                #expect(period.byModel.map(\.name) == ["Atlas"])
                #expect(period.byModel.first?.amount == period.total)
            }

            cat.update(try report(150, [anchor, old]))
            cat.update(try report(180, [anchor]))
            let again = sample("revision", 200, 32_000, .claudeCode)
            let new = sample("new", 200, 32_000, .claudeCode)
            cat.update(try report(210, [anchor, again, new]))
            #expect(cat.tokens == 32_000 && cat.pose == .typing)
            cat.update(try report(240, [anchor, new, again]))
            #expect(cat.tokens == 32_000)
        }
    }

    @Test func missingAtMidnightAndReconnectingDoNotForgetHistoricalIdentity() throws {
        let midnight = Examples.calendar.dateInterval(of: .day, for: Examples.now)!.end
            .timeIntervalSince(Examples.now)
        for absent in [false, true] {
            let old = sample("previous", midnight - 90, 32_000)
            var cat = CatActivity()
            cat.update(try report(midnight - 60, [old]))
            cat.update(try report(midnight, absent ? [] : [old]))
            cat.update(try report(midnight + 60, []))
            cat.update(try report(midnight + 120, [sample("previous", midnight + 61, 32_000)]))
            #expect(cat.tokens == 0 && cat.pose == .resting)
            cat.update(try report(midnight + 150, [], codex: .inaccessible))
            cat.update(try report(midnight + 180, [], codex: .noObservations))
            let current = [sample("previous", midnight + 181, 32_000), sample("small", midnight + 181, 1)]
            cat.update(try report(midnight + 210, current))
            #expect(cat.tokens == 1 && cat.pose == .watching)
            var restarted = CatActivity()
            restarted.update(try report(midnight + 210, current))
            #expect(restarted.pose == .resting && restarted.tokens == 0)
        }
    }

    @Test func collectorRetimedMessageAndGenuineSameSecondIncrements() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = root.appendingPathComponent("codex/sessions")
        let claude = root.appendingPathComponent("claude/projects")
        for dir in [codex, claude] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let locations = Locations(codex: codex.deletingLastPathComponent(), claudeProjects: claude,
                                  orca: root.appendingPathComponent("empty"), cache: root.appendingPathComponent("cache"))
        func message(_ id: String, _ time: String) -> String {
            """
            {"type":"assistant","timestamp":"\(time)","requestId":"req-\(id)","message":{"id":"\(id)","model":"Atlas",
            "stop_reason":"end_turn","usage":{"input_tokens":1000,"cache_creation_input_tokens":0,
            "cache_read_input_tokens":1000,"output_tokens":30000}}}
            """.replacingOccurrences(of: "\n", with: "") + "\n"
        }
        func step(_ total: Int, _ last: Int) -> String {
            func counts(_ n: Int) -> String {
                """
                {"input_tokens":\(n),"cached_input_tokens":0,"cache_write_input_tokens":0,"output_tokens":0,
                "reasoning_output_tokens":0,"total_tokens":\(n)}
                """
            }
            return """
            {"type":"event_msg","timestamp":"2026-12-30T14:34:20+08:00","payload":{"type":"token_count",
            "info":{"total_token_usage":\(counts(total)),"last_token_usage":\(counts(last))}}}
            """.replacingOccurrences(of: "\n", with: "") + "\n"
        }
        let file = claude.appendingPathComponent("sample.jsonl")
        let session = codex.appendingPathComponent("sample.jsonl")
        let header = #"{"type":"session_meta","payload":{"id":"demo"}}"# + "\n"
        try Data(header.utf8).write(to: session)
        let previous = message("old", "2026-12-29T23:59:39+08:00")
        let timestamp = "2026-12-30T14:33:31+08:00"
        try Data(previous.utf8).write(to: file)
        let first = await Collector(locations: locations).refresh()
        let id = try #require(first.events.first?.id)
        let reader = Collector(locations: locations)
        var cat = CatActivity()
        func update(_ second: Double) async throws -> Snapshot {
            let snapshot = await reader.refresh()
            cat.update(try snapshot.statistics(asOf: Examples.now.addingTimeInterval(second), calendar: Examples.calendar))
            return snapshot
        }
        _ = try await update(0)
        try Data().write(to: file, options: .atomic)
        _ = try await update(60)
        let moved = message("old", timestamp)
        try Data(moved.utf8).write(to: file, options: .atomic)
        let corrected = try await update(120)
        #expect(corrected.events.map(\.id) == [id])
        #expect(corrected.events.map(\.tokens) == [32_000])
        #expect(cat.pose == .resting && cat.tokens == 0)
        let more = "2026-12-30T14:34:20+08:00"
        try Data((message("old", more) + message("new", more)).utf8).write(to: file, options: .atomic)
        try Data((header + step(7, 7) + step(10, 3) + step(10, 3)).utf8).write(to: session, options: .atomic)
        let result = try await update(150)
        #expect(result.events.map(\.tokens).sorted() == [3, 7, 32_000, 32_000])
        #expect(cat.tokens == 32_010 && cat.pose == .typing)
        _ = try await update(180)
        #expect(cat.tokens == 32_010)
    }
}
