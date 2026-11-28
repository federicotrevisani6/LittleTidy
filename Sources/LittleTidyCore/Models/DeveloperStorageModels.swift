import Foundation

public enum DeveloperStorageCategory: String, Codable, CaseIterable, Sendable {
    case simulatorDevices
    case simulatorRuntimes
    case xctestDevices
    case derivedData
    case projectBuildFolders
    case deviceSupport
    case packageCaches
    case aiModelsAndAgents
    case aiCaches
    case aiGeneratedArtifacts
    case archives
    case androidEmulators
    case testArtifacts
    case otherDeveloperData

    public var displayName: String {
        switch self {
        case .simulatorDevices: "Simulator Devices"
        case .simulatorRuntimes: "Simulator Runtimes"
        case .xctestDevices: "XCTest Devices"
        case .derivedData: "Derived Data"
        case .projectBuildFolders: "Project Build Folders"
        case .deviceSupport: "Device Support"
        case .packageCaches: "Package Manager Caches"
        case .aiModelsAndAgents: "AI Models"
        case .aiCaches: "AI Caches & Logs"
        case .aiGeneratedArtifacts: "AI Sessions & Artifacts"
        case .archives: "Archives & Symbols"
        case .androidEmulators: "Android Emulators"
        case .testArtifacts: "Test Results"
        case .otherDeveloperData: "Other Developer Data"
        }
    }
}
public enum StorageRecommendation: String, Codable, CaseIterable, Sendable {
    case recommended
    case review
    case protected
    case unclassified
}

public enum StorageRecoverability: String, Codable, Sendable {
    case trashRestorable
    case recreatable
    case reinstallable
    case irreversible
    case unknown
}

public enum StorageActivityState: String, Codable, Sendable {
    case active
    case recentlyUsed
    case inactive
    case unavailable
    case unknown
}

public enum DeveloperCleanupMechanism: String, Codable, Sendable {
    case trash
    case simctl
    case xcodeManaged
    case homebrewCleanup
    case homebrewAutoremove
    case manual
    case unsupported
}

public enum CleanupConsequence: String, Codable, Sendable {
    case negligible
    case temporarySlowdown
    case redownloadRequired
    case debuggingImpact
    case dataLossRisk
    case unknown
}

public struct DeveloperStorageItem: Identifiable, Codable, Hashable, Sendable {
    public let rowID: UUID
    public let id: String
    public let category: DeveloperStorageCategory
    public let name: String
    public let detail: String
    public let url: URL?
    public let bytes: Int64
    public let createdAt: Date?
    public let modifiedAt: Date?
    public let activity: StorageActivityState
    public let recoverability: StorageRecoverability
    public let cleanupMechanism: DeveloperCleanupMechanism
    public let consequence: CleanupConsequence
    public let recommendation: StorageRecommendation
    public let recommendationReason: String
    public let externalIdentifier: String?
    public let isAvailable: Bool
    /// Allocated bytes can overstate what removal frees right away: APFS clones
    /// share blocks, and a local snapshot (for example Time Machine's) keeps
    /// blocks that existed when it was taken. When measured, this is the APFS
    /// private size, a lower bound on the space freed immediately.
    public let minimumReclaimableBytes: Int64?

    private enum CodingKeys: String, CodingKey {
        case id, category, name, detail, url, bytes, createdAt, modifiedAt
        case activity, recoverability, cleanupMechanism, consequence
        case recommendation, recommendationReason, externalIdentifier
        case isAvailable, minimumReclaimableBytes
    }

