import AppKit
import Testing

// In the command-line SwiftPM helper a stop of the outer run loop ends
// async main, even when tests are suspended. Enter a separate invocation
// outside the dispatch callback, before the first AppKit event. Only Swift
// Testing owns test completion, report writing and process termination.
let appKitHost = Task<Void, Never> {
    guard CommandLine.arguments.first?.hasSuffix("/swiftpm-testing-helper") == true,
          CommandLine.arguments.contains("swift-testing") else { return }
    await withCheckedContinuation { ready in
        let main = CFRunLoopGetMain()
        CFRunLoopPerformBlock(main, CFRunLoopMode.defaultMode.rawValue) {
            ready.resume()
            // A stop ends one turn. No work is resubmitted to Swift Testing.
            while CFRunLoopRunInMode(.defaultMode, .greatestFiniteMagnitude, false) == .stopped {
                continue
            }
        }
        CFRunLoopWakeUp(main)
    }
}

// Only synchronous UI operations share this queue. Let refresh tasks and
// their main-actor callbacks run between turns instead of queueing every
// tracking loop on the main actor at once.
@MainActor
private enum TrackingTurn {
    static var active = false
    static var waiting: [CheckedContinuation<Void, Never>] = []

    static func enter() async {
        if active {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            active = true
        }
    }

    static func leave() {
        // Resuming inline can chain every pending operation in this turn.
        DispatchQueue.main.async {
            if waiting.isEmpty { active = false }
            else { waiting.removeFirst().resume() }
        }
    }
}

// Keep AppKit's nested event tracking and the release of temporary views
// within a single turn, isolated from Swift Testing's outer async main loop.
@MainActor
func withAppKit(_ operation: @escaping @MainActor () throws -> Void) async throws {
    await appKitHost.value
    await TrackingTurn.enter()
    defer { TrackingTurn.leave() }
    try performTrackingTurn(operation)
}

@MainActor
private func performTrackingTurn(_ operation: @escaping @MainActor () throws -> Void) throws {
    var outcome: Result<Void, Error>?
    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
        MainActor.assumeIsolated {
            outcome = Result { try autoreleasepool(invoking: operation) }
        }
    }
    CFRunLoopRunInMode(.defaultMode, 0, false)
    // Service deferred AppKit work in a nested pass too, before the
    // Swift Testing executor resumes the outer run loop.
    CFRunLoopRunInMode(.defaultMode, 0, false)
    try #require(outcome).get()
}
