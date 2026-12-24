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

private struct IdleActivity: DeveloperToolActivityChecking {
    func isXcodeRunning() async -> Bool { false }
    func openFileSnapshot() async -> OpenFileSnapshot? { OpenFileSnapshot(paths: ["/idle"]) }
}
