import Foundation

/// Protected user locations that LittleTidy reads for specific Smart Care and cache features.
///
/// On macOS 27.3+, users can grant Full Disk Access to individual folders rather than the
/// entire disk. Probing each location directly lets LittleTidy reflect partial access honestly
/// without touching unrelated private folders (such as Safari or Suggestions).
public enum ProtectedArea: String, CaseIterable, Identifiable, Sendable {
    case trash
    case iosBackups
    case mailDownloads
    case libraryCaches

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .trash: "Trash"
        case .iosBackups: "iPhone & iPad Backups"
        case .mailDownloads: "Mail Downloads"
        case .libraryCaches: "Application Caches"
        }
    }

    public var relativePath: String {
        switch self {
        case .trash: ".Trash"
        case .iosBackups: "Library/Application Support/MobileSync/Backup"
        case .mailDownloads: "Library/Containers/com.apple.mail/Data/Library/Mail Downloads"
        case .libraryCaches: "Library/Caches"
        }
    }

    /// Fallback directory checked only if the primary Mail Downloads folder has not been created yet.
    public var fallbackRelativePath: String? {
        switch self {
        case .mailDownloads: "Library/Mail"
        case .trash, .iosBackups, .libraryCaches: nil
        }
    }

    public var displayPath: String {
        "~/" + relativePath
    }

    public var cardID: SmartCareCardID {
        switch self {
        case .trash: .trash
        case .iosBackups: .iosBackups
        case .mailDownloads: .mailAttachments
        case .libraryCaches: .caches
        }
    }

    /// Whether this location normally requires Full Disk Access on modern macOS.
    public var requiresFullDiskAccess: Bool {
        switch self {
        case .trash, .iosBackups, .mailDownloads: true
        case .libraryCaches: false
        }
    }

    public func url(homeDirectory: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: (homeDirectory as NSString).appendingPathComponent(relativePath), isDirectory: true)
    }

    public func fallbackURL(homeDirectory: String = NSHomeDirectory()) -> URL? {
        fallbackRelativePath.map {
            URL(fileURLWithPath: (homeDirectory as NSString).appendingPathComponent($0), isDirectory: true)
        }
    }
}

public enum FolderAccessStatus: String, Sendable, Equatable {
    case allowed
    case denied
    case notPresent
    case unknown

    public var label: String {
        switch self {
        case .allowed: "Allowed"
        case .denied: "Needs access"
        case .notPresent: "Not on this Mac"
        case .unknown: "Not confirmed"
        }
    }
}

public enum FullDiskAccessCoverage: Sendable, Equatable {
    case full
    case partial(allowedCount: Int, totalChecked: Int)
    case none
}

public struct ProtectedAreaStatus: Identifiable, Equatable, Sendable {
    public var id: ProtectedArea { area }
    public let area: ProtectedArea
    public let status: FolderAccessStatus

    public init(area: ProtectedArea, status: FolderAccessStatus) {
        self.area = area
        self.status = status
    }
}

/// Point-in-time snapshot of access across each protected area LittleTidy uses.
public struct FullDiskAccessSnapshot: Equatable, Sendable {
    public let statuses: [ProtectedArea: FolderAccessStatus]

    public init(statuses: [ProtectedArea: FolderAccessStatus]) {
        self.statuses = statuses
    }

    public static func allConfirmed() -> FullDiskAccessSnapshot {
        FullDiskAccessSnapshot(
            statuses: Dictionary(uniqueKeysWithValues: ProtectedArea.allCases.map { ($0, .allowed) })
        )
    }

    public static func noneConfirmed() -> FullDiskAccessSnapshot {
        FullDiskAccessSnapshot(
            statuses: Dictionary(uniqueKeysWithValues: ProtectedArea.allCases.map { area in
                (area, area.requiresFullDiskAccess ? .denied : .allowed)
            })
        )
    }

    public func status(for area: ProtectedArea) -> FolderAccessStatus {
        statuses[area] ?? .unknown
    }

    public var areaStatuses: [ProtectedAreaStatus] {
        ProtectedArea.allCases.map { ProtectedAreaStatus(area: $0, status: status(for: $0)) }
    }

