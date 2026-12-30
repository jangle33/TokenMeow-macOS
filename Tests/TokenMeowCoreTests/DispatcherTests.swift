import Foundation
import Testing
@testable import TokenMeowCore

struct DispatcherTests {
    private let records = "orca/agent-session-domain.db"
    private let jobs = "orca/orchestration.db"
    private let registry = "orca/profiles/local/profile-state.db"

    private func fixture() throws -> Sandbox {
        let box = try Sandbox()
        try box.write("codex/sessions/roll.jsonl", meta("thread") + task("task") + token(4, 10, 10))
        let log = box.locations.codex.appendingPathComponent("sessions/roll.jsonl").path
            .replacingOccurrences(of: "'", with: "''")
        try box.sql("codex/state_5.sqlite", """
            CREATE TABLE threads(id,rollout_path);
            INSERT INTO threads VALUES('thread','\(log)');
            CREATE TABLE thread_spawn_edges(child_thread_id,parent_thread_id);
            CREATE TABLE thread_turns(thread_id,turn_id,rollout_ordinal);
            INSERT INTO thread_turns VALUES('thread','task',1);
            """)
        try box.sql(records, """
            CREATE TABLE agent_session_records(session_id,record_json);
            INSERT INTO agent_session_records VALUES
              ('recipient','{"location":{"workspaceId":"other"},"providerHandleChain":[{"handle":{"threadId":"thread"}}]}'),
              ('sender','{"location":{"workspaceId":"folder:workspace"},"providerHandleChain":[{"handle":{"threadId":"sender-thread"}}]}');
            CREATE TABLE journal_chat_state(session_id,workspace_id);
            INSERT INTO journal_chat_state VALUES('sender','workspace');
            CREATE TABLE journal_submission_attempts(session_id,codex_thread_id,codex_turn_id,submitted_at);
            INSERT INTO journal_submission_attempts VALUES('recipient','thread','task',1735689603000);
            """)
        try box.sql(jobs, """
            CREATE TABLE runs(id,coordinator_orca_session_id);
            INSERT INTO runs VALUES ('run','sender'),('other-run','other-sender');
            CREATE TABLE dispatch_contexts(assignee_orca_session_id,creator_orca_session_id,run_id,dispatched_at,completed_at);
            INSERT INTO dispatch_contexts VALUES('recipient','sender','run','2025-01-01 00:00:00','2025-01-01 00:00:02');
            """)
        try box.sql(registry, """
            CREATE TABLE profile_state_documents(domain,payload);
            INSERT INTO profile_state_documents VALUES('bots','[
              {"id":"bot","name":"桃子 & Co.","chatSessionId":"sender","folderWorkspaceId":"workspace"},
              {"id":"other-bot","name":"不可按工作区猜测","chatSessionId":"other-sender","folderWorkspaceId":"other"}]');
            """)
        return box
    }

    @Test func lateUsageAndRepeatedDispatchesKeepTheRecipient() async throws {
        let box = try fixture()
        let collector = Collector(locations: box.locations)
        let initial = await collector.refresh()
        let event = try #require(initial.events.first)
        #expect(event.agent.kind == .worker && event.agent.id == identifier("recipient"))
        #expect(event.agent.dispatcher?.id == identifier("bot"))
        #expect(event.agent.dispatcher?.name == "桃子 & Co.")
        #expect(event.agent.name == nil && !event.agent.isCurrentBotChat)
        try box.sql(jobs, "INSERT INTO dispatch_contexts VALUES('recipient','sender','run','2025-01-01 00:00:03',NULL)")
        try box.sql(records, "INSERT INTO journal_submission_attempts VALUES('recipient','thread','task',1735689603500)")
        let next = await collector.refresh()
        #expect(next.events == initial.events)
        #expect(next.coverage[.codex]?.bytesRead == 0)
        let report = try next.statistics(asOf: event.time).today
        #expect(report.total?.tokens == 50 && report.total?.count == 1)
        #expect(report.byModel.map(\.name) == ["test-model"])
        #expect(report.byModel.first?.amount == report.total)
        #expect(next.events.first?.agent.id == event.agent.id)
        let cache = try #require(box.locations.cache)
        let files = try #require(FileManager.default.enumerator(at: cache, includingPropertiesForKeys: nil))
        let paths = files.allObjects.compactMap { $0 as? URL }.filter { $0.pathExtension == "projection" }
        #expect(paths.count == 1)
        for path in paths {
            let text = try String(contentsOf: path, encoding: .utf8)
            #expect(!text.contains("桃子") && !text.contains("recipient") && !text.contains("sender"))
            #expect(!text.contains("dispatcher") && !text.contains(opaque("bot")))
            #expect(!text.contains(opaque("recipient")) && !text.contains(opaque("sender")))
        }
    }

