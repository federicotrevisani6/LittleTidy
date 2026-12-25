import Darwin
import Foundation
import Testing
@testable import LittleTidyCore

@Suite("One removal step")
struct FileRemoverTests {
    private func makeFolder(lockedFile: Bool = false) throws -> (folder: URL, file: URL) {
        let folder = try TemporaryDirectory().url.appendingPathComponent("Item", isDirectory: true)
        let file = folder.appendingPathComponent("data.bin")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)
        if lockedFile { #expect(chflags(file.path, UInt32(UF_IMMUTABLE)) == 0) }
        return (folder, file)
    }

    @Test("a permanent delete removes the item, and a Trash move says where it went")
    func removes() throws {
        let deleted = try makeFolder().folder
        #expect(try FileRemover().remove(deleted, mode: .permanentDelete) == .init(trashURL: nil, isPermanent: true, reappeared: false))
        #expect(!FileManager.default.fileExists(atPath: deleted.path))

        let trashed = try makeFolder().folder
        let destination = trashed.deletingLastPathComponent().appendingPathComponent("FakeTrash")
        let remover = FileRemover(trash: { try FileManager.default.moveItem(at: $0, to: destination); return destination })
        #expect(try remover.remove(trashed, mode: .moveToTrash) == .init(trashURL: destination, isPermanent: false, reappeared: false))
    }

    @Test("missing items and links are refused, even a link whose target is gone", arguments: [DeletionMode.moveToTrash, .permanentDelete])
    func refusesLinks(mode: DeletionMode) throws {
        let (folder, file) = try makeFolder()
        let link = folder.appendingPathComponent("link")
        let dangling = folder.appendingPathComponent("dangling")
        let missing = folder.appendingPathComponent("missing")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: missing)

        #expect(throws: FileRemover.Refusal.symbolicLink) { try FileRemover().remove(link, mode: mode) }
        #expect(throws: FileRemover.Refusal.symbolicLink) { try FileRemover().remove(dangling, mode: mode) }
        #expect(throws: FileRemover.Refusal.missing) { try FileRemover().remove(missing, mode: mode) }
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("an item its app writes again is reported")
    func reappears() throws {
        let (folder, _) = try makeFolder()
        let removal = try FileRemover(trash: { _ in nil }).remove(folder, mode: .moveToTrash)
        #expect(removal.reappeared)
    }

