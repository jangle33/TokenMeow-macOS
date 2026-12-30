import Foundation
import CUsage
import Testing
@testable import TokenMeowCore

struct ReconciliationTests {
    let path = "codex/sessions/part.jsonl"

    private func database(_ box: Sandbox, id: String, file: String, turn: String? = nil) throws {
        let location = box.base.appendingPathComponent(file).path.replacingOccurrences(of: "'", with: "''")
        try box.sql("codex/state_5.sqlite", """
            CREATE TABLE threads(id, rollout_path, source, parent_thread_id);
            CREATE TABLE thread_spawn_edges(child_thread_id,parent_thread_id);
            INSERT INTO threads VALUES ('\(id)','\(location)','vscode',NULL);
            """)
        try box.sql("codex/thread_history_1.sqlite", """
            CREATE TABLE thread_turns(thread_id,turn_id,rollout_ordinal,rollout_end_ordinal);
            """ + (turn.map { "INSERT INTO thread_turns VALUES ('\(id)','\($0)',1,100);" } ?? ""))
    }

    private func registry(_ box: Sandbox, name: String = "橘子 QA · 2") throws {
        try box.sql("orca/agent-session-domain.db", """
            CREATE TABLE agent_session_records(session_id,record_json);
            CREATE TABLE journal_chat_state(session_id,workspace_id);
            CREATE TABLE journal_submission_attempts(session_id,codex_thread_id,codex_turn_id);
            INSERT INTO agent_session_records VALUES
            ('one','{"location":{"workspaceId":"folder:test"},"providerHandleChain":[{"handle":{"threadId":"older"}}]}'),
            ('two','{"location":{"workspaceId":"folder:test"},"providerHandleChain":[{"handle":{"threadId":"newer"}}]}');
            INSERT INTO journal_chat_state VALUES ('one','folder:test'),('two','folder:test');
            INSERT INTO journal_submission_attempts VALUES ('one','older','old'),('two','newer','new');
            """)
        try box.sql("orca/orchestration.db", """
            CREATE TABLE dispatch_contexts(assignee_orca_session_id);
            INSERT INTO dispatch_contexts VALUES ('one');
            """)
        try box.sql("orca/profiles/test/profile-state.db", """
            CREATE TABLE profile_state_documents(domain,payload);
            INSERT INTO profile_state_documents VALUES ('bots','[{"id":"test","name":"\(name)","folderWorkspaceId":"test","chatSessionId":"two"}]');
            """)
    }

    @Test(arguments: [false, true])
    func correctedRecordOnRestart(compressed: Bool) async throws {
        let box = try Sandbox()
        let prefix = meta("correction") + task("same")
        let claude = "claude/projects/one.jsonl"
        func replace(_ n: Int) throws {
            let text = prefix + token(1,n,n)
            if compressed { try box.archive(path + ".zst", text) }
            else { try box.write(path, text) }
            try box.write(claude, assistant("msg", "request", [1,2,3,n == 2 ? 4 : 7]))
        }
        try replace(2)
        var collector: Collector? = Collector(locations: box.locations)
        let before = await collector!.refresh()
        #expect(before.events.map(\.tokens) == [10,10])
        try replace(3)
        let revised = await collector!.refresh()
        #expect(revised.events.map(\.tokens) == [15,13])
        collector = nil
        let again = Collector(locations: box.locations)
        let restarted = await again.refresh()
        #expect(restarted.events == revised.events)
        #expect(restarted.coverage[.codex]?.filesReused == 1)
        // Two increases within one timestamp survive a correction and a later replay.
        if compressed { try box.archive(path + ".zst", prefix + token(1,3,3) + token(1,5,2)) }
        else { try box.write(path, token(1,5,2), append: true) }
        let after = await again.refresh()
        #expect(after.events.map(\.tokens).sorted() == [10,13,15])
    }

    @Test func partialReplacementKeepsOnlyIndependentHistory() async throws {
        let box = try Sandbox()
        let prefix = meta("t") + task("same")
        try box.write(path, prefix + token(1,2,2) + token(2,4,2))
        let collector = Collector(locations: box.locations)
        _ = await collector.refresh()
        try box.write(path, prefix + token(1,3,3))
        let retained = await collector.refresh()
        #expect(retained.events.map(\.tokens) == [15,10])
        #expect(retained.events.last?.issues.contains(.staleHistory) == true)
        try box.write(path, token(2,6,3), append: true)
        let filled = await collector.refresh()
        #expect(filled.events.map(\.tokens) == [15,15])
        #expect(filled.events.allSatisfy { !$0.issues.contains(.staleHistory) })
        try box.write(path, meta("rotated") + task("fresh") + token(4,5,5))
        let rotated = await collector.refresh()
        #expect(rotated.events.map(\.tokens) == [15,15,25])
    }

