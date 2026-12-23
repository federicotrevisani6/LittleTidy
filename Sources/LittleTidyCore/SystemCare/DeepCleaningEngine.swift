import Foundation

public enum DeepCleaningRisk: String, Codable, Sendable, Equatable, Comparable {
    case low
    case medium
    case high
    case blocked

    private var rank: Int {
        switch self {
        case .low: 0
        case .medium: 1
        case .high: 2
        case .blocked: 3
        }
    }

    public static func < (lhs: DeepCleaningRisk, rhs: DeepCleaningRisk) -> Bool {
        lhs.rank < rhs.rank
    }

    public var title: String {
        switch self {
        case .low: "Low risk"
        case .medium: "Review"
        case .high: "High risk"
        case .blocked: "Protected"
        }
    }
}

public struct DeepCleaningAssessment: Sendable, Equatable {
    public let path: String
    public let name: String
    public let risk: DeepCleaningRisk
    public let isHidden: Bool
    public let warnings: [String]
    public let hasOpenFiles: Bool
    public let blockingProcesses: [OpenFileProcess]
    public let alternativeGuidance: String?

    public var canStageForDeletion: Bool {
        risk != .blocked
    }

    public init(
        path: String,
        name: String,
        risk: DeepCleaningRisk,
        isHidden: Bool,
        warnings: [String],
        hasOpenFiles: Bool = false,
        blockingProcesses: [OpenFileProcess] = [],
        alternativeGuidance: String? = nil
    ) {
        self.path = path
        self.name = name
        self.risk = risk
        self.isHidden = isHidden
        self.warnings = warnings
        self.hasOpenFiles = hasOpenFiles || !blockingProcesses.isEmpty
        self.blockingProcesses = blockingProcesses
        self.alternativeGuidance = alternativeGuidance
    }
}

public enum DeepCleaningPolicy {
    private static let blockedSystemPrefixes: [String] = [
        "/System",
        "/usr",
        "/bin",
        "/sbin",
        "/Library/Apple",
        "/private/var/db"
    ]

    public static func isSystemProtectedPath(_ path: String) -> Bool {
        let normalized = canonical(path)
        if normalized == "/" { return true }
        return blockedSystemPrefixes.contains { prefix in
            normalized == prefix || normalized.hasPrefix(prefix + "/")
        }
    }

    public static func isCoreDevicePath(_ path: String) -> Bool {
        URL(fileURLWithPath: path).standardizedFileURL.pathComponents.contains("CoreDevice")
    }

    public static func isCoreSimulatorPath(_ path: String) -> Bool {
        let components = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
        return components.contains("CoreSimulator") || components.contains("XCTestDevices")
    }

    /// Names the protected data inside `path`. Removing a folder removes
    /// everything in it, so a parent is as protected as what it holds.
    public static func protectedContents(of path: String, home: URL) -> String? {
        let candidate = canonical(path)
        let homePath = canonical(home.path)
        if candidate == homePath { return "your home folder" }
        let developer = homePath + "/Library/Developer"
        let locations: [(path: String, name: String)] = [
            (developer + "/CoreSimulator", "Simulator data"),
            (developer + "/XCTestDevices", "XCTest simulators"),
            (developer + "/CoreDevice", "mounted device files"),
            (homePath + "/Library/Caches/Homebrew", "Homebrew downloads"),
            (homePath, "your home folder"),
            ("/Library/Developer/CoreSimulator", "Simulator data"),
            ("/opt/homebrew", "Homebrew")
        ] + blockedSystemPrefixes.map { ($0, "macOS system files") }
        return locations.first { $0.path.hasPrefix(candidate + "/") }?.name
    }

    /// Data Xcode owns as a whole. One project's DerivedData folder is not in
    /// this list: the open-file check is enough for it.
    public static func requiresXcodeQuit(_ path: String, home: URL) -> Bool {
        let candidate = canonical(path)
        let library = canonical(home.path) + "/Library"
        let xcode = library + "/Developer/Xcode"
        if candidate.hasPrefix(xcode + "/DerivedData/") { return false }
        return candidate.hasPrefix(library + "/Caches/com.apple.dt.")
            || [xcode, library + "/Caches/org.swift.swiftpm"].contains {
                candidate == $0 || candidate.hasPrefix($0 + "/") || $0.hasPrefix(candidate + "/")
            }
    }

