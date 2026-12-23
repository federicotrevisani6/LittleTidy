import Foundation

public struct TrashExecutionResult: Sendable {
    public let trashed: [TrashedItem]
    public let failed: [(url: URL, error: Error)]
    public let skipped: [URL]

    public init(trashed: [TrashedItem], failed: [(url: URL, error: Error)], skipped: [URL]) {
        self.trashed = trashed
        self.failed = failed
        self.skipped = skipped
    }
}

public struct TrashedItem: Sendable, Equatable {
    public let sourceURL: URL
    public let trashURL: URL

    public init(sourceURL: URL, trashURL: URL) {
        self.sourceURL = sourceURL
        self.trashURL = trashURL
    }
}

public final class TrashExecutor: @unchecked Sendable {
    private let fileManager: FileManager
    private let activityChecker: any DeveloperToolActivityChecking
    private let home: URL

    public init(
        fileManager: FileManager = .default,
        activityChecker: any DeveloperToolActivityChecking = DeveloperToolActivityChecker(),
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.fileManager = fileManager
        self.activityChecker = activityChecker
        self.home = home
    }

    /// Caches belong to apps and tools that may be running, so each one passes
    /// `cacheBlockingReason` first. Without an open-file snapshot no cache is removed.
    public func execute(_ plan: TrashPlan, deletionMode: DeletionMode = .moveToTrash) async -> TrashExecutionResult {
        let hasCaches = plan.items.contains { $0.category == .cache }
        let snapshot = hasCaches ? await activityChecker.openFileSnapshot() : nil
        var trashed: [TrashedItem] = []
        var failed: [(url: URL, error: Error)] = []
        var skipped: [URL] = []

        for item in plan.items {
            guard fileManager.fileExists(atPath: item.sourceURL.path) else {
                skipped.append(item.sourceURL)
                continue
            }

            if item.category == .cache, let reason = await cacheBlockingReason(for: item.sourceURL, snapshot: snapshot) {
                failed.append((item.sourceURL, CocoaError(.fileWriteNoPermission, userInfo: [
                    NSLocalizedDescriptionKey: reason
                ])))
                continue
            }

            do {
                // Files of another user or locked files would stop a permanent
                // delete halfway; such items go to the Trash instead, which
                // the reported Trash URL makes visible.
                if deletionMode == .permanentDelete,
                   DeletionPreflight.obstacles(at: item.sourceURL).isEmpty {
                    try fileManager.removeItem(at: item.sourceURL)
                    trashed.append(TrashedItem(
                        sourceURL: item.sourceURL,
                        trashURL: item.sourceURL
                    ))
                } else {
                    var resultingURL: NSURL?
                    try fileManager.trashItem(at: item.sourceURL, resultingItemURL: &resultingURL)
                    trashed.append(TrashedItem(
                        sourceURL: item.sourceURL,
                        trashURL: (resultingURL as URL?) ?? item.sourceURL
                    ))
                }
            } catch {
                failed.append((item.sourceURL, error))
            }
        }

        return TrashExecutionResult(trashed: trashed, failed: failed, skipped: skipped)
    }

    private func cacheBlockingReason(for url: URL, snapshot: OpenFileSnapshot?) async -> String? {
        let path = url.path
        if DeepCleaningPolicy.isHomebrewManagedPath(path, home: home) {
            return "Homebrew manages this cache. Clean it from Developer Storage, which uses brew cleanup."
        }
        if DeepCleaningPolicy.isCoreDevicePath(path) || DeepCleaningPolicy.protectedContents(of: path, home: home) != nil {
            return "This folder contains data LittleTidy protects."
        }
        if DeepCleaningPolicy.requiresXcodeQuit(path, home: home), await activityChecker.isXcodeRunning() {
            return "Quit Xcode before cleaning this item."
        }
        guard let snapshot else {
            return "LittleTidy could not check for open files, so it cannot confirm nothing is using this cache."
        }
        guard snapshot.containsPath(within: url) else { return nil }
        let processes = snapshot.processes(within: url)
        return processes.isEmpty
            ? "An app has files open inside this cache. Quit it and try again."
            : "In use by \(DeepCleaningPolicy.formatBlockingProcesses(processes)). Quit it and try again."
    }
}
