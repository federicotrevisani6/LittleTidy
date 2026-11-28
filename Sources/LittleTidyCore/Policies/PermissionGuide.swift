import Foundation

/// What a macOS permission unlocks in LittleTidy and which Smart Care cards
/// depend on it, so the guide can explain it before anyone hits a wall.
public enum PermissionKind: String, CaseIterable, Identifiable, Sendable {
    case fullDiskAccess

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fullDiskAccess: "Full Disk Access"
        }
    }

    /// One sentence on what it unlocks and what happens without it.
    public var unlocks: String {
        switch self {
        case .fullDiskAccess:
            "Lets LittleTidy read the Trash, iPhone and iPad backups, and Mail attachments. On macOS 27.3+, you can grant access only to the specific folders you want; anything else stays untouched and shows \"Needs access\"."
        }
    }

    public var affectedCards: [SmartCareCardID] {
        switch self {
        case .fullDiskAccess: [.trash, .iosBackups, .mailAttachments]
        }
    }

    public var settingsURL: URL {
        switch self {
        case .fullDiskAccess: FullDiskAccess.settingsURL
        }
    }
}

/// "Allowed" is shown only when probes confirmed every present protected area.
/// "Partial access" reflects macOS 27.3 per-folder grants where some areas are
/// readable and others are still restricted.
public enum PermissionState: String, Sendable, Equatable {
    case confirmed
    case partial
    case notConfirmed

    public var label: String {
        switch self {
        case .confirmed: "Allowed"
        case .partial: "Partial access"
        case .notConfirmed: "Not confirmed"
        }
    }
}

public struct PermissionItem: Identifiable, Equatable, Sendable {
    public var id: PermissionKind { kind }
    public let kind: PermissionKind
    public let state: PermissionState
    public let areaStatuses: [ProtectedAreaStatus]
    public let missingCards: [SmartCareCardID]

    public init(
        kind: PermissionKind,
        state: PermissionState,
        areaStatuses: [ProtectedAreaStatus] = [],
        missingCards: [SmartCareCardID]? = nil
    ) {
        self.kind = kind
        self.state = state
        self.areaStatuses = areaStatuses
        if let missingCards {
            self.missingCards = missingCards
        } else {
            self.missingCards = state == .confirmed ? [] : kind.affectedCards
        }
    }
}

public enum PermissionGuide {
    public static func items(fullDiskAccessConfirmed: Bool) -> [PermissionItem] {
        let snapshot = fullDiskAccessConfirmed
            ? FullDiskAccessSnapshot.allConfirmed()
            : FullDiskAccessSnapshot.noneConfirmed()
        return items(from: snapshot)
    }

    public static func items(from snapshot: FullDiskAccessSnapshot) -> [PermissionItem] {
        PermissionKind.allCases.map { kind in
            switch kind {
            case .fullDiskAccess:
                let state: PermissionState = switch snapshot.coverage {
                case .full: .confirmed
                case .partial: .partial
                case .none: .notConfirmed
                }
                return PermissionItem(
                    kind: kind,
                    state: state,
                    areaStatuses: snapshot.areaStatuses.filter { $0.area.requiresFullDiskAccess },
                    missingCards: snapshot.affectedCards
                )
            }
        }
    }

    /// Whether the first-launch guide should appear: something is not
    /// fully confirmed and the person has not chosen "Not now" before.
    public static func shouldPresent(items: [PermissionItem], dismissedBefore: Bool) -> Bool {
        !dismissedBefore && items.contains { $0.state != .confirmed }
    }

    /// The cards that stay in "Needs access" because of what is not confirmed.
    public static func affectedCards(in items: [PermissionItem]) -> [SmartCareCardID] {
        items.flatMap(\.missingCards)
    }
}