    public static func isHomebrewManagedPath(_ path: String, home: URL) -> Bool {
        let normalized = canonical(path)
        let managedRoots = [
            "/opt/homebrew",
            "/usr/local/Cellar",
            "/usr/local/Caskroom",
            "/usr/local/Homebrew",
            canonical(home.path) + "/Library/Caches/Homebrew"
        ]
        return managedRoots.contains { root in
            normalized == root || normalized.hasPrefix(root + "/")
        }
    }

    public static func assess(
        entry: StorageFolderEntry,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        openFiles: OpenFileSnapshot? = nil,
        fileManager: FileManager = .default
    ) -> DeepCleaningAssessment {
        let url = URL(fileURLWithPath: entry.path)
        let isSymlink = ((try? fileManager.attributesOfItem(atPath: entry.path))?[.type] as? FileAttributeType) == .typeSymbolicLink
        return assess(
            url: url,
            kind: entry.kind,
            isSymlink: isSymlink,
            home: home,
            openFiles: openFiles
        )
    }

    public static func assess(
        url: URL,
        kind: StorageContentKind,
        isSymlink: Bool,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        openFiles: OpenFileSnapshot? = nil
    ) -> DeepCleaningAssessment {
        let normalizedPath = normalize(url.path)
        let name = url.lastPathComponent
        let isHidden = name.hasPrefix(".")
        let hasOpenFiles = openFiles?.containsPath(within: url) ?? false
        let processes = openFiles?.processes(within: url) ?? []

        // Hard safety invariants that Deep Cleaning Mode can never override.
        if isSystemProtectedPath(normalizedPath) {
            return DeepCleaningAssessment(
                path: normalizedPath,
                name: name,
                risk: .blocked,
                isHidden: isHidden,
                warnings: ["Protected macOS system path. LittleTidy never removes operating system files."],
                hasOpenFiles: hasOpenFiles,
                blockingProcesses: processes
            )
        }

        if isCoreDevicePath(normalizedPath) {
            return DeepCleaningAssessment(
                path: normalizedPath,
                name: name,
                risk: .blocked,
                isHidden: isHidden,
                warnings: ["CoreDevice mount points are protected and cannot be traversed or removed."],
                hasOpenFiles: hasOpenFiles,
                blockingProcesses: processes
            )
        }

        if isCoreSimulatorPath(normalizedPath) {
            return DeepCleaningAssessment(
                path: normalizedPath,
                name: name,
                risk: .blocked,
                isHidden: isHidden,
                warnings: ["Managed by Apple CoreSimulator. Direct file deletion can corrupt Xcode simulators."],
                hasOpenFiles: hasOpenFiles,
                blockingProcesses: processes,
                alternativeGuidance: "Use Developer Storage to reset or delete simulators safely with xcrun simctl."
            )
        }

        if isHomebrewManagedPath(normalizedPath, home: home) {
            return DeepCleaningAssessment(
                path: normalizedPath,
                name: name,
                risk: .blocked,
                isHidden: isHidden,
                warnings: ["Managed by Homebrew. Deleting Cellar or cache files directly can break installed packages."],
                hasOpenFiles: hasOpenFiles,
                blockingProcesses: processes,
                alternativeGuidance: "Use Developer Storage to clean Homebrew safely through brew."
            )
        }

        if let contents = protectedContents(of: normalizedPath, home: home) {
            return DeepCleaningAssessment(
                path: normalizedPath,
                name: name,
                risk: .blocked,
                isHidden: isHidden,
                warnings: ["Contains \(contents), which LittleTidy protects. Open this folder and choose items inside it."],
                hasOpenFiles: hasOpenFiles,
                blockingProcesses: processes
            )
        }

        if isSymlink {
            return DeepCleaningAssessment(
                path: normalizedPath,
                name: name,
                risk: .blocked,
                isHidden: isHidden,
                warnings: ["Symbolic link. LittleTidy does not traverse or delete symlinks in cleanup plans to prevent escaping approved folders."],
                hasOpenFiles: hasOpenFiles,
                blockingProcesses: processes
            )
        }

        var warnings: [String] = []
        var risk: DeepCleaningRisk

        switch kind {
        case .cache:
            risk = .low
            warnings.append("Located inside a known cache folder. Apps usually regenerate it on next launch.")
        case .buildOutput:
            risk = .low
            warnings.append("Build output directory. Close the owning IDE or build tool before removing.")
        case .file:
            risk = .medium
            warnings.append("Individual file. Verify you no longer need it before removing.")
        case .unclassified:
            risk = .medium
            warnings.append("Unclassified item. Ownership and cleanup safety have not been established.")
        case .gitRepository, .gitWorktree:
            risk = .high
            warnings.append("Git repository or worktree. Uncommitted changes or local branches may be lost.")
        case .appData:
            risk = .high
            warnings.append("Inside application or personal data folders (Application Support, Containers, Mail, or Messages). Removing may reset an app or delete saved data.")
        case .protected:
            // Bundles (.app, .photoslibrary, .xcodeproj, etc.) are marked .protected in read-only exploration.
            // In Deep Cleaning they are allowed only with a high-risk warning unless they fail a hard invariant above.
            risk = .high
            warnings.append("Application bundle, package, or library container. Verify no app depends on it before removing.")
        }

        let normalizedHome = normalize(home.path)
        let libraryPreferences = normalizedHome + "/Library/Preferences"
        if normalizedPath == libraryPreferences || normalizedPath.hasPrefix(libraryPreferences + "/") {
            risk = max(risk, .high)
            warnings.append("macOS preferences file. Removing it will reset the owning app's settings.")
        }

        if isHidden {
            warnings.append("Hidden file or folder (dotfile). May store CLI configuration, credentials, or local tool state.")
            if risk == .low {
                risk = .medium
            }
        }

        if hasOpenFiles {
            if !processes.isEmpty {
                let formatted = formatBlockingProcesses(processes)
                warnings.append("Currently held open by \(formatted). Close the process before removing.")
            } else {
                warnings.append("Currently held open by a running process. Close it before removing.")
            }
            risk = max(risk, .high)
        }

        return DeepCleaningAssessment(
            path: normalizedPath,
            name: name,
            risk: risk,
            isHidden: isHidden,
            warnings: warnings,
            hasOpenFiles: hasOpenFiles,
            blockingProcesses: processes
        )
    }

