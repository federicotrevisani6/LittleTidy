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

public final class TrashExecutor: Sendable {
    private let remover: FileRemover
    private let activityChecker: any DeveloperToolActivityChecking
    private let home: URL

    public init(
        remover: FileRemover = FileRemover(),
        activityChecker: any DeveloperToolActivityChecking = DeveloperToolActivityChecker(),
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.remover = remover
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
            guard FileManager.default.fileExists(atPath: item.sourceURL.path) else {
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
                let removal = try remover.remove(item.sourceURL, mode: deletionMode)
                trashed.append(TrashedItem(
                    sourceURL: item.sourceURL,
                    trashURL: removal.trashURL ?? item.sourceURL,
                    isPermanentlyDeleted: removal.isPermanent
                ))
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
            return OpenFileBlock(for: item.sourceURL, in: snapshot)?.message("file")
        }
        if let app = item.owningAppURL, FileManager.default.fileExists(atPath: app.path) {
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
        return OpenFileBlock(for: url, in: snapshot)?.message("cache")
    }
}
