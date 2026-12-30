import Foundation
import Testing
@testable import TokenMeowCore

struct CodexTests {
    @Test func testIndependentLogsReuseMetaAndSnapshots() async throws {
        let box = try Sandbox()
        let prefix = meta("reuse") + task("first", "earlier") + token(1, 6, 6)
        let tail = token(2, 6, 4) + task("next", "later") + token(3, 12, 6)
        try box.write("codex/sessions/dir/a.jsonl", prefix + tail)
        try box.archive("codex/archived_sessions/a.jsonl.zst", prefix + tail)
        try box.write("codex/sessions/b.jsonl", meta("reuse") + task("other") + token(4, 8, 8))
        let collector = Collector(locations: box.locations)
        let snapshot = await collector.refresh()
        #expect(snapshot.events.map(\.tokens) == [30, 30, 40])
        #expect(snapshot.events.map(\.model) == ["earlier", "later", "test-model"])
        #expect(snapshot.coverage[.codex]?.duplicates == 2)
        #expect(snapshot.events.allSatisfy { $0.agent.kind == .unknown })
        #expect(snapshot.coverage[.codex]?.compressedFiles == 1)
        #expect(snapshot.coverage[.claudeCode]?.availability == .notDetected)
        #expect(snapshot.coverage[.orca]?.availability == .notDetected)
    }

    @Test func testParentBaselineAndCopiedPrefix() async throws {
        let box = try Sandbox()
        let parent = meta("p") + task("old") + token(0, 10, 10)
        let inherited = meta("child", ",\"parent_thread_id\":\"p\",\"forked_from_id\":\"p\",\"subagent_history_start_ordinal\":5")
        try box.write("codex/sessions/parent.jsonl", parent)
        try box.write("codex/sessions/child.jsonl", inherited + parent + task("own") + token(1, 4, 4))
        try box.write("codex/sessions/fork.jsonl", meta("fork", ",\"forked_from_id\":\"p\"") +
                      task("forkTurn") + token(2, 13, 3) + token(3, 15, 2))
        try box.write("codex/sessions/bad.jsonl", meta("other", ",\"forked_from_id\":\"missing\"") +
                      task("bad") + token(4, 12, 2) + token(5, 15, 3))
        let snapshot = await Collector(locations: box.locations).refresh()
        #expect(snapshot.events.map(\.tokens) == [50, 20, 15, 10, 15])
        #expect(snapshot.coverage[.codex]?.issues[.unknownBaseline] == 1)
        #expect(snapshot.events.filter { $0.agent.kind == .codexChild }.count == 1)
    }

    @Test func testCounterValidationAndMissingMetadata() async throws {
        let box = try Sandbox()
        let mismatched = token(5, 10, 1).replacingOccurrences(of: "\"cached_input_tokens\":1,",
                                                              with: "\"cached_input_tokens\":0,")
        try box.write("codex/sessions/test.jsonl", meta("thread") +
            token(1, 3, 3) + token(2, 3, 1) + token(3, 7, 2) + token(4, 9, 2) +
            mismatched + token(6, 11, 1, write: 1))
        let snapshot = await Collector(locations: box.locations).refresh()
        #expect(snapshot.events.map(\.tokens) == [15, 10])
        #expect(snapshot.events.allSatisfy { $0.model == nil && $0.issues.contains(.modelUnknown) })
        #expect(snapshot.coverage[.codex]?.unchangedCounters == 1)
        #expect(snapshot.coverage[.codex]?.issues[.counterMismatch] == 2)
        #expect(snapshot.coverage[.codex]?.issues[.unsupportedWrite] == 1)
    }

