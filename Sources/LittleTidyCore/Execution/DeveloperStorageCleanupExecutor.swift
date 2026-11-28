import Foundation

public enum DeveloperStorageCleanupStatus: String, Codable, Sendable {
    case removed
    case skipped
    case failed
}

public struct DeveloperStorageCleanupResultItem: Codable, Equatable, Sendable {
    public let rowID: UUID
    public let itemID: String
    public let name: String
    public let bytes: Int64
    public let status: DeveloperStorageCleanupStatus
    public let message: String
    /// True when the item went to the Trash, where it still occupies space.
    public let movedToTrash: Bool
    /// The item's allocated size, which can exceed `bytes` when part of it is
    /// shared with clones or held by a local snapshot.
    public let allocatedBytes: Int64
    /// Where the item was before it moved to the Trash, and where it is now.
    /// Both are set only for Trash moves; they make Restore possible.
    public let originalPath: String?
    public let trashPath: String?

    private enum CodingKeys: String, CodingKey {
        case itemID, name, bytes, status, message, movedToTrash, allocatedBytes, originalPath, trashPath
    }

    public init(
        itemID: String,
        name: String,
        bytes: Int64,
        status: DeveloperStorageCleanupStatus,
        message: String,
        movedToTrash: Bool = false,
        allocatedBytes: Int64? = nil,
        originalPath: String? = nil,
        trashPath: String? = nil
    ) {
        self.rowID = StableRowID.uuid(for: itemID)
        self.itemID = itemID
        self.name = name
        self.bytes = bytes
        self.status = status
        self.message = message
        self.movedToTrash = movedToTrash
        self.allocatedBytes = allocatedBytes ?? bytes
        self.originalPath = originalPath
        self.trashPath = trashPath
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let itemID = try container.decode(String.self, forKey: .itemID)
        self.rowID = StableRowID.uuid(for: itemID)
        self.itemID = itemID
        self.name = try container.decode(String.self, forKey: .name)
        self.bytes = try container.decode(Int64.self, forKey: .bytes)
        self.status = try container.decode(DeveloperStorageCleanupStatus.self, forKey: .status)
        self.message = try container.decode(String.self, forKey: .message)
        self.movedToTrash = try container.decode(Bool.self, forKey: .movedToTrash)
        self.allocatedBytes = try container.decode(Int64.self, forKey: .allocatedBytes)
        self.originalPath = try container.decodeIfPresent(String.self, forKey: .originalPath)
        self.trashPath = try container.decodeIfPresent(String.self, forKey: .trashPath)
    }
}

public struct DeveloperStorageCleanupResult: Codable, Equatable, Sendable {
    public let items: [DeveloperStorageCleanupResultItem]
    /// Volume free space measured immediately before and after the batch.
    public let freeBytesBefore: Int64?
    public let freeBytesAfter: Int64?

    public init(
        items: [DeveloperStorageCleanupResultItem],
        freeBytesBefore: Int64? = nil,
        freeBytesAfter: Int64? = nil
    ) {
        self.items = items
        self.freeBytesBefore = freeBytesBefore
        self.freeBytesAfter = freeBytesAfter
    }

    /// Space guaranteed to be freed by the removed items (lower bound).
    public var removedBytes: Int64 {
        items.filter { $0.status == .removed }.reduce(0) { $0 + $1.bytes }
    }

    /// Allocated size of everything removed, including space that clones or a
    /// local snapshot still hold.
    public var removedAllocatedBytes: Int64 {
        items.filter { $0.status == .removed }.reduce(0) { $0 + $1.allocatedBytes }
    }

    /// Items that were not removed, with the executor's reason for each.
    public var unresolvedItems: [DeveloperStorageCleanupResultItem] {
        items.filter { $0.status != .removed }
    }

    /// Bytes now in the Trash. They are freed only when the Trash is emptied.
    public var bytesInTrash: Int64 {
        items.filter { $0.status == .removed && $0.movedToTrash }.reduce(0) { $0 + $1.bytes }
    }

