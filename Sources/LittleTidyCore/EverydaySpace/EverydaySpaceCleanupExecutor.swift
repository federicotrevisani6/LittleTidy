import Foundation

public protocol EverydayActivityChecking: Sendable {
    /// True when Mail runs, or when that cannot be checked.
    func isMailRunning() async -> Bool
    /// Paths open by any process of this user, or nil when the snapshot fails.
    func openFileSnapshot() async -> OpenFileSnapshot?
}

extension DeveloperToolActivityChecker: EverydayActivityChecking {}

/// Moves reviewed everyday-space items to the Trash, one by one, after the
/// same fail-closed checks the developer cleanup uses. Results use the
/// developer result type so the summary and Restore work unchanged.
///
/// Everything here goes to the Trash: the permanent-delete setting does not
/// apply to these personal files.
public actor EverydaySpaceCleanupExecutor {
    private let allowedRoots: [URL]
    private let activity: any EverydayActivityChecking
    private let remover: FileRemover
    private let runningBundleIDs: @Sendable () -> Set<String>

    public init(
        allowedRoots: [URL],
        activity: any EverydayActivityChecking = DeveloperToolActivityChecker(),
        runningBundleIDs: @escaping @Sendable () -> Set<String> = { [] },
        trash: @escaping FileRemover.Trasher = FileRemover.systemTrash
    ) {
        self.allowedRoots = allowedRoots
        self.activity = activity
        self.runningBundleIDs = runningBundleIDs
        remover = FileRemover(trash: trash)
    }

    public func execute(items: [EverydaySpaceItem]) async -> DeveloperStorageCleanupResult {
        var results: [DeveloperStorageCleanupResultItem] = []
        for item in items {
            if Task.isCancelled { break }
            results.append(await run(item))
        }
        return DeveloperStorageCleanupResult(items: results)
    }

    private func run(_ item: EverydaySpaceItem) async -> DeveloperStorageCleanupResultItem {
        func skipped(_ message: String) -> DeveloperStorageCleanupResultItem {
            .init(itemID: item.id, name: item.name, bytes: item.bytes, status: .skipped, message: message)
        }

        guard item.isSelectable else { return skipped("LittleTidy does not remove this item.") }
        guard isInsideAllowedRoot(item.url) else { return skipped("It is outside the folders LittleTidy cleans, so it was left alone.") }
        if let block = OpenFileBlock(for: item.url, in: await activity.openFileSnapshot()) {
            return skipped(block.message("item"))
        }
        if let bundleID = item.bundleID, runningBundleIDs().contains(where: { $0.caseInsensitiveCompare(bundleID) == .orderedSame }) {
            return skipped("The app this data belongs to is running again. Quit it first.")
        }
        if item.kind == .mailDownloads, await activity.isMailRunning() {
            return skipped("Quit Mail before cleaning its attachments. Nothing was removed.")
        }

        do {
            let removal = try remover.remove(item.url, mode: .moveToTrash)
            if let comeback = removal.comeback {
                return .init(itemID: item.id, name: item.name, bytes: item.bytes, status: .failed, message: comeback.message,
                             movedToTrash: true, originalPath: item.url.path, trashPath: comeback.trashURL?.path)
            }
            return .init(
                itemID: item.id, name: item.name, bytes: item.bytes, status: .removed,
                message: "Moved to Trash. Empty the Trash to free this space.",
                movedToTrash: true, allocatedBytes: item.bytes,
                originalPath: item.url.path, trashPath: removal.trashURL?.path
            )
        } catch let refusal as FileRemover.Refusal {
            return skipped(refusal.localizedDescription)
        } catch {
            return .init(itemID: item.id, name: item.name, bytes: item.bytes, status: .failed,
                         message: "Could not move it to the Trash: \(error.localizedDescription)")
        }
    }

    /// The item's parent must resolve inside an allowed root, so a link in the
    /// path cannot lead out of it.
    private func isInsideAllowedRoot(_ url: URL) -> Bool {
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        return allowedRoots.contains { root in
            let resolved = root.resolvingSymlinksInPath().standardizedFileURL.path
            return parent == resolved || parent.hasPrefix(resolved + "/")
        }
    }
}
