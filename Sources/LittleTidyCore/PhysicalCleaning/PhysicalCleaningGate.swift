import Foundation

/// Pure state machine governing which input events are suppressed during Physical Cleaning Mode
/// and detecting the deliberate Escape unlock sequence.
public struct PhysicalCleaningGate: Sendable, Equatable {
    /// Carbon virtual key code for the Escape key (`kVK_Escape`), layout-independent on macOS.
    public static let escapeKeyCode: UInt16 = 53

    public let configuration: PhysicalCleaningConfiguration
    private var escapeTapTimestamps: [TimeInterval] = []

    public init(configuration: PhysicalCleaningConfiguration) {
        self.configuration = configuration
    }

    public var currentEscapeProgress: PhysicalCleaningEscapeProgress {
        PhysicalCleaningEscapeProgress(
            taps: escapeTapTimestamps.count,
            required: configuration.unlockEscapeTapCount
        )
    }

    @discardableResult
    public mutating func pruneExpiredTaps(at timestamp: TimeInterval) -> PhysicalCleaningEscapeProgress {
        let cutoff = timestamp - configuration.unlockEscapeWindowSeconds
        escapeTapTimestamps.removeAll { $0 < cutoff }
        return currentEscapeProgress
    }

    public mutating func resetEscapeSequence() {
        escapeTapTimestamps.removeAll()
    }

    /// Evaluates an incoming input event and returns whether to suppress, pass through, or unlock.
    ///
    /// Safety rules:
    /// - All keyboard events (`keyDown`, `keyUp`, `flagsChanged`) and media/function keys (`systemDefined`)
    ///   are always suppressed so wiping never triggers commands.
    /// - Unlocking requires `unlockEscapeTapCount` distinct non-repeat Escape `keyDown` events within
    ///   `unlockEscapeWindowSeconds` with no other key pressed in between.
    /// - Pointer events are suppressed only when `configuration.lockTrackpad` is enabled.
    public mutating func handle(
        _ event: PhysicalCleaningEventKind,
        at timestamp: TimeInterval
    ) -> (action: PhysicalCleaningEventAction, escapeProgress: PhysicalCleaningEscapeProgress) {
        _ = pruneExpiredTaps(at: timestamp)

        switch event {
        case .keyDown(let keyCode, let isAutoRepeat):
            if keyCode == Self.escapeKeyCode {
                guard !isAutoRepeat else {
                    return (.suppress, currentEscapeProgress)
                }
                escapeTapTimestamps.append(timestamp)
                let progress = currentEscapeProgress
                if progress.isComplete {
                    escapeTapTimestamps.removeAll()
                    return (.unlock, progress)
                }
                return (.suppress, progress)
            } else {
                // Any non-Escape key resets the sequence so wiping across keys cannot unlock accidentally.
                escapeTapTimestamps.removeAll()
                return (.suppress, currentEscapeProgress)
            }

        case .keyUp, .flagsChanged, .systemDefined:
            return (.suppress, currentEscapeProgress)

        case .pointer:
            return (configuration.lockTrackpad ? .suppress : .passThrough, currentEscapeProgress)

        case .other:
            return (.passThrough, currentEscapeProgress)
        }
    }

    public static func validateStart(
        configuration: PhysicalCleaningConfiguration,
        systemInputPermissionGranted: Bool
    ) -> Result<Void, PhysicalCleaningStartError> {
        if configuration.lockMode.requiresSystemInputPermission && !systemInputPermissionGranted {
            return .failure(.inputPermissionRequired)
        }
        return .success(())
    }

    public static func remainingSeconds(
        startedAt: TimeInterval,
        now: TimeInterval,
        timeoutSeconds: Int
    ) -> Int {
        let elapsed = max(0, now - startedAt)
        let clampedTimeout = PhysicalCleaningConfiguration.clampedTimeout(timeoutSeconds)
        return max(0, Int(ceil(Double(clampedTimeout) - elapsed)))
    }
}