    public static func formatBlockingProcesses(_ processes: [OpenFileProcess]) -> String {
        let labels = processes.prefix(3).map(\.displayLabel)
        if processes.count > 3 {
            return labels.joined(separator: ", ") + " (+\(processes.count - 3) more)"
        }
        return labels.joined(separator: ", ")
    }

    /// Normalized and spelled as the kernel spells it, for comparisons only.
    private static func canonical(_ path: String) -> String {
        KernelPath.canonical(normalize(path))
    }

    private static func normalize(_ path: String) -> String {
        var result = URL(fileURLWithPath: path).standardizedFileURL.path
        while result.count > 1, result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }
}

public enum DeepCleaningItemStatus: String, Sendable, Equatable {
    case removed
    case skipped
    case failed
}

public struct DeepCleaningItemResult: Identifiable, Sendable, Equatable {
    public let rowID: UUID
    public var id: String { path }
    public let path: String
    public let name: String
    public let bytes: Int64
    public let status: DeepCleaningItemStatus
    public let message: String
    public let movedToTrash: Bool
    public let trashPath: String?

    public init(
        path: String,
        name: String,
        bytes: Int64,
        status: DeepCleaningItemStatus,
        message: String,
        movedToTrash: Bool,
        trashPath: String?
    ) {
        self.rowID = StableRowID.uuid(for: path)
        self.path = path
        self.name = name
        self.bytes = bytes
        self.status = status
        self.message = message
        self.movedToTrash = movedToTrash
        self.trashPath = trashPath
    }
}

public struct DeepCleaningExecutionResult: Sendable, Equatable {
    public let items: [DeepCleaningItemResult]
    public let blockedReason: String?

    public var removed: [DeepCleaningItemResult] { items.filter { $0.status == .removed } }
    public var skipped: [DeepCleaningItemResult] { items.filter { $0.status == .skipped } }
    public var failed: [DeepCleaningItemResult] { items.filter { $0.status == .failed } }

    public var reclaimedBytes: Int64 {
        removed.reduce(0) { $0 + $1.bytes }
    }

    public var restorable: [RestorableItem] {
        removed.compactMap { item in
            guard item.movedToTrash, let trashPath = item.trashPath else { return nil }
            return RestorableItem(
                name: item.name,
                originalURL: URL(fileURLWithPath: item.path),
                trashURL: URL(fileURLWithPath: trashPath)
            )
        }
    }

    public init(items: [DeepCleaningItemResult], blockedReason: String? = nil) {
        self.items = items
        self.blockedReason = blockedReason
    }
}

