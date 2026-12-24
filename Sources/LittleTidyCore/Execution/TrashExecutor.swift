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
    /// Erased, so there is nothing at `trashURL`.
    public let isPermanentlyDeleted: Bool

    public init(sourceURL: URL, trashURL: URL, isPermanentlyDeleted: Bool = false) {
        self.isPermanentlyDeleted = isPermanentlyDeleted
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

    /// Nothing in use is removed: caches, duplicates and large files with an
    /// open file are kept, and so is an open app. An app's data is kept while
    /// the app is still there. Without an open-file snapshot none of the
    /// checked items is removed.
    public func execute(_ plan: TrashPlan, deletionMode: DeletionMode = .moveToTrash) async -> TrashExecutionResult {
        let needsSnapshot = plan.items.contains { $0.category != .unusedApp || Self.isApp($0.sourceURL) }
        let snapshot = needsSnapshot ? await activityChecker.openFileSnapshot() : nil
        var trashed: [TrashedItem] = []
        var failed: [(url: URL, error: Error)] = []
        var skipped: [URL] = []

        for item in plan.items {
            guard fileManager.fileExists(atPath: item.sourceURL.path) else {
                skipped.append(item.sourceURL)
                continue
            }

            if let reason = await blockingReason(for: item, snapshot: snapshot) {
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
                        trashURL: item.sourceURL,
                        isPermanentlyDeleted: true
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

    private func blockingReason(for item: TrashPlanItem, snapshot: OpenFileSnapshot?) async -> String? {
        if item.category == .cache {
            return await cacheBlockingReason(for: item.sourceURL, snapshot: snapshot)
        }
        if Self.isApp(item.sourceURL) {
            guard let snapshot else {
                return "LittleTidy could not check whether this app is open."
            }
            return snapshot.isAppRunning(item.sourceURL) ? "This app or its background helper is open. Quit it and try again." : nil
        }
        if item.category == .duplicate || item.category == .largeFile {
            return Self.openFileBlockingReason(for: item.sourceURL, snapshot: snapshot, noun: "file")
        }
        if let app = item.owningAppURL, fileManager.fileExists(atPath: app.path) {
            return "Kept because \(app.deletingPathExtension().lastPathComponent) was not removed."
        }
        return nil
    }

    private static func isApp(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "app"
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
        return Self.openFileBlockingReason(for: url, snapshot: snapshot, noun: "cache")
    }

    private static func openFileBlockingReason(for url: URL, snapshot: OpenFileSnapshot?, noun: String) -> String? {
        guard let snapshot else {
            return "LittleTidy could not check for open files, so it cannot confirm nothing is using this \(noun)."
        }
        guard snapshot.containsPath(within: url) else { return nil }
        let processes = snapshot.processes(within: url)
        return processes.isEmpty
            ? "An app is using this \(noun). Quit it and try again."
            : "In use by \(DeepCleaningPolicy.formatBlockingProcesses(processes)). Quit it and try again."
    }
}
