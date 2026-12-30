import Foundation
import Testing
@testable import TokenMeowCore

struct RecoveryTests {
    let file = "codex/sessions/nested/fixture.jsonl"
    let start = meta("opaque-source-marker") + task("opaque-turn-marker") + token(1, 3, 3)

    @Test func testIncompleteLineReplayRestartAndPrivacy() async throws {
        let box = try Sandbox()
        let unrelated = "{\"type\":\"response_item\",\"payload\":{\"text\":\"private-sentinel\"}}\n"
        let addition = token(2, 8, 5)
        let split = addition.index(addition.startIndex, offsetBy: 20)
        let head = String(addition[..<split])
        let tail = String(addition[split...])
        try box.write(file, unrelated + start + head)
        var first: Collector? = Collector(locations: box.locations)
        let cold = await first!.refresh()
        #expect(cold.events.map(\.tokens) == [15])
        #expect(cold.coverage[.codex]?.issues[.incompleteLine] == 1)
        for _ in 0..<2 {
            let warm = await first!.refresh()
            #expect(warm.events == cold.events)
            #expect(warm.coverage[.codex]?.bytesRead == 0)
        }
        first = nil
        let restarted = Collector(locations: box.locations)
        let restored = await restarted.refresh()
        #expect(restored.events == cold.events)
        #expect(restored.coverage[.codex]?.filesReused == 1)
        try box.write(file, tail, append: true)
        let update = await restarted.refresh()
        #expect(update.events.map(\.tokens) == [15,25])
        #expect(update.coverage[.codex]?.bytesRead == Int64(addition.utf8.count))
        #expect(update.coverage[.codex]?.issues[.incompleteLine] == nil)
        let raw = try String(contentsOf: box.base.appendingPathComponent(file), encoding: .utf8)
        #expect(raw == unrelated + start + addition)
        let cache = try #require(box.locations.cache)
        let fm = FileManager.default
        let walk = try #require(fm.enumerator(at: cache, includingPropertiesForKeys: nil))
        var files = 0
        for case let url as URL in walk.allObjects {
            let attributes = try fm.attributesOfItem(atPath: url.path)
            let permissions = try #require(attributes[.posixPermissions] as? NSNumber)
            if url.pathExtension == "projection" {
                files += 1
                #expect(permissions.intValue == 0o600)
                let projected = try String(contentsOf: url, encoding: .utf8)
                for forbidden in ["opaque-source-marker", "opaque-turn-marker", "private-sentinel", box.base.path, "fixture.jsonl"] {
                    #expect(!projected.contains(forbidden))
                }
            } else { #expect(permissions.intValue == 0o700) }
        }
        #expect(files == 1)
    }

    @Test func testDisconnectPermissionRestoreAndRotation() async throws {
        let box = try Sandbox()
        let fm = FileManager.default
        let source = box.base.appendingPathComponent(file)
        let offline = box.base.appendingPathComponent("offline")
        try box.write(file, start)
        let collector = Collector(locations: box.locations)
        let initial = await collector.refresh()
        try fm.moveItem(at: box.locations.codex, to: offline)
        let detached = await collector.refresh()
        #expect(detached.events.map(\.id) == initial.events.map(\.id))
        #expect(detached.coverage[.codex]?.availability == .cachedOnly)
        #expect(detached.events.first?.issues.contains(.staleHistory) == true)
        try fm.moveItem(at: offline, to: box.locations.codex)
        let connected = await collector.refresh()
        #expect(connected.events == initial.events)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: source.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: source.path) }
        if geteuid() != 0 {
            let restricted = await collector.refresh()
            #expect(restricted.events.map(\.tokens) == [15])
            #expect(restricted.coverage[.codex]?.issues[.unreadable] == 1)
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: source.path)
        try box.archive("codex/archived_sessions/a.jsonl.zst", start)
        try box.write(file, meta("rotated") + task("different") + token(2, 4, 4))
        let rotated = await collector.refresh()
        #expect(rotated.events.map(\.tokens) == [15,20])
        #expect(rotated.events.first?.compressed == true)
        #expect(rotated.events.allSatisfy { !$0.issues.contains(.staleHistory) })
        try box.write("codex/archived_sessions/a.jsonl.zst", "bad")
        let damaged = await collector.refresh()
        #expect(damaged.events.map(\.tokens) == [15,20])
        #expect(damaged.coverage[.codex]?.issues[.corruptArchive] == 1)
        try box.archive("codex/archived_sessions/a.jsonl.zst", start)
        let fixed = await collector.refresh()
        #expect(fixed.events == rotated.events)
    }

    @Test func testLongLineAndSameInodeReplacement() async throws {
        let box = try Sandbox()
        try box.write(file, start)
        let collector = Collector(locations: box.locations)
        _ = await collector.refresh()
        let stream = try FileHandle(forWritingTo: box.base.appendingPathComponent(file))
        try stream.truncate(atOffset: 0)
        let unrelated = "{\"type\":\"response_item\",\"payload\":\"" + String(repeating: "z", count: 9_000_000) + "\"}\n"
        let replacement = unrelated + meta("another") + task("changed") + token(2, 7, 7)
        try stream.write(contentsOf: Data(replacement.utf8))
        try stream.close()
        let next = await collector.refresh()
        #expect(next.events.map(\.tokens) == [15,35])
        #expect(next.events.first?.issues.contains(.staleHistory) == true)
        #expect(next.coverage[.codex]?.bytesRead == Int64(replacement.utf8.count))
        #expect(next.coverage[.codex]?.issues[.oversizedLine] == 1)
    }

    @Test func testBrokenCacheAndLinkRefusal() async throws {
        let box = try Sandbox()
        try box.write(file, start)
        var first: Collector? = Collector(locations: box.locations)
        _ = await first!.refresh()
        first = nil
        let folder = try #require(box.locations.cache)
        let urls = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        for case let url as URL in urls.allObjects where url.pathExtension == "projection" {
            try Data([0xff]).write(to: url)
        }
        let link = box.base.appendingPathComponent("codex/sessions/link.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: box.base.appendingPathComponent(file))
        let fixed = await Collector(locations: box.locations).refresh()
        #expect(fixed.events.map(\.tokens) == [15])
        #expect(fixed.coverage[.codex]?.issues[.cacheDamaged] == 1)
        #expect(fixed.coverage[.codex]?.issues[.unreadable] == 1)
        #expect(fixed.coverage[.codex]?.files == 1)
    }
}