    @Test func repeatedHeaderAndUnsupportedWritePreserveBaseline() async throws {
        let box = try Sandbox()
        try database(box, id: "a", file: path)
        try box.write(path, meta("a") + task("turn") + token(1,2,2))
        let collector = Collector(locations: box.locations)
        let initial = await collector.refresh()
        #expect(initial.events.map(\.tokens) == [10])
        try box.write(path, meta("a") + token(2,2,2,write:1) + token(3,2,2) + token(4,5,3), append: true)
        let revised = await collector.refresh()
        #expect(revised.events.map(\.tokens) == [10,15])
        #expect(revised.coverage[.codex]?.issues[.unsupportedWrite] == 1)
        #expect(revised.coverage[.codex]?.unchangedCounters == 1)
        try box.write(path, token(5,7,2), append: true)
        let last = await collector.refresh()
        #expect(last.events.map(\.tokens) == [10,15,10])
        #expect(last.events.allSatisfy { $0.model == "test-model" })
    }

    @Test func attributionFollowsGenerationNotReusedPath() async throws {
        let box = try Sandbox()
        try registry(box)
        try database(box, id: "older", file: path, turn: "old")
        try box.write(path, meta("older") + task("old") + token(1,2,2))
        var collector: Collector? = Collector(locations: box.locations)
        let initial = await collector!.refresh()
        #expect(initial.events.first?.agent.kind == .worker)
        try box.sql("codex/state_5.sqlite","UPDATE threads SET id='newer'")
        try box.sql("codex/thread_history_1.sqlite","INSERT INTO thread_turns VALUES ('newer','new',1,10)")
        try box.write(path, meta("newer") + task("new") + token(2,3,3))
        try box.write("codex/sessions/unindexed.jsonl", meta("newer") + task("other") + token(3,4,4))
        let moved = await collector!.refresh()
        #expect(moved.events.map(\.agent.kind) == [.worker,.bot,.unknown])
        #expect(moved.events.map(\.tokens) == [10,15,20])
        #expect(moved.events[1].agent.name == "橘子 QA · 2")
        collector = nil
        let again = Collector(locations: box.locations)
        let replay = await again.refresh()
        #expect(replay.events == moved.events)
        try box.sql("orca/agent-session-domain.db","INSERT INTO journal_submission_attempts VALUES ('two','newer','other')")
        let confirmed = await again.refresh()
        #expect(confirmed.events.map(\.agent.kind) == [.worker,.bot,.bot])
        #expect(confirmed.coverage[.codex]?.bytesRead == 0)
    }

    @Test func disputedParentIsNotAnOrcaChild() async throws {
        let box = try Sandbox()
        try registry(box)
        try database(box, id: "child", file: path, turn: "t")
        try box.sql("codex/state_5.sqlite", """
            UPDATE threads SET parent_thread_id='different';
            INSERT INTO thread_spawn_edges VALUES ('child','newer');
            """)
        try box.write(path,meta("child") + task("t") + token(1,2,2))
        let snap = await Collector(locations: box.locations).refresh()
        #expect(snap.events.map(\.tokens) == [10])
        #expect(snap.events.first?.agent.kind != .orcaChild)
        #expect(snap.events.first?.issues.contains(.unverifiedParent) == true)
        #expect(snap.coverage[.codex]?.issues[.unverifiedParent] == 1)
    }

    @Test func registryRejectsBodyTextAndSeparatesIndexFailures() async throws {
        let box = try Sandbox()
        try registry(box, name: "prompt: an unrelated message body")
        try box.write(path, meta("newer") + task("new") + token(1,2,2))
        let collector = Collector(locations: box.locations)
        let snap = await collector.refresh()
        let event = try #require(snap.events.first)
        #expect(event.agent.kind == .bot)
        #expect(event.agent.name == nil)
        let issues = try #require(snap.coverage[.codex]?.issues)
        #expect(issues[.unavailableIndex] == 1)
        #expect(issues[.unindexedTurn] == 1)
        #expect(issues[.threadIndexUnreadable] == 1)
        #expect(issues[.turnIndexUnreadable] == 1)
        try database(box, id: "newer", file: path, turn: "new")
        let indexed = await collector.refresh()
        #expect(indexed.coverage[.codex]?.issues.isEmpty == true)
        #expect(indexed.coverage[.codex]?.bytesRead == 0)
    }

