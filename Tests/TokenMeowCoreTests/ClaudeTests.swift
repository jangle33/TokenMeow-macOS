import Foundation
import Testing
@testable import TokenMeowCore

struct ClaudeTests {
    @Test func testZeroedCopiesInBothOrders() async throws {
        // Synthetic regression for anthropics/claude-code #95555 and its follow-up.
        // Include duplicates in another session, nested usage and contradictory zero copies.
        let zero = [0, 0, 0, 0]
        let split = ",\"cache_creation\":{\"ephemeral_1h_input_tokens\":11}"
        let nested = ",\"cache_creation\":{\"ephemeral_1h_input_tokens\":25},\"iterations\":[{\"input_tokens\":2,\"cache_creation_input_tokens\":25,\"cache_read_input_tokens\":31,\"output_tokens\":5}]"
        let a = assistant("a", "one", [2,11,57,4], extra: split, model: "model-a")
        let az = assistant("a", "one", zero, extra: split, model: "model-a")
        let b = assistant("b", "two", [2,25,31,5], 2, extra: nested, model: "model-b")
        let bz = assistant("b", "two", zero, 3, extra: nested, model: "model-b", session: "copy")
        for reversed in [false, true] {
            let box = try Sandbox()
            let lines = reversed ? [b,b,az,a] : [a,az,b,b]
            try box.write("claude/projects/project/log.jsonl", lines.joined())
            try box.write("claude/projects/copy/log.jsonl", bz + bz)
            let collector = Collector(locations: box.locations)
            for _ in 0..<3 {
                let snap = await collector.refresh()
                #expect(snap.events.map(\.tokens) == [74,63])
                #expect(snap.events.reduce(0) { $0 + $1.tokens } == 137)
                #expect(snap.coverage[.claudeCode]?.duplicates == 4)
            }
        }
    }

    @Test func testRevisionsMissingIDsAndConflicts() async throws {
        let box = try Sandbox()
        let v = [1,2,3,4]
        try box.write("claude/projects/main.jsonl",
            assistant("a", "r", v, 1, final: false) +
            assistant("a", nil, [1,2,3,7], 2) + assistant(nil, "r", v, 1, final: false) +
            assistant(nil, "request", v, 3, final: false) + assistant("single", nil, v, 4) +
            assistant(nil, nil, v) + assistant("conflict", "first", v) + assistant("conflict", "second", v) +
            assistant("x", "same", v) + assistant("y", "same", v) +
            assistant("z", "zero", [0,0,0,0], extra: ",\"iterations\":[{\"output_tokens\":45}]") +
            assistant("bad", "rev", [1,2,3,9], 1, final: false) + assistant("bad", "rev", v, 2))
        try box.write("claude/projects/a/subagents/deeper/child.jsonl", assistant("child", "sub", v, 5))
        let snap = await Collector(locations: box.locations).refresh()
        #expect(snap.events.map(\.tokens) == [13,10,10,10])
        #expect(snap.events.last?.agent.kind == .claudeSubagent)
        let issues = try #require(snap.coverage[.claudeCode]?.issues)
        #expect(issues[.missingID] == 1)
        #expect(issues[.missingFinal] == 1)
        #expect(issues[.invalidUsage] == 1)
        #expect(issues[.ambiguousID] == 4)
        #expect(issues[.conflictingSnapshots] == 1)
    }

    @Test func testProjectDiscovery() {
        let root = URL(fileURLWithPath: "/synthetic")
        let defaults = Locations.current(home: root, environment: [:])
        #expect(defaults.claudeProjects.path == "/synthetic/.claude/projects")
        let override = Locations.current(home: root, environment: ["CODEX_HOME": "/x", "CLAUDE_CONFIG_DIR": "/y"])
        #expect(override.codex.path == "/x")
        #expect(override.claudeProjects.path == "/y/projects")
    }

    @Test func testIncrementalRevisionAndIndependentMessage() async throws {
        let box = try Sandbox()
        let source = "claude/projects/project/first.jsonl"
        let partial = assistant("message", "request", [2,3,4,1], final: false)
        let final = assistant("message", "request", [2,3,4,21], 3)
        try box.write(source, partial)
        let collector = Collector(locations: box.locations)
        let before = await collector.refresh()
        #expect(before.events.map(\.tokens) == [10])
        #expect(before.events.first?.issues.contains(.missingFinal) == true)
        try box.write(source, final, append: true)
        try box.write("claude/projects/other/copy.jsonl", final + assistant("other", nil, [1,2,3,4], 5))
        let after = await collector.refresh()
        #expect(after.events.map(\.tokens) == [30,10])
        #expect(after.events.first?.id == before.events.first?.id)
        #expect(after.events.first?.issues.contains(.missingFinal) == false)
        #expect(after.coverage[.claudeCode]?.duplicates == 2)
        let replay = await collector.refresh()
        #expect(replay.events == after.events)
        #expect(replay.coverage[.claudeCode]?.bytesRead == 0)
    }
}
