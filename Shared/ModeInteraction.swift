import Foundation

/// Shared by the native recognizers and the headless gesture-contract checks.
/// A long press observes a ScrollView's touch; it never drives its scrolling.
enum ModeHoldPolicy {
    static let minimumDuration: TimeInterval = 0.5
    static let maximumDistance: Double = 8
    static let shrunkScale: Double = 0.72
}

/// The single synchronous completion path used by both Watch hold surfaces.
/// Keeping feedback ahead of the transition means cancellation of the later
/// animation/navigation task cannot swallow a successful hold's haptic.
@MainActor
enum ModeHoldCompletion {
    static func perform(haptic: () -> Void, transition: () -> Void) {
        precondition(Thread.isMainThread, "A Watch hold must complete on the main thread")
        haptic()
        transition()
    }
}

enum ModeRowAction {
    case tap
    case hold
}

/// A native Button owns short-touch activation. The simultaneous long press
/// only latches after it succeeds, so a failed hold never gates a normal tap.
/// The latch also consumes the Button's possible release after a successful hold.
struct ModeRowTouchState {
    private(set) var completedHold = false

    mutating func buttonActivated() -> ModeRowAction? {
        guard !completedHold else {
            completedHold = false
            return nil
        }
        return .tap
    }

    mutating func holdSucceeded(allowsEditor: Bool) -> ModeRowAction? {
        guard allowsEditor, !completedHold else { return nil }
        completedHold = true
        return .hold
    }

    mutating func reset() { completedHold = false }
}

/// A recognized row gesture has exactly one action. In particular, releasing a
/// successful hold cannot also select the mode and dismiss its calendar editor.
@MainActor
enum ModeRowInteraction {
    static func perform(
        _ action: ModeRowAction,
        allowsEditor: Bool,
        choose: () -> Void,
        openEditor: () -> Void
    ) {
        switch action {
        case .tap:
            choose()
        case .hold:
            if allowsEditor { openEditor() }
        }
    }
}

/// A deterministic model of the shipped long-press acceptance rules. Once a
/// touch moves too far, returning to the origin cannot turn it into a hold.
struct ModeHoldAttempt {
    private(set) var startedAt: TimeInterval?
    private(set) var greatestDistance: Double = 0
    private(set) var isCancelled = false
    private(set) var isComplete = false
    private(set) var didSucceed = false

    mutating func start(at time: TimeInterval) {
        startedAt = time
        greatestDistance = 0
        isCancelled = false
        isComplete = false
        didSucceed = false
    }

    mutating func recordMovement(distance: Double) {
        guard startedAt != nil, !isComplete else { return }
        greatestDistance = max(greatestDistance, abs(distance))
        if greatestDistance > ModeHoldPolicy.maximumDistance { isCancelled = true }
    }

    @discardableResult
    mutating func complete(at time: TimeInterval) -> Bool {
        guard let startedAt, !isComplete else { return false }
        isComplete = true
        didSucceed = !isCancelled && time - startedAt >= ModeHoldPolicy.minimumDuration
        return didSucceed
    }
}

enum ModePeekPolicy {
    static let learnedKey = "watchModeHoldLearned.v1"
    static let resetArgument = "--reset-mode-peek"
    static let forceArgument = "--force-mode-peek"

    static func shouldPeek(learned: Bool, force: Bool = false) -> Bool {
        !learned || force
    }

    static func resetRequested(arguments: [String]) -> Bool {
        arguments.contains(resetArgument)
    }

    static func forceRequested(arguments: [String]) -> Bool {
        arguments.contains(forceArgument)
    }

    /// Call only from the DEBUG simulator launch-argument path. Production
    /// learning is owned by the Watch's @AppStorage flag in local defaults.
    static func applyReset(arguments: [String], defaults: UserDefaults) {
        if resetRequested(arguments: arguments) { defaults.removeObject(forKey: learnedKey) }
    }
}

/// The peek itself is deliberately incapable of teaching the gesture. Only a
/// successful real timeline hold marks the interaction as learned.
struct ModePeekState {
    private(set) var learned: Bool
    let force: Bool
    private(set) var didCompletePeek = false

    init(learned: Bool, arguments: [String] = []) {
        self.learned = ModePeekPolicy.resetRequested(arguments: arguments) ? false : learned
        force = ModePeekPolicy.forceRequested(arguments: arguments)
    }

    var shouldPeek: Bool { ModePeekPolicy.shouldPeek(learned: learned, force: force) }

    mutating func completePeek() { didCompletePeek = true }

    mutating func realHoldSucceeded() { learned = true }
}