    public init(
        id: String,
        category: DeveloperStorageCategory,
        name: String,
        detail: String,
        url: URL?,
        bytes: Int64,
        createdAt: Date? = nil,
        modifiedAt: Date? = nil,
        activity: StorageActivityState,
        recoverability: StorageRecoverability,
        cleanupMechanism: DeveloperCleanupMechanism,
        consequence: CleanupConsequence,
        recommendation: StorageRecommendation,
        recommendationReason: String,
        externalIdentifier: String? = nil,
        isAvailable: Bool = true,
        minimumReclaimableBytes: Int64? = nil
    ) {
        self.rowID = StableRowID.uuid(for: id)
        self.id = id
        self.category = category
        self.name = name
        self.detail = detail
        self.url = url
        self.bytes = bytes
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.activity = activity
        self.recoverability = recoverability
        self.cleanupMechanism = cleanupMechanism
        self.consequence = consequence
        self.recommendation = recommendation
        self.recommendationReason = recommendationReason
        self.externalIdentifier = externalIdentifier
        self.isAvailable = isAvailable
        self.minimumReclaimableBytes = minimumReclaimableBytes.map { min($0, bytes) }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        self.rowID = StableRowID.uuid(for: id)
        self.id = id
        self.category = try container.decode(DeveloperStorageCategory.self, forKey: .category)
        self.name = try container.decode(String.self, forKey: .name)
        self.detail = try container.decode(String.self, forKey: .detail)
        self.url = try container.decodeIfPresent(URL.self, forKey: .url)
        self.bytes = try container.decode(Int64.self, forKey: .bytes)
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt)
        self.modifiedAt = try container.decodeIfPresent(Date.self, forKey: .modifiedAt)
        self.activity = try container.decode(StorageActivityState.self, forKey: .activity)
        self.recoverability = try container.decode(StorageRecoverability.self, forKey: .recoverability)
        self.cleanupMechanism = try container.decode(DeveloperCleanupMechanism.self, forKey: .cleanupMechanism)
        self.consequence = try container.decode(CleanupConsequence.self, forKey: .consequence)
        self.recommendation = try container.decode(StorageRecommendation.self, forKey: .recommendation)
        self.recommendationReason = try container.decode(String.self, forKey: .recommendationReason)
        self.externalIdentifier = try container.decodeIfPresent(String.self, forKey: .externalIdentifier)
        self.isAvailable = try container.decode(Bool.self, forKey: .isAvailable)
        self.minimumReclaimableBytes = try container.decodeIfPresent(Int64.self, forKey: .minimumReclaimableBytes)
    }

    /// The bytes removal is guaranteed to free, falling back to allocated size.
    public var guaranteedReclaimableBytes: Int64 {
        minimumReclaimableBytes ?? bytes
    }

    /// Whether a meaningful part of this item is shared with clones or held
    /// by a local snapshot, so removal frees less right away.
    public var hasSharedStorage: Bool {
        guard let minimumReclaimableBytes else { return false }
        return bytes - minimumReclaimableBytes >= max(1_000_000, bytes / 10)
    }

    /// Space this item gives back once nothing else holds it. Device clones
    /// share blocks with their source device for good, so only their private
    /// size counts. Other items are held at most by a local snapshot, which
    /// macOS releases, so their allocated size counts.
    public var eventuallyReclaimableBytes: Int64 {
        switch category {
        case .simulatorDevices, .xctestDevices:
            return guaranteedReclaimableBytes
        default:
            return bytes
        }
    }

    public func withMinimumReclaimableBytes(_ value: Int64?) -> DeveloperStorageItem {
        DeveloperStorageItem(
            id: id,
            category: category,
            name: name,
            detail: detail,
            url: url,
            bytes: bytes,
            createdAt: createdAt,
            modifiedAt: modifiedAt,
            activity: activity,
            recoverability: recoverability,
            cleanupMechanism: cleanupMechanism,
            consequence: consequence,
            recommendation: recommendation,
            recommendationReason: recommendationReason,
            externalIdentifier: externalIdentifier,
            isAvailable: isAvailable,
            minimumReclaimableBytes: value
        )
    }

    public var isClosedClaudeSession: Bool {
        externalIdentifier?.hasPrefix(ClaudeSessionRegistry.itemIdentifierPrefix) == true
    }

    /// Whether this Simulator device can be wiped with `simctl erase` while
    /// keeping the device itself (same UDID, model, and runtime).
    public var canResetSimulator: Bool {
        category == .simulatorDevices
            && cleanupMechanism == .simctl
            && isAvailable
            && activity != .active
            && externalIdentifier != nil
    }

    private var isXcodeOwnedArtifact: Bool {
        url?.standardizedFileURL.path.contains("/Library/Developer/Xcode/") == true
    }

    /// Items an app may be using at any time, so cleanup always requires a
    /// fresh open-file snapshot showing nothing open inside them.
    public var requiresOpenFileCheck: Bool {
        isClosedClaudeSession
            || category == .aiCaches
            || category == .projectBuildFolders
            || (category == .aiGeneratedArtifacts && !isXcodeOwnedArtifact)
    }

    /// How a running Xcode affects cleanup of this item.
    public var xcodeActivityRule: XcodeActivityRule {
        if cleanupMechanism == .homebrewCleanup
            || cleanupMechanism == .homebrewAutoremove
            || isClosedClaudeSession {
            return .independent
        }
        switch category {
        case .aiCaches, .projectBuildFolders:
            return .independent
        case .aiGeneratedArtifacts:
            return isXcodeOwnedArtifact ? .requiresXcodeQuit : .independent
        case .derivedData, .simulatorDevices, .xctestDevices:
            return .openFileCheck
        default:
            return .requiresXcodeQuit
        }
    }
}