    @Test func testReadOnlyWALAttribution() async throws {
        let box = try Sandbox()
        let threads = ["worker", "current", "history", "unassigned", "spawned", "standalone", "conflict"]
        let root = box.locations.codex.appendingPathComponent("sessions").path.replacingOccurrences(of: "'", with: "''")
        var state = """
        CREATE TABLE threads(id, rollout_path, source, model);
        CREATE TABLE thread_spawn_edges(child_thread_id,parent_thread_id);
        INSERT INTO thread_spawn_edges VALUES ('spawned','current');
        """
        var history = "CREATE TABLE thread_turns(thread_id,turn_id,rollout_ordinal);"
        var agents = """
        CREATE TABLE agent_session_records(session_id, record_json);
        CREATE TABLE journal_chat_state(session_id, workspace_id);
        CREATE TABLE journal_submission_attempts(session_id,codex_thread_id,codex_turn_id);
        """
        for (n,id) in threads.enumerated() {
            var parent = id == "spawned" ? ",\"parent_thread_id\":\"current\"" : ""
            if id == "history" {
                parent += ",\"forked_from_id\":\"current\",\"forked_from_ordinal_exclusive\":12"
            }
            try box.write("codex/sessions/\(id).jsonl", meta(id, parent) + task("t\(n)") + token(n, 1, 1))
            let source = id == "standalone" ? "cli" : "vscode"
            state += "INSERT INTO threads VALUES ('\(id)','\(root)/\(id).jsonl','\(source)','wrong');"
            history += "INSERT INTO thread_turns VALUES ('\(id)','t\(n)',\(id == "history" ? 13 : 1));"
            if ["spawned", "standalone"].contains(id) { continue }
            let folder = id == "unassigned" ? "other" : "registered"
            let handle = "{\"handle\":{\"threadId\":\"\(id)\"}}"
            let journal = id == "conflict" ? "different" : folder
            agents += """
            INSERT INTO agent_session_records VALUES ('s\(n)','{"location":{"workspaceId":"folder:\(folder)"},"providerHandleChain":[\(handle),\(handle)],"botContextKeys":["irrelevant"]}');
            INSERT INTO journal_chat_state VALUES ('s\(n)','folder:\(journal)');
            INSERT INTO journal_submission_attempts VALUES ('s\(n)','\(id)','t\(n)');
            """
        }
        try box.sql("codex/state_5.sqlite", state)
        try box.sql("codex/thread_history_1.sqlite", history)
        try box.sql("orca/agent-session-domain.db", agents)
        try box.sql("orca/orchestration.db", """
            CREATE TABLE dispatch_contexts(assignee_orca_session_id,creator_orca_session_id,acts_for);
            INSERT INTO dispatch_contexts VALUES ('s0','s1','bot_work');
            """)
        try box.sql("orca/profiles/local/profile-state.db", """
            CREATE TABLE profile_state_documents(domain,payload);
            INSERT INTO profile_state_documents VALUES ('bots','[{"id":"bot","name":"Fixture","folderWorkspaceId":"registered","chatSessionId":"s1"}]');
            """)
        let snap = await Collector(locations: box.locations).refresh()
        #expect(snap.coverage[.orca]?.matchedThreads == 5)
        #expect(snap.events.map(\.agent.kind) == [.worker,.bot,.bot,.orcaUnassigned,.orcaChild,.codexStandalone,.orcaUnassigned])
        #expect(snap.events.filter(\.agent.isCurrentBotChat).count == 1)
        #expect(Set(snap.events.filter { $0.agent.kind == .bot }.compactMap(\.agent.id)).count == 1)
        #expect(snap.events.allSatisfy { $0.model == "test-model" && !$0.issues.contains(.missingTurn) })
        #expect(snap.events.allSatisfy { !$0.issues.contains(.ordinalMismatch) && !$0.issues.contains(.unindexedTurn) })
        #expect(snap.events.first { $0.agent.kind == .bot }?.agent.name == "Fixture")
        #expect(snap.events.last?.issues.contains(.inconsistentAttribution) == true)
    }

    @Test func testCrossDayPlateauRollbackAndChangingTurnModel() async throws {
        let box = try Sandbox()
        let yesterday = token(1, 6, 6).replacingOccurrences(of: "2025-01-01T00:00:01", with: "2024-12-31T15:59:59")
        let midnight = token(2, 6, 3).replacingOccurrences(of: "2025-01-01T00:00:02", with: "2024-12-31T16:00:00")
        let history = meta("history") + task("before", "model-one") + yesterday + midnight
        let after = task("after", "model-two") + token(3, 4, 1) + token(4, 6, 2) + token(5, 8, 2)
        try box.write("codex/sessions/thread.jsonl", history + after)
        let snapshot = await Collector(locations: box.locations).refresh()
        let boundary = try Date.ISO8601FormatStyle().parse("2024-12-31T16:00:00Z")
        let filtered = snapshot.events.filter { $0.time >= boundary }
        #expect(filtered.map(\.tokens) == [10])
        #expect(filtered.first?.model == "model-two")
        #expect(snapshot.coverage[.codex]?.unchangedCounters == 2)
        #expect(snapshot.coverage[.codex]?.issues[.counterMismatch] == 1)
    }
}