    @Test func absentOrContradictoryEvidenceStaysGeneric() async throws {
        let mutations = [
            (records, "UPDATE journal_submission_attempts SET codex_turn_id='unrelated'"),
            (records, "UPDATE journal_submission_attempts SET submitted_at=1735689599000"),
            (records, "INSERT INTO journal_submission_attempts VALUES('another','thread','task',1735689603000)"),
            (records, "UPDATE journal_chat_state SET workspace_id='moved'"),
            (records, "DELETE FROM journal_chat_state; DELETE FROM agent_session_records WHERE session_id='sender'"),
            (registry, "UPDATE profile_state_documents SET payload=json_remove(payload,'$[0].folderWorkspaceId')"),
            (jobs, "UPDATE runs SET coordinator_orca_session_id='other-sender'"),
            (jobs, "INSERT INTO dispatch_contexts VALUES('recipient','other-sender','other-run',NULL,NULL)"),
            (jobs, "INSERT INTO dispatch_contexts VALUES('recipient','sender','missing',NULL,NULL)"),
            (jobs, "UPDATE dispatch_contexts SET dispatched_at='2025-01-01 00:01:00'"),
            (jobs, "DROP TABLE runs"),
            (registry, "DELETE FROM profile_state_documents"),
            (registry, "UPDATE profile_state_documents SET payload=json_set(payload,'$[0].chatSessionId','moved')"),
            (registry, "UPDATE profile_state_documents SET payload=json_set(payload,'$[0].createdAt',1735689610000)"),
            (registry, "UPDATE profile_state_documents SET payload=json_set(payload,'$[1].chatSessionId','sender')"),
            (registry, "UPDATE profile_state_documents SET payload=json_set(payload,'$[1].id','bot')"),
            (registry, "UPDATE profile_state_documents SET payload=json_set(payload,'$[0].name','prompt: hidden')"),
            (registry, "UPDATE profile_state_documents SET payload=json_set(payload,'$[0].name','password: hidden')"),
            (registry, "UPDATE profile_state_documents SET payload=json_set(payload,'$[0].name',printf('%070d',0))")
        ]
        for (database, sql) in mutations {
            let box = try fixture()
            try box.sql(database, sql)
            let snapshot = await Collector(locations: box.locations).refresh()
            let event = try #require(snapshot.events.first)
            #expect(event.agent.kind == .worker && event.agent.dispatcher == nil, "Mutation: \(sql)")
            let report = try snapshot.statistics(asOf: event.time).today
            #expect(report.total?.tokens == 50 && report.byModel.map(\.amount.tokens) == [50])
        }
    }