/// Fail-closed executor for file-by-file Deep Cleaning Mode.
///
/// Enforces every hard safety invariant immediately before touching disk:
/// - Approved root boundary with zero symlink traversal or parent symlink swap
/// - Hard blocks on `/System`, `/usr`, `/bin`, `/sbin`, `CoreDevice`, `CoreSimulator`, Homebrew
/// - Mandatory fresh `lsof` open-file snapshot (nil snapshot blocks the batch; open files skip with process + PID)
/// - Folders that contain any of those are blocked too, and data Xcode owns waits until Xcode quits
/// - Trash-first default; permanent delete only when explicitly permitted by Settings opt-in
public actor DeepCleaningExecutor {
    private let allowedRoots: [URL]
    private let home: URL
    private let openFileSnapshotProvider: @Sendable () async -> OpenFileSnapshot?
    private let isXcodeRunning: @Sendable () async -> Bool
    private let fileManager = FileManager.default

    public init(
        allowedRoots: [URL],
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        openFileSnapshotProvider: @escaping @Sendable () async -> OpenFileSnapshot? = {
            await DeveloperToolActivityChecker().openFileSnapshot()
        },
        isXcodeRunning: @escaping @Sendable () async -> Bool = {
            await DeveloperToolActivityChecker().isXcodeRunning()
        }
    ) {
        self.allowedRoots = allowedRoots.map(\.standardizedFileURL)
        self.home = home.standardizedFileURL
        self.openFileSnapshotProvider = openFileSnapshotProvider
        self.isXcodeRunning = isXcodeRunning
    }

    /// For items the user picked one by one, anywhere on disk. The folder that
    /// holds each item is its approved root, so nothing else is reachable.
    public init(
        pickedItems: [URL],
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        openFileSnapshotProvider: @escaping @Sendable () async -> OpenFileSnapshot? = {
            await DeveloperToolActivityChecker().openFileSnapshot()
        },
        isXcodeRunning: @escaping @Sendable () async -> Bool = {
            await DeveloperToolActivityChecker().isXcodeRunning()
        }
    ) {
        self.init(
            // Shortest first, so a picked folder is never mistaken for a root.
            allowedRoots: pickedItems.map { $0.standardizedFileURL.deletingLastPathComponent() }
                .sorted { $0.path.count < $1.path.count },
            home: home,
            openFileSnapshotProvider: openFileSnapshotProvider,
            isXcodeRunning: isXcodeRunning
        )
    }

    public func execute(
        entries: [StorageFolderEntry],
        deletionMode: DeletionMode = .moveToTrash,
        allowPermanentDeletion: Bool = false
    ) async -> DeepCleaningExecutionResult {
        guard !entries.isEmpty else {
            return DeepCleaningExecutionResult(items: [])
        }

        // Permanent deletion is strictly opt-in; silently downgrade is forbidden — fail closed instead.
        if deletionMode == .permanentDelete && !allowPermanentDeletion {
            return DeepCleaningExecutionResult(
                items: entries.map {
                    DeepCleaningItemResult(
                        path: $0.path,
                        name: $0.name,
                        bytes: $0.bytes ?? 0,
                        status: .skipped,
                        message: "Permanent deletion is disabled in Settings.",
                        movedToTrash: false,
                        trashPath: nil
                    )
                },
                blockedReason: "Permanent deletion is disabled in Settings. Enable it in Deletion & Safety or move items to the Trash instead."
            )
        }

        // Fail-closed open-file check: without a snapshot we refuse to delete arbitrary files.
        guard let openFiles = await openFileSnapshotProvider() else {
            return DeepCleaningExecutionResult(
                items: entries.map {
                    DeepCleaningItemResult(
                        path: $0.path,
                        name: $0.name,
                        bytes: $0.bytes ?? 0,
                        status: .skipped,
                        message: "Blocked because LittleTidy could not verify which files are currently open.",
                        movedToTrash: false,
                        trashPath: nil
                    )
                },
                blockedReason: "Could not verify open files (lsof snapshot unavailable). Nothing was removed."
            )
        }

        var results: [DeepCleaningItemResult] = []
        for entry in entries {
            if Task.isCancelled { break }
            let url = URL(fileURLWithPath: entry.path).standardizedFileURL
            let bytes = entry.bytes ?? 0

            guard isWithinApprovedRootsWithoutSymlinks(url) else {
                results.append(DeepCleaningItemResult(
                    path: url.path,
                    name: entry.name,
                    bytes: bytes,
                    status: .skipped,
                    message: "Outside approved root or traverses a symbolic link.",
                    movedToTrash: false,
                    trashPath: nil
                ))
                continue
            }

            guard fileManager.fileExists(atPath: url.path) else {
                results.append(DeepCleaningItemResult(
                    path: url.path,
                    name: entry.name,
                    bytes: bytes,
                    status: .skipped,
                    message: "Item no longer exists.",
                    movedToTrash: false,
                    trashPath: nil
                ))
                continue
            }

            let assessment = DeepCleaningPolicy.assess(
                entry: entry,
                home: home,
                openFiles: openFiles,
                fileManager: fileManager
            )

            if !assessment.canStageForDeletion {
                results.append(DeepCleaningItemResult(
                    path: url.path,
                    name: entry.name,
                    bytes: bytes,
                    status: .skipped,
                    message: assessment.warnings.first ?? "Blocked by safety policy.",
                    movedToTrash: false,
                    trashPath: nil
                ))
                continue
            }

            if assessment.hasOpenFiles {
                let message = assessment.blockingProcesses.isEmpty
                    ? "In use by a running process. Close it and try again."
                    : "In use by \(DeepCleaningPolicy.formatBlockingProcesses(assessment.blockingProcesses)). Quit it and try again."
                results.append(DeepCleaningItemResult(
                    path: url.path,
                    name: entry.name,
                    bytes: bytes,
                    status: .skipped,
                    message: message,
                    movedToTrash: false,
                    trashPath: nil
                ))
                continue
            }

            if DeepCleaningPolicy.requiresXcodeQuit(url.path, home: home), await isXcodeRunning() {
                results.append(DeepCleaningItemResult(
                    path: url.path,
                    name: entry.name,
                    bytes: bytes,
                    status: .skipped,
                    message: "Quit Xcode before removing this item.",
                    movedToTrash: false,
                    trashPath: nil
                ))
                continue
            }

            if deletionMode == .permanentDelete {
                // Refuse up front rather than delete part of the item.
                let obstacles = DeletionPreflight.obstacles(at: url)
                guard obstacles.isEmpty else {
                    results.append(DeepCleaningItemResult(
                        path: url.path,
                        name: entry.name,
                        bytes: bytes,
                        status: .failed,
                        message: "Not deleted: \(obstacles.explanation), which only an administrator can delete.",
                        movedToTrash: false,
                        trashPath: nil
                    ))
                    continue
                }
            }

            do {
                if deletionMode == .permanentDelete {
                    try fileManager.removeItem(at: url)
                    results.append(DeepCleaningItemResult(
                        path: url.path,
                        name: entry.name,
                        bytes: bytes,
                        status: .removed,
                        message: "Permanently deleted.",
                        movedToTrash: false,
                        trashPath: nil
                    ))
                } else {
                    var resultingURL: NSURL?
                    try fileManager.trashItem(at: url, resultingItemURL: &resultingURL)
                    results.append(DeepCleaningItemResult(
                        path: url.path,
                        name: entry.name,
                        bytes: bytes,
                        status: .removed,
                        message: "Moved to Trash.",
                        movedToTrash: true,
                        trashPath: (resultingURL as URL?)?.path
                    ))
                }
            } catch {
                results.append(DeepCleaningItemResult(
                    path: url.path,
                    name: entry.name,
                    bytes: bytes,
                    status: .failed,
                    message: error.localizedDescription,
                    movedToTrash: false,
                    trashPath: nil
                ))
            }
        }

        return DeepCleaningExecutionResult(items: results)
    }

    private func isWithinApprovedRootsWithoutSymlinks(_ candidate: URL) -> Bool {
        guard let root = allowedRoots.first(where: {
            candidate.path == $0.path || candidate.path.hasPrefix($0.path + "/")
        }) else {
            return false
        }
        // Never allow deleting the approved root directory itself from inside the explorer.
        guard candidate.path != root.path else { return false }

        var cursor = root
        let parts = candidate.pathComponents.dropFirst(root.pathComponents.count)
        for component in [""] + Array(parts) {
            if !component.isEmpty {
                cursor.appendPathComponent(component)
            }
            guard let attrs = try? fileManager.attributesOfItem(atPath: cursor.path),
                  (attrs[.type] as? FileAttributeType) != .typeSymbolicLink else {
                return false
            }
        }

        let resolvedCandidate = candidate.resolvingSymlinksInPath().path
        let resolvedRoot = root.resolvingSymlinksInPath().path
        return resolvedCandidate.hasPrefix(resolvedRoot + "/")
    }
}