    /// The measured change in free space. Other apps write to the same volume,
    /// so this is an observation, not an exact accounting of this cleanup.
    public var measuredFreedBytes: Int64? {
        guard let freeBytesBefore, let freeBytesAfter else { return nil }
        return freeBytesAfter - freeBytesBefore
    }

    /// Removed data whose space did not come back. Trashed items still exist,
    /// so they are excluded: they occupy space until the Trash is emptied.
    public var bytesNotYetFreed: Int64? {
        guard let measuredFreedBytes else { return nil }
        let removed = items
            .filter { $0.status == .removed && !$0.movedToTrash }
            .reduce(Int64(0)) { $0 + $1.allocatedBytes }
        return max(0, removed - max(0, measuredFreedBytes))
    }
}

public actor DeveloperStorageCleanupExecutor {
    private let fileManager: FileManager
    private let commandRunner: any DeveloperToolCommandRunning
    private let activityChecker: any DeveloperToolActivityChecking
    private let homebrewRunner: any DeveloperToolCommandRunning
    private let freeSpace: @Sendable () -> Int64?
    private let sessionRegistry: ClaudeSessionRegistry
    private let deletionPreflight: @Sendable (URL) -> DeletionObstacles
    private let validateHomebrewExecutable: @Sendable (String) -> Bool
    private let measureDirectoryBytes: @Sendable (URL) -> Int64?

    public init(
        fileManager: FileManager = .default,
        commandRunner: any DeveloperToolCommandRunning = DeveloperToolCommandClient(),
        activityChecker: (any DeveloperToolActivityChecking)? = nil,
        homebrewRunner: any DeveloperToolCommandRunning = BoundedCommandRunner(timeout: 900, environment: HomebrewCleanup.environment),
        freeSpace: @escaping @Sendable () -> Int64? = DeveloperStorageCleanupExecutor.homeVolumeFreeBytes,
        sessionRegistry: ClaudeSessionRegistry = ClaudeSessionRegistry(),
        deletionPreflight: @escaping @Sendable (URL) -> DeletionObstacles = { DeletionPreflight.obstacles(at: $0) },
        validateHomebrewExecutable: @escaping @Sendable (String) -> Bool = HomebrewCleanup.isKnownExecutable,
        measureDirectoryBytes: @escaping @Sendable (URL) -> Int64? = DeveloperStorageCleanupExecutor.allocatedBytes(at:)
    ) {
        self.fileManager = fileManager
        self.commandRunner = commandRunner
        self.activityChecker = activityChecker ?? DeveloperToolActivityChecker()
        self.homebrewRunner = homebrewRunner
        self.freeSpace = freeSpace
        self.sessionRegistry = sessionRegistry
        self.deletionPreflight = deletionPreflight
        self.validateHomebrewExecutable = validateHomebrewExecutable
        self.measureDirectoryBytes = measureDirectoryBytes
    }

    @Sendable public static func allocatedBytes(at url: URL) -> Int64? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return nil }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey],
            options: []
        ) else {
            return nil
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }

    @Sendable public static func homeVolumeFreeBytes() -> Int64? {
        let values = try? FileManager.default.homeDirectoryForCurrentUser
            .resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    public func execute(items: [DeveloperStorageItem], deletionMode: DeletionMode = .moveToTrash) async -> DeveloperStorageCleanupResult {
        var results: [DeveloperStorageCleanupResultItem] = []
        let freeBytesBefore = freeSpace()

        for item in items {
            if Task.isCancelled { break }
            // Rechecked before every item: Xcode can open, or a project can
            // start building, while an earlier item is being removed.
            if let blockingReason = await activityBlockingReason(for: item) {
                results.append(result(item, status: .skipped, message: blockingReason))
                continue
            }
            if let blockingReason = await xcodeBlockingReason(for: item) {
                results.append(result(item, status: .skipped, message: blockingReason))
                continue
            }
            switch item.cleanupMechanism {
            case .trash:
                results.append(moveToTrash(item, deletionMode: deletionMode))
            case .simctl:
                results.append(await deleteSimulatorDevice(item))
            case .xcodeManaged:
                results.append(await deleteSimulatorRuntime(item))
            case .homebrewCleanup:
                results.append(await runHomebrewCleanup(item))
            case .homebrewAutoremove:
                results.append(await runHomebrewAutoremove(item))
            case .manual, .unsupported:
                results.append(result(
                    item,
                    status: .skipped,
                    message: "No verified automatic cleanup mechanism is available."
                ))
            }
        }

        return DeveloperStorageCleanupResult(
            items: results,
            freeBytesBefore: freeBytesBefore,
            freeBytesAfter: freeSpace()
        )
    }

    /// Erases content and settings inside each selected shutdown Simulator
    /// device using `xcrun simctl erase`, keeping the device itself (UDID,
    /// model, and runtime). Revalidates Xcode open-file state and live simctl
    /// state before every device.
    public func resetSimulatorDevices(items: [DeveloperStorageItem]) async -> DeveloperStorageCleanupResult {
        var results: [DeveloperStorageCleanupResultItem] = []
        let freeBytesBefore = freeSpace()

        for item in items {
            if Task.isCancelled { break }
            if let blockingReason = await xcodeBlockingReason(for: item) {
                results.append(result(item, status: .skipped, message: blockingReason))
                continue
            }
            results.append(await eraseSimulatorDevice(item))
        }

        return DeveloperStorageCleanupResult(
            items: results,
            freeBytesBefore: freeBytesBefore,
            freeBytesAfter: freeSpace()
        )
    }

    /// Fail-closed guard for items an app or agent may be using. A Claude
    /// session that became live again, or any open file inside the item,
    /// blocks it; so does a registry or snapshot that cannot be read.
    private func activityBlockingReason(for item: DeveloperStorageItem) async -> String? {
        guard item.requiresOpenFileCheck else { return nil }
        if item.isClosedClaudeSession {
            let sessionID = String(item.externalIdentifier?.dropFirst(ClaudeSessionRegistry.itemIdentifierPrefix.count) ?? "")
            guard let live = sessionRegistry.liveSessionIDs() else {
                return "LittleTidy could not read the Claude session list, so it cannot confirm this session is closed. No data was removed."
            }
            if live.contains(sessionID) {
                return "This Claude session is running again. No data was removed."
            }
        }
        guard let snapshot = await activityChecker.openFileSnapshot() else {
            return "LittleTidy could not check for open files, so it cannot confirm nothing is using this item. No data was removed."
        }
        if let url = item.url, snapshot.containsPath(within: url) {
            if let processSummary = formatBlockingProcesses(snapshot.processes(within: url)) {
                return "Files inside this item are open in \(processSummary). Quit it and try again. No data was removed."
            }
            return "An app or agent has files open inside this item. Quit it and try again. No data was removed."
        }
        return nil
    }

    /// Fail-closed Xcode guard. Items Xcode owns are blocked while it runs,
    /// except per-project build data and Simulator devices that no process
    /// has open. If the open-file snapshot fails, the item stays blocked.
    private func xcodeBlockingReason(for item: DeveloperStorageItem) async -> String? {
        switch item.xcodeActivityRule {
        case .independent:
            return nil
        case .requiresXcodeQuit:
            guard await activityChecker.isXcodeRunning() else { return nil }
            return "Quit Xcode before cleaning this item. No data was removed for this item."
        case .openFileCheck:
            guard await activityChecker.isXcodeRunning() else { return nil }
            guard let snapshot = await activityChecker.openFileSnapshot() else {
                return "Xcode is open and LittleTidy could not verify that this item is unused. Quit Xcode to clean it. No data was removed for this item."
            }
            if let url = item.url, snapshot.containsPath(within: url) {
                if let processSummary = formatBlockingProcesses(snapshot.processes(within: url)) {
                    return "In use by \(processSummary). Close the project or quit it to clean this item. No data was removed for this item."
                }
                return "In use by Xcode, a build, or a running Simulator. Close the project or quit Xcode to clean it. No data was removed for this item."
            }
            return nil
        }
    }

    private func formatBlockingProcesses(_ processes: [OpenFileProcess]) -> String? {
        guard !processes.isEmpty else { return nil }
        let shown = processes.prefix(3).map(\.displayLabel).joined(separator: ", ")
        let extra = processes.count - 3
        return extra > 0 ? "\(shown), and \(extra) more" : shown
    }

    private func moveToTrash(_ item: DeveloperStorageItem, deletionMode: DeletionMode = .moveToTrash) -> DeveloperStorageCleanupResultItem {
        guard item.cleanupMechanism == .trash,
              item.activity != .active,
              item.recommendation != .unclassified else {
            return result(item, status: .skipped, message: "This item is active or has no verified cleanup path.")
        }
        guard let url = item.url else {
            return result(item, status: .failed, message: "The item has no filesystem location.")
        }
        // attributesOfItem does not follow links, unlike fileExists.
        if (try? fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink {
            return result(item, status: .skipped, message: "The item is a symbolic link. LittleTidy never removes links.")
        }
        guard fileManager.fileExists(atPath: url.path) else {
            return result(item, status: .skipped, message: "The item no longer exists.")
        }

        // A permanent delete stops halfway on files of another user or locked
        // files. Moving the folder to the Trash renames only the top folder,
        // so it still works; Finder asks for a password when emptying it.
        var fellBackToTrash: DeletionObstacles?
        if deletionMode == .permanentDelete {
            let obstacles = deletionPreflight(url)
            if !obstacles.isEmpty { fellBackToTrash = obstacles }
        }
        var trashedTo: URL?
        do {
            if deletionMode == .permanentDelete, fellBackToTrash == nil {
                try fileManager.removeItem(at: url)
            } else {
                var resultingURL: NSURL?
                try fileManager.trashItem(at: url, resultingItemURL: &resultingURL)
                trashedTo = resultingURL as URL?
            }
        } catch {
            return result(item, status: .failed, message: remainingDataMessage(for: url, error: error))
        }
        guard !fileManager.fileExists(atPath: url.path) else {
            return result(item, status: .failed, message: "The item is still present after cleanup. Another process may have recreated it.")
        }
        if let obstacles = fellBackToTrash {
            return result(
                item,
                status: .removed,
                message: "Moved to Trash instead of deleting permanently: \(obstacles.explanation), which only an administrator can delete. Finder asks for your password when you empty the Trash.",
                movedToTrash: true,
                originalPath: url.path,
                trashPath: trashedTo?.path
            )
        }
        return deletionMode == .permanentDelete
            ? result(item, status: .removed, message: "Permanently deleted.")
            : result(item, status: .removed, message: "Moved to Trash. Empty the Trash to free this space.", movedToTrash: true, originalPath: url.path, trashPath: trashedTo?.path)
    }

    /// A failed permanent delete can leave part of a tree behind, for example
    /// when a running build writes into it. Report what remains.
    private func remainingDataMessage(for url: URL, error: Error) -> String {
        guard fileManager.fileExists(atPath: url.path) else { return error.localizedDescription }
        return "\(error.localizedDescription) Part of the item may remain at \(url.path)."
    }

    /// XCTest clones live in simctl's dedicated "testing" device set.
    private func simctlPrefix(for item: DeveloperStorageItem) -> [String] {
        item.category == .xctestDevices ? ["simctl", "--set", "testing"] : ["simctl"]
    }

    private func deleteSimulatorDevice(_ item: DeveloperStorageItem) async -> DeveloperStorageCleanupResultItem {
        guard item.category == .simulatorDevices || item.category == .xctestDevices,
              item.cleanupMechanism == .simctl,
              item.activity != .active,
              (item.recommendation == .recommended || item.recommendation == .review),
              let udid = item.externalIdentifier else {
            return result(item, status: .skipped, message: "Only explicitly selected, inactive simulator devices can be removed.")
        }
        if item.category == .xctestDevices, await activityChecker.isXcodebuildRunning() {
            return result(item, status: .skipped, message: "xcodebuild is running and may be using this test clone. Try again after the run finishes.")
        }

        let prefix = simctlPrefix(for: item)
        do {
            let current = try await commandRunner.run(
                executable: URL(fileURLWithPath: "/usr/bin/xcrun"),
                arguments: prefix + ["list", "devices", "--json"]
            )
            let inventory = try SimulatorInventoryParser().parse(current.standardOutput)
            guard let currentDevice = inventory.devices.first(where: { $0.udid == udid }) else {
                return result(item, status: .skipped, message: "The simulator device no longer exists.")
            }
            guard currentDevice.state.localizedCaseInsensitiveCompare("Booted") != .orderedSame else {
                return result(item, status: .skipped, message: "The simulator state changed and is no longer safe to remove.")
            }
            // Xcode can boot any clone of the testing set during a run, so a
            // shutdown clone is only removable when the whole set is idle.
            if item.category == .xctestDevices, inventory.devices.hasActiveTestSession {
                return result(item, status: .skipped, message: "An Xcode test session is using clones from this set. Try again after the run finishes.")
            }

            _ = try await commandRunner.run(
                executable: URL(fileURLWithPath: "/usr/bin/xcrun"),
                arguments: prefix + ["delete", udid]
            )
            if let url = item.url, fileManager.fileExists(atPath: url.path) {
                return result(item, status: .failed, message: "simctl reported success, but the device folder is still present.")
            }
            return result(item, status: .removed, message: "Removed with simctl. This operation is not undoable.")
        } catch {
            return result(item, status: .failed, message: error.localizedDescription)
        }
    }

    private func deleteSimulatorRuntime(_ item: DeveloperStorageItem) async -> DeveloperStorageCleanupResultItem {
        guard item.category == .simulatorRuntimes,
              item.recommendation == .review,
              let identifier = item.externalIdentifier else {
            return result(item, status: .skipped, message: "Only explicitly reviewed Simulator runtimes can be removed.")
        }

        do {
            let runtimeResult = try await commandRunner.run(
                executable: URL(fileURLWithPath: "/usr/bin/xcrun"),
                arguments: ["simctl", "runtime", "list", "--json"]
            )
            let diskImages = try SimulatorInventoryParser().parseRuntimeDiskImages(runtimeResult.standardOutput)
            guard let diskImage = diskImages.first(where: { $0.identifier == identifier }), diskImage.isDeletable else {
                return result(item, status: .skipped, message: "The runtime is no longer present or is not deletable.")
            }

            let devicesResult = try await commandRunner.run(
                executable: URL(fileURLWithPath: "/usr/bin/xcrun"),
                arguments: ["simctl", "list", "devices", "--json"]
            )
            let devices = try SimulatorInventoryParser().parse(devicesResult.standardOutput).devices
            let dependentDevices = devices.filter { $0.runtimeIdentifier == diskImage.runtimeIdentifier }
            guard !dependentDevices.contains(where: { $0.state.localizedCaseInsensitiveCompare("Booted") == .orderedSame }) else {
                return result(item, status: .skipped, message: "A simulator using this runtime is currently booted.")
            }

            _ = try await commandRunner.run(
                executable: URL(fileURLWithPath: "/usr/bin/xcrun"),
                arguments: ["simctl", "runtime", "delete", identifier]
            )
            let suffix = dependentDevices.isEmpty
                ? ""
                : " \(dependentDevices.count) shutdown simulator devices will become unavailable until the runtime is reinstalled."
            return result(item, status: .removed, message: "Removed with simctl. Reinstallation requires a download.\(suffix)")
        } catch {
            return result(item, status: .failed, message: error.localizedDescription)
        }
    }

    private func eraseSimulatorDevice(_ item: DeveloperStorageItem) async -> DeveloperStorageCleanupResultItem {
        guard item.canResetSimulator, let udid = item.externalIdentifier else {
            return result(item, status: .skipped, message: "Only available, shut-down Simulator devices can be reset.")
        }

        do {
            let current = try await commandRunner.run(
                executable: URL(fileURLWithPath: "/usr/bin/xcrun"),
                arguments: ["simctl", "list", "devices", "--json"]
            )
            let inventory = try SimulatorInventoryParser().parse(current.standardOutput)
            guard let currentDevice = inventory.devices.first(where: { $0.udid == udid }) else {
                return result(item, status: .skipped, message: "The simulator device no longer exists.")
            }
            guard currentDevice.isAvailable else {
                return result(item, status: .skipped, message: "The simulator device is unavailable. Delete it instead of resetting.")
            }
            guard currentDevice.isShutdown else {
                return result(item, status: .skipped, message: "The simulator state changed and is no longer safe to reset.")
            }

            let bytesBefore = item.url.flatMap(measureDirectoryBytes) ?? item.bytes
            _ = try await commandRunner.run(
                executable: URL(fileURLWithPath: "/usr/bin/xcrun"),
                arguments: ["simctl", "erase", udid]
            )
            let bytesAfter = item.url.flatMap(measureDirectoryBytes)
            let reclaimed = bytesAfter.map { max(0, bytesBefore - $0) } ?? 0
            let remainingDetail: String
            if let bytesAfter {
                let formatted = ByteCountFormatter.string(fromByteCount: bytesAfter, countStyle: .file)
                remainingDetail = " Device kept (now \(formatted))."
            } else {
                remainingDetail = " Device kept."
            }
            return DeveloperStorageCleanupResultItem(
                itemID: item.id,
                name: item.name,
                bytes: reclaimed,
                status: .removed,
                message: "Reset with simctl erase.\(remainingDetail) This operation cannot be undone.",
                allocatedBytes: reclaimed
            )
        } catch {
            return result(item, status: .failed, message: error.localizedDescription)
        }
    }

    private func runHomebrewCleanup(_ item: DeveloperStorageItem) async -> DeveloperStorageCleanupResultItem {
        guard item.cleanupMechanism == .homebrewCleanup,
              let path = item.externalIdentifier,
              validateHomebrewExecutable(path),
              fileManager.isExecutableFile(atPath: path) else {
            return result(item, status: .skipped, message: "Only a standard Homebrew installation can be cleaned.")
        }
        do {
            let output = try await homebrewRunner.run(
                executable: URL(fileURLWithPath: path),
                arguments: HomebrewCleanup.cleanupArguments
            )
            // Homebrew reports what it actually removed, which can differ
            // from the scan estimate if packages changed in between.
            let freed = HomebrewCleanup.parseReclaimedBytes(output.standardOutput) ?? 0
            return DeveloperStorageCleanupResultItem(
                itemID: item.id,
                name: item.name,
                bytes: freed,
                status: .removed,
                message: "Removed with brew cleanup. Reinstall any version with brew if you need it."
            )
        } catch {
            return result(item, status: .failed, message: error.localizedDescription)
        }
    }

    private func runHomebrewAutoremove(_ item: DeveloperStorageItem) async -> DeveloperStorageCleanupResultItem {
        guard item.cleanupMechanism == .homebrewAutoremove,
              let path = item.externalIdentifier,
              validateHomebrewExecutable(path),
              fileManager.isExecutableFile(atPath: path) else {
            return result(item, status: .skipped, message: "Only a standard Homebrew installation can run brew autoremove.")
        }
        do {
            _ = try await homebrewRunner.run(
                executable: URL(fileURLWithPath: path),
                arguments: HomebrewCleanup.autoremoveArguments
            )
            return result(
                item,
                status: .removed,
                message: "Removed unused dependencies with brew autoremove. Reinstall any formula with brew if you need it."
            )
        } catch {
            return result(item, status: .failed, message: error.localizedDescription)
        }
    }

    private func result(
        _ item: DeveloperStorageItem,
        status: DeveloperStorageCleanupStatus,
        message: String,
        movedToTrash: Bool = false,
        originalPath: String? = nil,
        trashPath: String? = nil
    ) -> DeveloperStorageCleanupResultItem {
        DeveloperStorageCleanupResultItem(
            itemID: item.id,
            name: item.name,
            bytes: status == .removed ? item.guaranteedReclaimableBytes : item.bytes,
            status: status,
            message: message,
            movedToTrash: movedToTrash,
            allocatedBytes: item.bytes,
            originalPath: originalPath,
            trashPath: trashPath
        )
    }
}