    @Test func zeroReplacementCannotRetireVerifiedClaudeUsage() async throws {
        let box = try Sandbox()
        let file = "claude/projects/one.jsonl"
        try box.write(file, assistant("msg", "request", [1,2,3,4]))
        var collector: Collector? = Collector(locations: box.locations)
        _ = await collector!.refresh()
        try box.write(file, assistant("msg", "request", [0,0,0,0]))
        let retained = await collector!.refresh()
        #expect(retained.events.map(\.tokens) == [10])
        #expect(retained.events.first?.issues.contains(.staleHistory) == true)
        collector = nil
        let restarted = Collector(locations: box.locations)
        let replay = await restarted.refresh()
        #expect(replay.events == retained.events)
        #expect(replay.coverage[.claudeCode]?.filesReused == 1)
        try box.write(file, assistant("msg", "request", [1,2,3,7]))
        let revised = await restarted.refresh()
        #expect(revised.events.map(\.tokens) == [13])
        #expect(revised.events.first?.issues.contains(.staleHistory) == false)
    }

    @Test func liveClaudeRevisionWinsOverRetiredCopyButNotAnotherLiveCopy() async throws {
        let box = try Sandbox()
        let old = "claude/projects/older.jsonl"
        let current = "claude/projects/live.jsonl"
        let before = assistant("msg", "r", [1,2,3,4])
        try box.write(old, before)
        let collector = Collector(locations: box.locations)
        _ = await collector.refresh()
        try FileManager.default.removeItem(at: box.base.appendingPathComponent(old))
        try box.write(current, assistant("msg", "r", [1,2,3,7]))
        let revised = await collector.refresh()
        #expect(revised.events.map(\.tokens) == [13])
        try box.write(old, before)
        let conflict = await collector.refresh()
        #expect(conflict.events.isEmpty)
        #expect(conflict.coverage[.claudeCode]?.issues[.conflictingSnapshots] == 1)
    }

    @Test func splitRequiresUniqueVerifiedTurnAndTime() async throws {
        for scenario in ["valid", "later", "unindexed", "otherTurn", "otherPath", "outOfRange"] {
            let box = try Sandbox()
            try database(box, id: "split", file: path, turn: scenario == "unindexed" ? nil : "t")
            if scenario == "outOfRange" {
                try box.sql("codex/thread_history_1.sqlite","UPDATE thread_turns SET rollout_end_ordinal=2")
            }
            let header = meta("split") + task("t")
            let archive = scenario == "otherPath" ? "codex/sessions/other.jsonl.zst" : path + ".zst"
            let prefix = meta("split") + task(scenario == "otherTurn" ? "u" : "t")
            try box.archive(archive, prefix + token(scenario == "later" ? 4 : 1,2,2))
            try box.write(path, header + token(2,5,3) + token(3,7,2))
            let collector = Collector(locations: box.locations)
            let snap = await collector.refresh()
            #expect(snap.events.map(\.tokens).reduce(0,+) == (scenario == "valid" ? 35 : 20))
            let warm = await collector.refresh()
            #expect(warm.events == snap.events)
        }
    }

    @Test func separatePhysicalStreamNeedsUniqueOrdinalProof() async throws {
        let box = try Sandbox()
        let h = UUID().uuidString
        let f = UUID().uuidString
        let other = UUID().uuidString
        let file = "codex/sessions/log-\(h)-\(f).jsonl"
        try database(box, id: h, file: file, turn: "old")
        try box.sql("codex/thread_history_1.sqlite","INSERT INTO thread_turns VALUES ('\(f)','fresh',1,4)")
        try box.archive("codex/archived_sessions/log-\(h).jsonl.zst", meta(h) + task("old") + token(1,2,2))
        try box.write(file,meta(h) + task("fresh") + token(2,3,3) + token(3,5,2))
        let collector = Collector(locations: box.locations)
        let first = await collector.refresh()
        #expect(first.events.map(\.tokens) == [10,15,10])
        #expect(first.events.map(\.stream) == [identifier(h),identifier(f),identifier(h)])
        #expect(first.events[0].issues.contains(.unavailableIndex))
        #expect(!first.events[1].issues.contains(.unindexedTurn))
        #expect(first.events[2].issues.contains(.unindexedTurn))
        try box.sql("codex/thread_history_1.sqlite","INSERT INTO thread_turns VALUES ('\(other)','fresh',1,4)")
        let ambiguous = await collector.refresh()
        #expect(ambiguous.events[1].issues.contains(.unindexedTurn))
        #expect(ambiguous.coverage[.codex]?.bytesRead == 0)
    }
}
