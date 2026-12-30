import AppKit
import Testing
@testable import TokenMeowCore
@testable import TokenMeow

struct ModelPresentationTests {
    @Test @MainActor func longModelNameAndExactAmountWithoutIdentity() async throws {
        try await withAppKit {
            _ = NSApplication.shared
            let sender = Agent.Dispatcher(id: "lab", name: "橘子实验室")
            let model = String(repeating: "model-extended-", count: 8)
            let event = UsageEvent(id: "usage", time: Examples.now, tool: .codex,
                                   agent: Agent(.worker, "recipient", dispatcher: sender),
                                   model: model, tokens: 1_203_900,
                                   issues: [], compressed: false, stream: nil)
            let stats = try Snapshot(events: [event], coverage: [:]).statistics(asOf: Examples.now)
            let f = PanelFixture()
            f.open(.init(statistics: stats))
            let button = try f.button("row-0")
            for fragment in [model, "1,203,900 Token", "100%"] {
                #expect(button.title.contains(fragment))
                #expect(button.accessibilityLabel()?.contains(fragment) == true)
            }
            let text = f.view.controls.flatMap {
                [$0.title, $0.toolTip ?? "", $0.accessibilityLabel() ?? "", $0.accessibilityHelp() ?? ""]
            }.joined()
            for fragment in [sender.name, "派发", "Agent", "Worker", "展开", "反查"] {
                #expect(!text.contains(fragment))
            }
            button.performClick(nil)
            #expect(f.view.rows.count == 1 && f.view.rows.first?.amount.tokens == 1_203_900)
        }
    }
}
