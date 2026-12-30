import Foundation
import Testing
@testable import TokenMeowCore

struct AliasTests {
    @Test func productionLocationsSurviveMissingRootsAndPreserveScopeIsolation() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        let privateRoot = URL(fileURLWithPath: "/private", isDirectory: true)
        let root = tmp.path.hasPrefix("/var/") ? privateRoot.appendingPathComponent(tmp.path) : tmp
        let home = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: home) }
        let project = home.appendingPathComponent(".claude/projects")
        let codex = home.appendingPathComponent(".codex/sessions")
        for url in [project, codex] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
        try Data(assistant("a", "b", [1, 2, 3, 4]).utf8).write(to: project.appendingPathComponent("a.jsonl"))
        let lines = meta("one") + task("one") + token(1, 3, 3)
        try Data(lines.utf8).write(to: codex.appendingPathComponent("b.jsonl"))
        let locations = Locations.current(home: home, environment: [:])
        let first = await Collector(locations: locations).refresh()
        #expect(first.events.map(\.tokens) == [15, 10])
        for dir in [project, codex] { try fm.removeItem(at: dir.deletingLastPathComponent()) }
        let missing = Locations.current(home: home, environment: [:])
        #expect(missing.codex == locations.codex && missing.claudeProjects == locations.claudeProjects)
        let offline = await Collector(locations: missing).refresh()
        #expect(offline.events.map(\.tokens) == [15, 10])
        #expect(offline.events.allSatisfy { $0.issues.contains(.staleHistory) })
        let report = try offline.statistics(asOf: Date(timeIntervalSince1970: 1_735_776_010), calendar: Calendar(identifier: .gregorian))
        #expect(report.last7Days.total?.tokens == 25 && report.last7Days.total?.cachedTokens == 25)
        let separate = Locations.current(home: home, environment: ["CODEX_HOME": home.appendingPathComponent("other").path])
        let other = await Collector(locations: separate).refresh()
        #expect(other.events.isEmpty)
    }
}

extension AliasTests {
    @Test func mixedLegacyCacheRemainsReadableWithCanonicalDirectoryEmpty() async throws {
        let box = try Sandbox()
        let fm = FileManager.default
        let locations = box.locations
        let cache = try #require(locations.cache)
        let source = "claude/projects/data.jsonl"
        try box.write(source, assistant("m", "r", [10, 20, 30, 40]))
        let snapshot = await Collector(locations: locations).refresh()
        #expect(snapshot.events.map(\.tokens) == [100])
        let canonical = locations.cacheDirectory(in: cache)
        let oldKey = opaque([locations.codex.path, locations.claudeProjects.path,
                             "/private" + locations.orca.path].joined(separator: "\0"))
        let legacy = cache.appendingPathComponent(oldKey)
        try fm.moveItem(at: canonical, to: legacy)
        try fm.createDirectory(at: canonical, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fm.removeItem(at: box.base.appendingPathComponent("claude"))
        let offline = await Collector(locations: box.locations).refresh()
        #expect(offline.events.map(\.tokens) == [100])
        #expect(offline.coverage[.claudeCode]?.availability == .cachedOnly)
        try box.write(source, assistant("m", "r", [10, 20, 30, 45]))
        let live = await Collector(locations: box.locations).refresh()
        #expect(live.events.map(\.tokens) == [105])
        #expect(live.events.first?.issues.contains(.staleHistory) == false)
    }
}