extension SimulatorDeviceRecord {
    /// Anything but Shutdown (Booted, Booting, Creating, Shutting Down) means
    /// the device may be in use.
    public var isShutdown: Bool {
        state.localizedCaseInsensitiveCompare("Shutdown") == .orderedSame
    }
}

extension Collection where Element == SimulatorDeviceRecord {
    /// A test session is active when any clone of the testing set is not shut down.
    public var hasActiveTestSession: Bool {
        contains { !$0.isShutdown }
    }
}

public enum XcodeActivityRule: String, Codable, Sendable {
    /// Not owned by Xcode; cleanup never waits for it.
    case independent
    /// Allowed while Xcode runs only when no process has files open inside it.
    case openFileCheck
    /// Blocked whenever Xcode is running.
    case requiresXcodeQuit
}

public struct DeveloperStorageAccessIssue: Identifiable, Codable, Hashable, Sendable {
    public let rowID: UUID
    public let id: String
    public let path: String
    public let message: String

    private enum CodingKeys: String, CodingKey {
        case id, path, message
    }

    public init(path: String, message: String) {
        self.rowID = StableRowID.uuid(for: path)
        self.id = path
        self.path = path
        self.message = message
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        self.rowID = StableRowID.uuid(for: id)
        self.id = id
        self.path = try container.decode(String.self, forKey: .path)
        self.message = try container.decode(String.self, forKey: .message)
    }
}

public struct DeveloperStorageInventory: Codable, Equatable, Sendable {
    public let scannedAt: Date
    public let items: [DeveloperStorageItem]
    public let accessIssues: [DeveloperStorageAccessIssue]
    public let simulatorToolAvailable: Bool
    /// The most recent Time Machine local snapshot, if any. It explains why
    /// older data frees little space right away.
    public let latestLocalSnapshotAt: Date?

    public init(
        scannedAt: Date = Date(),
        items: [DeveloperStorageItem],
        accessIssues: [DeveloperStorageAccessIssue] = [],
        simulatorToolAvailable: Bool,
        latestLocalSnapshotAt: Date? = nil
    ) {
        self.scannedAt = scannedAt
        self.items = items
        self.accessIssues = accessIssues
        self.simulatorToolAvailable = simulatorToolAvailable
        self.latestLocalSnapshotAt = latestLocalSnapshotAt
    }

    public static let empty = DeveloperStorageInventory(
        scannedAt: .distantPast,
        items: [],
        accessIssues: [],
        simulatorToolAvailable: false
    )

    public func bytes(for recommendation: StorageRecommendation) -> Int64 {
        items.filter { $0.recommendation == recommendation }.reduce(0) { $0 + $1.bytes }
    }

    public func guaranteedReclaimableBytes(for recommendation: StorageRecommendation) -> Int64 {
        items.filter { $0.recommendation == recommendation }.reduce(0) { $0 + $1.guaranteedReclaimableBytes }
    }

    public func eventuallyReclaimableBytes(for recommendation: StorageRecommendation) -> Int64 {
        items.filter { $0.recommendation == recommendation }.reduce(0) { $0 + $1.eventuallyReclaimableBytes }
    }

    public func bytes(for category: DeveloperStorageCategory) -> Int64 {
        items.filter { $0.category == category }.reduce(0) { $0 + $1.bytes }
    }
}