    /// Protected areas that exist on disk and require Full Disk Access.
    private var presentProtectedAreas: [ProtectedArea] {
        ProtectedArea.allCases.filter { $0.requiresFullDiskAccess && status(for: $0) != .notPresent }
    }

    public var coverage: FullDiskAccessCoverage {
        let checked = presentProtectedAreas
        guard !checked.isEmpty else {
            return status(for: .libraryCaches) == .allowed ? .full : .none
        }
        let allowedCount = checked.count { status(for: $0) == .allowed }
        if allowedCount == checked.count {
            return .full
        }
        if allowedCount > 0 {
            return .partial(allowedCount: allowedCount, totalChecked: checked.count)
        }
        return .none
    }

    public var hasFullAccess: Bool {
        coverage == .full
    }

    public var hasAnyConfirmedProtectedAccess: Bool {
        presentProtectedAreas.contains { status(for: $0) == .allowed }
    }

    public var deniedProtectedAreas: [ProtectedArea] {
        ProtectedArea.allCases.filter {
            $0.requiresFullDiskAccess && (status(for: $0) == .denied || status(for: $0) == .unknown)
        }
    }

    public var affectedCards: [SmartCareCardID] {
        deniedProtectedAreas.map(\.cardID)
    }
}

public enum FullDiskAccess: Sendable {
    /// Probes each protected area that LittleTidy actually reads without touching unrelated
    /// private folders (such as Safari or Suggestions).
    ///
    /// Cache this snapshot rather than calling it inside frequent UI/property observers so users
    /// configured with macOS 27.3 "Ask Every Time" are never spammed with prompts.
    public static func probe(
        homeDirectory: String = NSHomeDirectory(),
        directoryReader: (String) throws -> [String] = { try FileManager.default.contentsOfDirectory(atPath: $0) },
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> FullDiskAccessSnapshot {
        var result: [ProtectedArea: FolderAccessStatus] = [:]

        for area in ProtectedArea.allCases {
            let primaryPath = area.url(homeDirectory: homeDirectory).path
            if fileExists(primaryPath) {
                result[area] = evaluate(path: primaryPath, directoryReader: directoryReader)
            } else if let fallbackPath = area.fallbackURL(homeDirectory: homeDirectory)?.path,
                      fileExists(fallbackPath) {
                result[area] = evaluate(path: fallbackPath, directoryReader: directoryReader)
            } else {
                result[area] = .notPresent
            }
        }

        return FullDiskAccessSnapshot(statuses: result)
    }

    /// Returns `true` when all present protected areas used by LittleTidy are readable.
    /// Prefer `probe()` when distinguishing full access from macOS 27.3 partial per-folder access.
    public static var isGranted: Bool {
        probe().hasFullAccess
    }

    private static func evaluate(
        path: String,
        directoryReader: (String) throws -> [String]
    ) -> FolderAccessStatus {
        do {
            _ = try directoryReader(path)
            return .allowed
        } catch {
            let nsError = error as NSError
            if (nsError.domain == NSCocoaErrorDomain && nsError.code == 257) ||
                (nsError.domain == NSPOSIXErrorDomain && nsError.code == 1) {
                return .denied
            }
            if nsError.domain == NSCocoaErrorDomain && nsError.code == 260 {
                return .notPresent
            }
            return .unknown
        }
    }

    /// Opens Full Disk Access in System Settings. macOS 27.3 dropped the direct
    /// link, so there it opens the Privacy & Security list that contains it.
    public static var settingsURL: URL {
        if #available(macOS 27.3, *) { return settingsURL(hasDirectLink: false) }
        return settingsURL(hasDirectLink: true)
    }

    static func settingsURL(hasDirectLink: Bool) -> URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?" + (hasDirectLink ? "Privacy_AllFiles" : "Privacy"))!
    }

    /// The step left to the user where the direct link is gone.
    public static var settingsHint: String? {
        if #available(macOS 27.3, *) { return "In System Settings, scroll down and choose Full Disk Access." }
        return nil
    }
}