    /// The three executors that can delete permanently give the same answer.
    @Test("a folder with a locked file is kept whole by every executor")
    func lockedFileIsRefusedEverywhere() async throws {
        let (folder, file) = try makeFolder(lockedFile: true)
        defer { chflags(file.path, 0) }
        let idle = OpenFileSnapshot(paths: ["/idle"])

        let general = await TrashExecutor(activityChecker: IdleActivity()).execute(
            TrashPlan(items: [TrashPlanItem(sourceURL: folder, bytes: 1, category: .cache, reason: "test")]),
            deletionMode: .permanentDelete
        )
        #expect(general.trashed.isEmpty)
        #expect(general.failed.first?.error.localizedDescription.contains("1 file is locked") == true)

        let deep = await DeepCleaningExecutor(
            pickedItems: [folder], openFileSnapshotProvider: { idle }, isXcodeRunning: { false }
        ).execute(
            entries: [StorageFolderEntry(path: folder.path, kind: .unclassified, canExplore: false)],
            deletionMode: .permanentDelete, allowPermanentDeletion: true
        )
        #expect(deep.removed.isEmpty)
        #expect(deep.items.first?.message.contains("1 file is locked") == true)

        // DeveloperStorageCleanupExecutor: "permanent delete is refused" in the reclaim tests.
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    // MARK: During a long run

    private func files(_ count: Int) throws -> [URL] {
        let folder = try TemporaryDirectory().url
        return try (0..<count).map {
            let file = folder.appendingPathComponent("file-\($0)")
            try Data("x".utf8).write(to: file)
            return file
        }
    }

    private func plan(_ urls: [URL], _ category: CleanupCategory) -> TrashPlan {
        TrashPlan(items: urls.map { TrashPlanItem(sourceURL: $0, bytes: 1, category: category, reason: "test") })
    }

    private func entries(_ urls: [URL]) -> [StorageFolderEntry] {
        urls.map { StorageFolderEntry(path: $0.path, kind: .file, canExplore: false, bytes: 1) }
    }

    @Test("a duplicate opened after the run started is kept once the list is too old")
    func duplicateOpenedLater() async throws {
        let urls = try files(2)
        let activity = ScriptedOpenFiles([OpenFileSnapshot(paths: ["/idle"]), OpenFileSnapshot(paths: [urls[1].path])])
        let result = await TrashExecutor(activityChecker: activity, maxSnapshotAge: .zero)
            .execute(plan(urls, .duplicate), deletionMode: .permanentDelete)
        #expect(result.trashed.map(\.sourceURL) == [urls[0]])
        #expect(FileManager.default.fileExists(atPath: urls[1].path))
    }

    @Test("a recent list is shared by duplicates, and read again for each large file", arguments: [
        (CleanupCategory.duplicate, 1), (.largeFile, 3)
    ])
    func readings(category: CleanupCategory, expected: Int) async throws {
        let activity = ScriptedOpenFiles([OpenFileSnapshot(paths: ["/idle"])])
        let result = await TrashExecutor(activityChecker: activity, maxSnapshotAge: .seconds(3_600))
            .execute(plan(try files(3), category), deletionMode: .permanentDelete)
        #expect(result.trashed.count == 3)
        #expect(await activity.readings == expected)
    }

    @Test("when a later reading fails, the rest of the run is kept")
    func laterReadingFails() async throws {
        let urls = try files(3)
        let activity = ScriptedOpenFiles([OpenFileSnapshot(paths: ["/idle"]), nil, OpenFileSnapshot(paths: ["/idle"])])
        let result = await TrashExecutor(activityChecker: activity, maxSnapshotAge: .zero)
            .execute(plan(urls, .largeFile), deletionMode: .permanentDelete)
        #expect(result.trashed.map(\.sourceURL) == [urls[0]])
        #expect(result.failed.map(\.url) == [urls[1], urls[2]])
    }

    @Test("Deep Cleaning notices a file opened later, and a later reading that fails")
    func deepCleaningReadsAgain() async throws {
        for opened in [true, false] {
            let urls = try files(2)
            let idle = OpenFileSnapshot(paths: ["/idle"])
            // The first reading decides if the run may start, the second covers the first item.
            let activity = ScriptedOpenFiles([idle, idle, opened ? OpenFileSnapshot(paths: [urls[1].path]) : nil])
            let result = await DeepCleaningExecutor(
                pickedItems: urls, openFileSnapshotProvider: { await activity.openFileSnapshot() },
                isXcodeRunning: { false }
            ).execute(entries: entries(urls), deletionMode: .permanentDelete, allowPermanentDeletion: true)
            #expect(result.removed.map(\.path) == [urls[0].path])
            #expect(result.skipped.map(\.path) == [urls[1].path])
            #expect(FileManager.default.fileExists(atPath: urls[1].path))
        }
    }

    @Test("an item that comes back is not counted as removed")
    func reappearedIsNotRemoved() async throws {
        let url = try files(1)[0]
        let recreate: FileRemover.Trasher = { url in
            try FileManager.default.removeItem(at: url)
            try Data("new".utf8).write(to: url)
            return URL(fileURLWithPath: "/fake-trash/item")
        }
        let recreating = FileRemover(trash: recreate)
        let general = await TrashExecutor(remover: recreating, activityChecker: IdleActivity()).execute(plan([url], .cache))
        #expect(general.trashed.isEmpty)
        let message = "Moved to Trash, but an app created it again right away."
        let trashURL = URL(fileURLWithPath: "/fake-trash/item")
        #expect(general.failed.first?.error as? FileRemover.Comeback == .init(trashURL: trashURL, isPermanent: false))
        #expect(general.failed.first?.error.localizedDescription == message)

        let deep = await DeepCleaningExecutor(
            pickedItems: [url], openFileSnapshotProvider: { OpenFileSnapshot(paths: ["/idle"]) },
            isXcodeRunning: { false }, remover: recreating
        ).execute(entries: entries([url]))
        #expect(deep.reclaimedBytes == 0)
        #expect(deep.failed.first?.reportLine == "file-0: \(message)")

        // The two Smart Care executors also say where the old copy is.
        let root = url.deletingLastPathComponent()
        let decision = DeveloperStoragePolicy().decision(for: .derivedData)
        let developer = await DeveloperStorageCleanupExecutor(activityChecker: IdleActivity(), remover: recreating).execute(items: [
            DeveloperStorageItem(
                id: "item", category: .derivedData, name: "file-0", detail: "", url: url, bytes: 1, activity: decision.activity,
                recoverability: decision.recoverability, cleanupMechanism: decision.mechanism, consequence: decision.consequence,
                recommendation: decision.recommendation, recommendationReason: decision.reason
            )
        ])
        let everyday = await EverydaySpaceCleanupExecutor(allowedRoots: [root], activity: IdleActivity(), trash: recreate).execute(items: [
            EverydaySpaceItem(kind: .installers, name: "file-0", detail: "", url: url, bytes: 1, tier: .review, reason: "", consequence: "")
        ])
        for result in [developer, everyday] {
            #expect(result.items.map(\.status) == [.failed])
            #expect(result.items.first?.message == message)
            #expect(result.trashPaths == [trashURL.path])
            #expect(result.removedBytes == 0)
            #expect(result.bytesInTrash == 0)
        }
    }

    @Test("a locked item is told to unlock, because the Trash refuses it too")
    func lockedItemAdvice() throws {
        let (folder, file) = try makeFolder(lockedFile: true)
        defer { chflags(file.path, 0) }
        func message(_ url: URL) -> String {
            do { _ = try FileRemover().remove(url, mode: .permanentDelete); return "" } catch { return error.localizedDescription }
        }
        #expect(message(file).contains("Unlock it"))
        #expect(!message(file).contains("Trash"))
        #expect(message(folder).contains("1 file is locked"))
        #expect(message(folder).contains("Move to Trash"))
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("open files block, and so does a missing snapshot")
    func openFileBlock() {
        let url = URL(fileURLWithPath: "/tmp/item")
        let process = OpenFileProcess(pid: 7, command: "app")
        #expect(OpenFileBlock(for: url, in: nil) == .unverified)
        #expect(OpenFileBlock(for: url, in: OpenFileSnapshot(paths: ["/tmp/item2"])) == nil)
        #expect(OpenFileBlock(for: url, in: OpenFileSnapshot(entries: [.init(path: "/tmp/item/a", process: process)])) == .inUse([process]))
        #expect(OpenFileBlock.names(of: (1...5).map { .init(pid: $0, command: "p") }) == "p (PID 1), p (PID 2), p (PID 3) (+2 more)")
    }
}

private struct IdleActivity: DeveloperToolActivityChecking, EverydayActivityChecking {
    func isMailRunning() async -> Bool { false }
    func isXcodeRunning() async -> Bool { false }
    func openFileSnapshot() async -> OpenFileSnapshot? { OpenFileSnapshot(paths: ["/idle"]) }
}
