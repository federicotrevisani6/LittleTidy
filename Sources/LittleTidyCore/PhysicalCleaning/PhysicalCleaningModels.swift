import Foundation

/// How input is blocked during Physical Cleaning Mode.
///
/// - `.standard`: Uses AppKit kiosk presentation options and local event monitors while LittleTidy is
///   frontmost. Requires zero extra macOS privacy permissions (works cleanly on macOS 26 and macOS 27.3+
///   without Accessibility or System & App Protection Override).
/// - `.systemWide`: Additionally installs a session-wide `CGEventTap` to suppress media/brightness keys
///   and global shortcuts (such as Spotlight). Requires macOS input control permission.
public enum PhysicalCleaningLockMode: String, Sendable, Equatable, Codable, CaseIterable, Identifiable {
    case standard
    case systemWide

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .standard:
            return "Standard Lock (No Extra Permissions)"
        case .systemWide:
            return "System-Wide Lock (Includes Media & Global Keys)"
        }
    }

    public var shortTitle: String {
        switch self {
        case .standard:
            return "Standard Lock"
        case .systemWide:
            return "System-Wide Lock"
        }
    }

    public var requiresSystemInputPermission: Bool {
        self == .systemWide
    }
}

public struct PhysicalCleaningConfiguration: Sendable, Equatable, Codable {
    public static let minimumTimeoutSeconds = 30
    public static let maximumTimeoutSeconds = 600
    public static let defaultTimeoutSeconds = 180
    public static let supportedTimeoutSeconds = [60, 120, 180, 300, 600]

    public static let minimumEscapeTapCount = 3
    public static let maximumEscapeTapCount = 10
    public static let defaultEscapeTapCount = 5
    public static let defaultEscapeWindowSeconds: TimeInterval = 3.0
    public static let defaultHoldToUnlockSeconds: TimeInterval = 1.5

    public var lockMode: PhysicalCleaningLockMode
    public var lockTrackpad: Bool
    public var blackoutScreens: Bool
    public var timeoutSeconds: Int
    public var unlockEscapeTapCount: Int
    public var unlockEscapeWindowSeconds: TimeInterval

    public init(
        lockMode: PhysicalCleaningLockMode = .standard,
        lockTrackpad: Bool = false,
        blackoutScreens: Bool = true,
        timeoutSeconds: Int = Self.defaultTimeoutSeconds,
        unlockEscapeTapCount: Int = Self.defaultEscapeTapCount,
        unlockEscapeWindowSeconds: TimeInterval = Self.defaultEscapeWindowSeconds
    ) {
        self.lockMode = lockMode
        self.lockTrackpad = lockTrackpad
        self.blackoutScreens = blackoutScreens
        self.timeoutSeconds = Self.clampedTimeout(timeoutSeconds)
        self.unlockEscapeTapCount = min(
            max(unlockEscapeTapCount, Self.minimumEscapeTapCount),
            Self.maximumEscapeTapCount
        )
        self.unlockEscapeWindowSeconds = max(1.0, min(unlockEscapeWindowSeconds, 10.0))
    }

    public static func clampedTimeout(_ seconds: Int) -> Int {
        min(max(seconds, minimumTimeoutSeconds), maximumTimeoutSeconds)
    }

    public var formattedTimeout: String {
        Self.formatCountdown(seconds: timeoutSeconds)
    }

    public static func formatCountdown(seconds: Int) -> String {
        let clamped = max(0, seconds)
        let minutes = clamped / 60
        let remainder = clamped % 60
        return String(format: "%d:%02d", minutes, remainder)
    }
}

public enum PhysicalCleaningEventKind: Sendable, Equatable {
    case keyDown(keyCode: UInt16, isAutoRepeat: Bool)
    case keyUp(keyCode: UInt16)
    case flagsChanged
    case systemDefined
    case pointer
    case other
}

public enum PhysicalCleaningEventAction: Sendable, Equatable {
    case suppress
    case unlock
    case passThrough
}

public struct PhysicalCleaningEscapeProgress: Sendable, Equatable {
    public let taps: Int
    public let required: Int

    public init(taps: Int, required: Int) {
        self.required = max(1, required)
        self.taps = min(max(0, taps), self.required)
    }

    public var isComplete: Bool {
        taps >= required
    }
}

public enum PhysicalCleaningEndReason: Sendable, Equatable {
    case escapeSequence
    case holdButton
    case timeoutExpired
    case systemSleep
    case sessionResigned
    case focusLost
    case tapDisabledBySystem
    case applicationTerminating
    case manualStop

    public var userSummary: String {
        switch self {
        case .escapeSequence:
            return "Cleaning mode ended after pressing Esc to unlock."
        case .holdButton:
            return "Cleaning mode ended via the unlock button."
        case .timeoutExpired:
            return "Cleaning mode ended automatically when the safety timer expired."
        case .systemSleep:
            return "Cleaning mode ended because your Mac went to sleep."
        case .sessionResigned:
            return "Cleaning mode ended because the macOS session locked or switched."
        case .focusLost:
            return "Cleaning mode ended automatically because another system window took focus."
        case .tapDisabledBySystem:
            return "Cleaning mode ended because macOS stopped system-wide input blocking."
        case .applicationTerminating:
            return "Cleaning mode ended because LittleTidy closed."
        case .manualStop:
            return "Cleaning mode ended."
        }
    }
}

public enum PhysicalCleaningStartError: Error, Sendable, Equatable, LocalizedError {
    case inputPermissionRequired
    case eventTapCreationFailed

    public var errorDescription: String? {
        switch self {
        case .inputPermissionRequired:
            return "System-Wide Lock requires macOS input control permission (Accessibility, or System & App Protection Override on macOS 27.3+). You can use Standard Lock without granting extra permissions."
        case .eventTapCreationFailed:
            return "macOS did not allow system-wide input blocking (permission may be denied or set to Ask Every Time). You can start with Standard Lock instead."
        }
    }
}
