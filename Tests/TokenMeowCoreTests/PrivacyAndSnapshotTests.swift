import Foundation
import Testing
import CUsage
@testable import TokenMeowCore

struct PrivacyAndSnapshotTests {
    @Test func modelFilterAlsoCoversPriorCacheAndPreservesLabels() async throws {
        let box = try Sandbox()
        let key = ["sk", "proj", String(repeating: "X", count: 24)].joined(separator: "-")
        let tokenLike = "ghp" + "_" + String(repeating: "A", count: 20)
        let body = "user:This-is-unrelated-input"
        let ordinary = ["gpt-5.4-mini", "claude-opus-4-6", "task-validation-v123", "local:alpha_2.0"]
        for label in ordinary { #expect(modelName(label) == label) }
        for label in ["橘子 QA · 2", "Agent A — 设计", "开发助手 🐈"] {
            #expect(displayName(label) == label)
        }
        for invalid in [key, tokenLike, body, "prompt: unrelated text", String(repeating: "x", count: 200)] {
            #expect(modelName(invalid) == nil)
            #expect(displayName(invalid) == nil)
        }
        try box.write("codex/sessions/a.jsonl", meta("a") + task("turn", key) + token(1,2,2))
        try box.write("claude/projects/a.jsonl", assistant("m", "r", [1,2,3,4], model: tokenLike))
        var collector: Collector? = Collector(locations: box.locations)
        let first = await collector!.refresh()
        #expect(first.events.count == 2)
        #expect(first.events.allSatisfy { $0.model == nil && $0.issues.contains(.modelUnknown) })
        collector = nil

        // Emulate an older projection with an unsafe name, without logging its value.
        let cache = try #require(box.locations.cache)
        let walk = try #require(FileManager.default.enumerator(at: cache, includingPropertiesForKeys: nil))
        let paths = walk.allObjects.compactMap { $0 as? URL }.filter { $0.pathExtension == "projection" }
        #expect(paths.count == 2)
        for url in paths {
            let data = try Data(contentsOf: url)
            #expect(data.range(of: Data(key.utf8)) == nil)
            #expect(data.range(of: Data(tokenLike.utf8)) == nil)
            var old = try JSONDecoder().decode(Segment.self, from: data)
            if old.source == .codex {
                old.projection.stream.turn.model = body
                old.projection.codex[0].turn.model = key
            } else {
                old.projection.claude[0].model = tokenLike
            }
            try JSONEncoder().encode(old).write(to: url)
        }
        let warm = await Collector(locations: box.locations).refresh()
        #expect(warm.events == first.events)
        #expect(warm.coverage[.codex]?.bytesRead == 0)
        for url in paths {
            let data = try Data(contentsOf: url)
            for value in [key, tokenLike, body] { #expect(data.range(of: Data(value.utf8)) == nil) }
        }
    }

    @Test func absentSidecarsRemainReadOnlyAndPartial() async throws {
        let box = try Sandbox()
        let fm = FileManager.default
        let dir = box.locations.codex
        let path = dir.appendingPathComponent("sessions/log.jsonl").path.replacingOccurrences(of: "'", with: "''")
        try box.write("codex/sessions/log.jsonl", meta("id") + task("turn") + token(1,2,2))
        let tables = [
            ("state_5.sqlite", """
                CREATE TABLE threads(id,rollout_path,source);
                CREATE TABLE thread_spawn_edges(child_thread_id,parent_thread_id);
                INSERT INTO threads VALUES('id','\(path)','cli');
                """),
            ("thread_history_1.sqlite", """
                CREATE TABLE thread_turns(thread_id,turn_id,rollout_ordinal);
                INSERT INTO thread_turns VALUES('id','turn',1);
                """)
        ]
        var unchanged = [URL: Data]()
        for (name, sql) in tables {
            try box.sql("frozen/" + name, sql)
            let db = try #require(box.databases.last)
            try #require(sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil) == SQLITE_OK)
            let main = dir.appendingPathComponent(name)
            try fm.copyItem(at: box.base.appendingPathComponent("frozen/" + name), to: main)
            let bytes = try Data(contentsOf: main)
            #expect(Array(bytes[18...19]) == [2,2])
            unchanged[main] = bytes
        }

        let collector = Collector(locations: box.locations)
        let frozen = await collector.refresh()
        #expect(frozen.events.map(\.agent.kind) == [.codexStandalone])
        #expect(frozen.coverage[.codex]?.availability == .partial)
        #expect(frozen.coverage[.codex]?.issues[.unverifiedSnapshot] == 2)
        for (url, bytes) in unchanged {
            #expect(try Data(contentsOf: url) == bytes)
            #expect(!fm.fileExists(atPath: url.path + "-wal"))
            #expect(!fm.fileExists(atPath: url.path + "-shm"))
        }
        // An unmatched journal must not be silently bypassed by immutable mode.
        try box.write("codex/state_5.sqlite-wal", "unreadable")
        let unsafe = await collector.refresh()
        #expect(unsafe.events.map(\.agent.kind) == [.unknown])
        #expect(unsafe.coverage[.codex]?.availability == .partial)
        #expect(unsafe.events.first?.issues.contains(.unavailableIndex) == true)
        #expect(!fm.fileExists(atPath: dir.appendingPathComponent("state_5.sqlite-shm").path))
        try fm.removeItem(at: dir.appendingPathComponent("state_5.sqlite-wal"))
        for (name, _) in tables { try box.sql("codex/" + name, "SELECT count(*) FROM sqlite_master;") }
        let active = await collector.refresh()
        #expect(active.coverage[.codex]?.availability == .available)
        #expect(active.coverage[.codex]?.issues[.unverifiedSnapshot] == nil)
        #expect(active.coverage[.codex]?.bytesRead == 0)
    }
}
