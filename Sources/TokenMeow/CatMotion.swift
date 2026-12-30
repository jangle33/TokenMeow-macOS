import AppKit

struct CatFrame: Equatable {
    let pose: CatPose
    var phase: Int = 0

    // Both renderers use flipped coordinates. Positive means left paw down.
    var typingPaws: (left: CGFloat, right: CGFloat) {
        let left = phase == 0 ? 0.6 : CGFloat(phase)
        return (left, -left)
    }
}

struct CatMotion {
    private static let key = "catMotionEnabled"
    let defaults: UserDefaults

    var enabled: Bool {
        get { defaults.object(forKey: Self.key) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.key) }
    }
}

/// One clock for both surfaces. Only typing repeats, independently of collection.
@MainActor
final class CatAnimator {
    static let interval: TimeInterval = 0.16
    private(set) var frame: CatFrame?
    private var timer: Timer?
    private var steps = ArraySlice<Int>()
    var onFrame: ((CatFrame) -> Void)?
    var running: Bool { timer != nil }

    static func gesture(_ pose: CatPose) -> [Int] {
        switch pose {
        case .resting: []
        case .watching: [-1, 0, 1, 0]
        case .typing: [1, -1]
        case .goal: [1, 0, 1, 0]
        }
    }

    func show(_ pose: CatPose, enabled: Bool, reduced: Bool) {
        let moves = enabled && !reduced
        let typing = moves && pose == .typing
        // A refresh must not shift the next beat. Only typing resumes in place.
        guard frame?.pose != pose || (!moves && running) || (typing && !running) else { return }
        stop()
        if moves { steps = Self.gesture(pose)[...] }
        let first = typing ? steps.removeFirst() : 0
        if !steps.isEmpty {
            let clock = Timer(fire: .now.addingTimeInterval(Self.interval), interval: Self.interval,
                              repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                // Installed exclusively on the main run loop, including event tracking.
                MainActor.assumeIsolated { self.advance() }
            }
            timer = clock
            RunLoop.main.add(clock, forMode: .common)
        }
        render(CatFrame(pose: pose, phase: first))
    }

    func advance() {
        guard let frame, let phase = steps.popFirst() else { return }
        if steps.isEmpty {
            if frame.pose == .typing { steps = Self.gesture(.typing)[...] }
            else { stop() }
        }
        render(CatFrame(pose: frame.pose, phase: phase))
    }

    private func render(_ next: CatFrame) {
        guard next != frame else { return }
        frame = next
        onFrame?(next)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        steps = []
    }
}