    @Test func missingAssignmentsKeepVerifiedTurnsSeparateAcrossRestart() async throws {
        let box = try fixture()
        try box.write("codex/sessions/main.jsonl", meta("sender-thread") + task("own") + token(5, 5, 5))
        try box.sql(records, """
            UPDATE agent_session_records SET record_json=json_set(record_json,'$.location.workspaceId','workspace');
            INSERT INTO journal_submission_attempts VALUES('sender','sender-thread','own',1735689604000);
            """)
        try box.sql(jobs, """
            CREATE TABLE saved AS SELECT * FROM dispatch_contexts;
            INSERT INTO dispatch_contexts VALUES('unrelated','sender','run',NULL,NULL);
            """)
        var first: Collector? = Collector(locations: box.locations)
        let original = await first!.refresh()
        #expect(original.events.map(\.agent.kind) == [.worker, .bot])
        #expect(original.events.last?.agent.isCurrentBotChat == true)
        try box.sql(jobs, "DELETE FROM dispatch_contexts WHERE assignee_orca_session_id='recipient'")
        let partial = await first!.refresh()
        first = nil
        try box.sql(jobs, "DELETE FROM dispatch_contexts")
        let collector = Collector(locations: box.locations)
        let restarted = await collector.refresh()
        try box.sql(jobs, "ALTER TABLE dispatch_contexts RENAME TO offline")
        let offline = await collector.refresh()
        #expect(offline.events.map(\.agent.kind) == [.orcaUnassigned, .orcaUnassigned])
        #expect(offline.coverage[.orca]?.availability == .partial)
        try box.sql(jobs, "ALTER TABLE offline RENAME TO dispatch_contexts")
        let empty = await collector.refresh()
        for snapshot in [partial, restarted, empty] {
            #expect(snapshot.events.map(\.id) == original.events.map(\.id))
            #expect(snapshot.events.map(\.agent.id) == original.events.map(\.agent.id))
            #expect(snapshot.events.map(\.agent.kind) == original.events.map(\.agent.kind))
            #expect(snapshot.events.first?.issues.contains(.missingDispatch) == true)
            #expect(snapshot.events.last == original.events.last)
            #expect(snapshot.coverage[.orca]?.availability == .partial)
            #expect(snapshot.coverage[.orca]?.issues[.missingDispatch] == 1)
            #expect(snapshot.coverage[.codex]?.bytesRead == 0)
            let report = try snapshot.statistics(asOf: #require(snapshot.events.last?.time)).today
            #expect(report.total?.tokens == 75 && snapshot.events.map(\.tokens) == [50, 25])
            #expect(snapshot.events.first?.agent.dispatcher == nil)
            #expect(report.byModel.map(\.amount.tokens) == [75])
        }
        try box.sql(jobs, "INSERT INTO dispatch_contexts SELECT * FROM saved")
        let recovered = await collector.refresh()
        #expect(recovered.events == original.events)
        #expect(recovered.coverage[.orca]?.availability == .available)
    }

    @Test func roleHistoryNeedsMatchingEvidenceAndYieldsToReassignment() async throws {
        let box = try fixture()
        try box.sql(jobs, "DELETE FROM dispatch_contexts")
        let collector = Collector(locations: box.locations)
        let cold = await collector.refresh()
        #expect(cold.events.first?.agent.kind != .worker)
        try box.sql(jobs, "INSERT INTO dispatch_contexts VALUES('recipient','sender','run',NULL,NULL)")
        let verified = await collector.refresh()
        #expect(verified.events.first?.agent.kind == .worker)
        try box.sql(jobs, "DELETE FROM dispatch_contexts")
        try box.sql(records, "DELETE FROM journal_submission_attempts")
        let weak = await collector.refresh()
        #expect(weak.events.first?.agent.kind == .worker && weak.events.first?.agent.dispatcher == nil)
        try box.sql(records, """
            INSERT INTO journal_submission_attempts VALUES('recipient','thread','task',NULL),
                                                          ('other-session','thread','task',NULL);
            """)
        let ambiguous = await collector.refresh()
        #expect(ambiguous.events.first?.agent.kind == .orcaUnassigned)
        try box.sql(records, "DELETE FROM journal_submission_attempts")
        try box.sql(records, "UPDATE agent_session_records SET session_id='replacement' WHERE session_id='recipient'")
        let uncertain = await collector.refresh()
        #expect(uncertain.events.first?.agent.kind == .orcaUnassigned)
        try box.sql(records, "INSERT INTO journal_submission_attempts VALUES('replacement','thread','task',NULL)")
        let corrected = await collector.refresh()
        #expect(corrected.events == cold.events)
        #expect(corrected.coverage[.orca]?.issues[.missingDispatch] == nil)
    }

    @Test func offlineProjectionLearnsTheRoleWithoutClaimingTheNextFile() async throws {
        let box = try fixture()
        let path = "codex/sessions/roll.jsonl"
        try box.sql(jobs, "DELETE FROM dispatch_contexts")
        // A projection written without a role has the original cache shape.
        var original: Collector? = Collector(locations: box.locations)
        let cold = await original!.refresh()
        #expect(cold.events.first?.agent.kind == .bot)
        original = nil
        try FileManager.default.removeItem(at: box.base.appendingPathComponent(path))
        try box.sql(jobs, "INSERT INTO dispatch_contexts VALUES('recipient','sender','run',NULL,NULL)")
        var offline: Collector? = Collector(locations: box.locations)
        let known = await offline!.refresh()
        #expect(known.events.first?.agent.kind == .worker)
        #expect(known.coverage[.codex]?.availability == .cachedOnly)
        offline = nil
        try box.sql(jobs, "DELETE FROM dispatch_contexts")
        try box.sql("codex/state_5.sqlite", """
            UPDATE threads SET id='sender-thread';
            INSERT INTO thread_turns VALUES('sender-thread','task',1);
            """)
        try box.sql(records, "INSERT INTO journal_submission_attempts VALUES('sender','sender-thread','task',NULL)")
        try box.write(path, meta("sender-thread") + task("task") + token(6, 3, 3))
        let replay = await Collector(locations: box.locations).refresh()
        #expect(replay.events.map(\.tokens) == [50, 15])
        #expect(replay.events.map(\.agent.kind) == [.worker, .bot])
        #expect(replay.events.first?.agent.id == known.events.first?.agent.id)
        #expect(replay.events.first?.agent.dispatcher == nil)
        #expect(replay.events.last?.agent.isCurrentBotChat == true)
        #expect(replay.coverage[.orca]?.issues[.missingDispatch] == 1)
    }

    private let state = "codex/state_5.sqlite"
    private let lateSubmission = "INSERT INTO journal_submission_attempts VALUES('recipient','thread','late',1735689609000)"
    private let lateIndex = "INSERT INTO thread_turns VALUES('thread','late',4)"

    private func twoRounds() throws -> Sandbox {
        let box = try fixture()
        try box.write("codex/sessions/roll.jsonl", task("late") + token(10, 13, 3), append: true)
        try box.write("codex/sessions/direct.jsonl", meta("sender-thread") + task("own") + token(5, 5, 5))
        try box.sql(state, lateIndex)
        try box.sql(records, """
            UPDATE agent_session_records SET record_json=json_set(record_json,'$.location.workspaceId','workspace');
            INSERT INTO journal_submission_attempts VALUES('sender','sender-thread','own',1735689604000);
            """)
        try box.sql(jobs, """
            CREATE TABLE saved AS SELECT * FROM dispatch_contexts;
            INSERT INTO dispatch_contexts VALUES('unrelated','sender','run',NULL,NULL);
            """)
        return box
    }

    private func checkRounds(_ snapshot: Snapshot, worker: Int128, named: Bool = false) throws {
        let report = try snapshot.statistics(asOf: #require(snapshot.events.last?.time)).today
        #expect(report.total?.tokens == 90 && report.total?.count == 3)
        let direct = snapshot.events.filter { $0.agent.kind == .bot }
        let assigned = snapshot.events.filter { $0.agent.kind == .worker }
        #expect(direct.map(\.tokens) == [25])
        #expect(assigned.allSatisfy { $0.agent.id == identifier("recipient") })
        #expect(assigned.reduce(Int128(0)) { $0 + Int128($1.tokens) } == worker)
        let consistent = assigned.allSatisfy { $0.agent.dispatcher?.name == "桃子 & Co." }
        #expect(consistent == named)
        #expect(report.byModel.map(\.name) == ["test-model"])
        #expect(report.byModel.first?.amount == report.total)
    }

    @Test func delayedTurnSurvivesPartialDispatchLossAndRestart() async throws {
        let box = try twoRounds()
        var collector: Collector? = Collector(locations: box.locations)
        let initial = await collector!.refresh()
        try checkRounds(initial, worker: 65)
        try box.sql(jobs, "DELETE FROM dispatch_contexts WHERE assignee_orca_session_id='recipient'")
        let partial = await collector!.refresh()
        try checkRounds(partial, worker: 65)
        #expect(partial.events.last?.issues.contains(.journalUnconfirmed) == true)
        #expect(partial.coverage[.orca]?.issues[.missingDispatch] == 2)
        // Losing the second index proves the provisional link was never made permanent.
        try box.sql(state, "DELETE FROM thread_turns WHERE turn_id='late'")
        collector = nil
        try box.sql(jobs, "DELETE FROM dispatch_contexts")
        let again = Collector(locations: box.locations)
        let gap = await again.refresh()
        try checkRounds(gap, worker: 50)
        #expect(gap.events.last?.agent.kind == .orcaUnassigned)
        #expect(gap.events.last?.issues.contains(.missingDispatch) == true)
        try box.sql(records, lateSubmission)
        let confirmed = await again.refresh()
        try checkRounds(confirmed, worker: 65)
        #expect(confirmed.events.last?.issues.contains(.journalUnconfirmed) == false)
        try box.sql(records, "DELETE FROM journal_submission_attempts WHERE codex_turn_id='late'")
        let remembered = await again.refresh()
        try checkRounds(remembered, worker: 65)
        for sample in [partial, gap, confirmed, remembered] {
            #expect(sample.events.map(\.id) == initial.events.map(\.id))
            #expect(sample.coverage[.codex]?.bytesRead == 0)
            #expect(sample.coverage[.orca]?.availability == .partial)
        }
        try box.sql(jobs, "INSERT INTO dispatch_contexts SELECT * FROM saved")
        try box.sql(state, lateIndex)
        try box.sql(records, lateSubmission)
        try checkRounds(await again.refresh(), worker: 65, named: true)
    }

    @Test func appendedTurnRequiresIndependentLinkToKnownRecipient() async throws {
        let box = try fixture()
        let collector = Collector(locations: box.locations)
        _ = await collector.refresh()
        try box.sql(jobs, "DELETE FROM dispatch_contexts")
        try box.write("codex/sessions/roll.jsonl", task("late") + token(10, 13, 3), append: true)
        let pending = await collector.refresh()
        #expect(pending.events.map(\.agent.kind) == [.worker, .orcaUnassigned])
        try box.sql(state, lateIndex)
        let indexed = await collector.refresh()
        #expect(indexed.events.map(\.agent.kind) == [.worker, .worker])
        try box.sql(state, "INSERT INTO thread_turns VALUES('thread','late',2),('thread','late',4)")
        let disputed = await collector.refresh()
        #expect(disputed.events.map(\.agent.kind) == [.worker, .orcaUnassigned])
        try box.sql(state, """
            DELETE FROM thread_turns WHERE rollout_ordinal=2;
            INSERT INTO thread_turns VALUES('second-thread','late',4);
            """)
        let ambiguous = await collector.refresh()
        #expect(ambiguous.events.map(\.agent.kind) == [.worker, .orcaUnassigned])
        try box.sql(records, lateSubmission)
        let verified = await collector.refresh()
        #expect(verified.events.map(\.agent.kind) == [.worker, .worker])
        #expect(verified.events.allSatisfy { $0.agent.dispatcher == nil })
        #expect(verified.events.map(\.tokens) == [50, 15])
    }

    @Test func submissionsCanArriveAfterBothDispatchAndTurnIndicesDisappear() async throws {
        let box = try twoRounds()
        try box.sql(records, "DELETE FROM journal_submission_attempts WHERE session_id='recipient'")
        var collector: Collector? = Collector(locations: box.locations)
        try checkRounds(await collector!.refresh(), worker: 65)
        collector = nil
        try box.sql(jobs, "DELETE FROM dispatch_contexts")
        try box.sql(state, "DELETE FROM thread_turns")
        let again = Collector(locations: box.locations)
        let unlinked = await again.refresh()
        #expect(unlinked.events.map(\.agent.kind) == [.orcaUnassigned, .bot, .orcaUnassigned])
        try box.sql(records, lateSubmission)
        try checkRounds(await again.refresh(), worker: 15)
        try box.sql(records, "INSERT INTO journal_submission_attempts VALUES('recipient','thread','task',NULL)")
        try checkRounds(await again.refresh(), worker: 65)
        try box.sql(jobs, "INSERT INTO dispatch_contexts SELECT * FROM saved")
        try checkRounds(await again.refresh(), worker: 65, named: true)
    }

    @Test func unrelatedLiveAssignmentCannotReplaceAnEarlierRecipientByHandleAlone() async throws {
        let box = try twoRounds()
        let collector = Collector(locations: box.locations)
        try checkRounds(await collector.refresh(), worker: 65)
        try box.sql(records, """
            DELETE FROM journal_submission_attempts WHERE session_id='recipient';
            UPDATE agent_session_records SET session_id='other' WHERE session_id='recipient';
            """)
        try box.sql(jobs, "UPDATE dispatch_contexts SET assignee_orca_session_id='other' WHERE assignee_orca_session_id='recipient'")
        let unknown = await collector.refresh()
        #expect(unknown.events.map(\.agent.kind) == [.orcaUnassigned, .bot, .orcaUnassigned])
        try box.sql(records, "UPDATE agent_session_records SET session_id='recipient' WHERE session_id='other'")
        try checkRounds(await collector.refresh(), worker: 65)
    }

    @Test func sharedHandleNeedsUniqueSubmissionEvenAcrossFiles() async throws {
        let box = try fixture()
        try box.sql(records, """
            INSERT INTO agent_session_records SELECT 'second',record_json
                FROM agent_session_records WHERE session_id='recipient';
            """)
        var collector: Collector? = Collector(locations: box.locations)
        let initial = await collector!.refresh()
        #expect(initial.events.first?.agent.kind == .worker)
        collector = nil
        try box.sql(jobs, "DELETE FROM dispatch_contexts")
        try box.write("codex/archived_sessions/later.jsonl", meta("thread") + task("late") + token(10, 3, 3))
        try box.sql(state, "INSERT INTO thread_turns VALUES('thread','late',1)")
        let again = Collector(locations: box.locations)
        let pending = await again.refresh()
        #expect(pending.events.map(\.agent.kind) == [.worker, .orcaUnassigned])
        try box.sql(records, lateSubmission)
        let resolved = await again.refresh()
        #expect(resolved.events.map(\.agent.kind) == [.worker, .worker])
        #expect(resolved.events.allSatisfy { $0.agent.id == identifier("recipient") })
        try box.sql(records, "UPDATE journal_submission_attempts SET session_id='second' WHERE codex_turn_id='late'")
        let other = await again.refresh()
        #expect(other.events.map(\.agent.kind) == [.worker, .bot])
    }

    @Test func conflictingOrReplacedHandleCannotBorrowWorkerIdentity() async throws {
        let box = try twoRounds()
        let collector = Collector(locations: box.locations)
        try checkRounds(await collector.refresh(), worker: 65)
        try box.sql(jobs, "DELETE FROM dispatch_contexts")
        try box.sql(records, """
            INSERT INTO agent_session_records SELECT 'replacement',record_json
                FROM agent_session_records WHERE session_id='recipient';
            """)
        try checkRounds(await collector.refresh(), worker: 50)
        try box.sql(records, lateSubmission)
        try checkRounds(await collector.refresh(), worker: 65)
        try box.sql(records, "INSERT INTO journal_submission_attempts VALUES('replacement','thread','late',NULL)")
        try checkRounds(await collector.refresh(), worker: 50)
        try box.sql(records, """
            DELETE FROM agent_session_records WHERE session_id='recipient';
            DELETE FROM journal_submission_attempts WHERE session_id='recipient';
            """)
        let changed = await collector.refresh()
        #expect(changed.events.map(\.agent.kind) == [.orcaUnassigned, .bot, .bot])
        try box.sql(records, "INSERT INTO journal_submission_attempts VALUES('replacement','thread','task',NULL)")
        let replaced = await collector.refresh()
        #expect(replaced.events.allSatisfy { $0.agent.kind == .bot })
        #expect(replaced.coverage[.orca]?.issues[.missingDispatch] == nil)
    }

    @Test func creatorLocationIsIndependentOfProviderHandles() async throws {
        let box = try fixture()
        let collector = Collector(locations: box.locations)
        for chain in ["[]", #"[{"handle":{"otherId":"example"}}]"#, "null"] {
            try box.sql(records, """
                UPDATE agent_session_records SET record_json=json_set(record_json,
                    '$.providerHandleChain',json('\(chain)'),'$.location.workspaceId','other') WHERE session_id='sender';
                """)
            let snapshot = await collector.refresh()
            let event = try #require(snapshot.events.first)
            let report = try snapshot.statistics(asOf: event.time).today
            #expect(event.agent.kind == .worker && event.agent.dispatcher == nil)
            #expect(report.total?.tokens == 50 && report.byModel.first?.name == "test-model")
            #expect(report.byModel.first?.amount == report.total)
            try box.sql(records, """
                UPDATE agent_session_records SET record_json=json_set(record_json,
                    '$.location.workspaceId','folder:workspace') WHERE session_id='sender';
                """)
            let restored = await collector.refresh()
            #expect(restored.events.first?.agent.dispatcher?.id == identifier("bot"))
        }
        try box.sql(records, """
            DELETE FROM journal_chat_state;
            INSERT INTO agent_session_records VALUES('sender','{"location":{"workspaceId":"other"}}');
            """)
        let duplicate = await collector.refresh()
        #expect(duplicate.events.first?.agent.dispatcher == nil)
    }

    @Test func sameNamesAndMixedEvidenceDoNotMergeAccounts() throws {
        let first = Agent.Dispatcher(id: "one", name: "桃子")
        let second = Agent.Dispatcher(id: "two", name: "桃子")
        let agents = [
            Agent(.bot, first.id, name: first.name),
            Agent(.worker, "a", dispatcher: first), Agent(.worker, "b", dispatcher: first),
            Agent(.worker, "c", dispatcher: second),
            Agent(.worker, "d", dispatcher: first), Agent(.worker, "d", dispatcher: second),
            Agent(.worker, "e", dispatcher: first), Agent(.worker, "e")
        ]
        let now = Date()
        let entries = agents.enumerated().map { index, agent in
            UsageEvent(id: String(index), time: now, tool: .codex, agent: agent, model: "demo",
                       tokens: 7, issues: [], compressed: false, stream: nil)
        }
        let report = try Snapshot(events: entries, coverage: [:]).statistics(asOf: now).today
        let reversed = try Snapshot(events: entries.reversed(), coverage: [:]).statistics(asOf: now).today
        #expect(report.byModel == reversed.byModel)
        #expect(report.total?.tokens == 56 && report.total?.count == 8)
        #expect(report.byModel.map(\.name) == ["demo"])
        #expect(report.byModel.first?.amount == report.total)
        let groups = Dictionary(grouping: entries, by: \.agent.id)
        #expect(groups.count == 6 && groups[first.id]?.map(\.tokens) == [7])
        #expect(groups["d"]?.map(\.agent.dispatcher) == [first, second])
        #expect(groups["e"]?.map(\.agent.dispatcher) == [first, nil])
    }

    @Test func registrationChangesApplyWithoutRecounting() async throws {
        let box = try fixture()
        let collector = Collector(locations: box.locations)
        let original = await collector.refresh()
        let first = try #require(original.events.first)
        try box.sql(registry, "UPDATE profile_state_documents SET payload=json_set(payload,'$[0].name','桃子 / 研发')")
        let renamed = await collector.refresh()
        #expect(renamed.events.first?.agent.dispatcher?.name == "桃子 / 研发")
        try box.sql(registry, "UPDATE profile_state_documents SET payload=json_set(payload,'$[0].chatSessionId','changed')")
        let moved = await collector.refresh()
        #expect(moved.events.first?.agent.dispatcher == nil)
        for sample in [renamed, moved] {
            #expect(sample.events.map(\.id) == [first.id] && sample.events.map(\.tokens) == [first.tokens])
            #expect(sample.events.map(\.agent.id) == [first.agent.id])
            #expect(sample.events.map(\.agent.kind) == [first.agent.kind])
        }
    }
}
