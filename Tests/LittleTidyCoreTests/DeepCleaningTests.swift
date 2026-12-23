import Foundation
import Testing
@testable import LittleTidyCore

@Suite("Deep Cleaning policy and executor")
struct DeepCleaningTests {
    @Test("Hard safety invariants remain blocked even in Deep Cleaning Mode")
    func hardSafetyInvariantsStayBlocked() {
        let home = URL(fileURLWithPath: "/Users/tester")

        let systemApp = DeepCleaningPolicy.assess(
            url: URL(fileURLWithPath: "/System/Applications/Safari.app"),
            kind: .protected,
            isSymlink: false,
            home: home
        )
        #expect(systemApp.risk == .blocked)
        #expect(!systemApp.canStageForDeletion)

        let coreDevice = DeepCleaningPolicy.assess(
            url: home.appendingPathComponent("Library/Developer/CoreDevice/Mounts/Device1"),
            kind: .protected,
            isSymlink: false,
            home: home
        )
        #expect(coreDevice.risk == .blocked)
        #expect(!coreDevice.canStageForDeletion)

        let coreSimulator = DeepCleaningPolicy.assess(
            url: home.appendingPathComponent("Library/Developer/CoreSimulator/Devices/1234"),
            kind: .unclassified,
            isSymlink: false,
            home: home
        )
        #expect(coreSimulator.risk == .blocked)
        #expect(!coreSimulator.canStageForDeletion)
        #expect(coreSimulator.alternativeGuidance?.contains("simctl") == true)

        let homebrew = DeepCleaningPolicy.assess(
            url: URL(fileURLWithPath: "/opt/homebrew/Cellar/python@3.12"),
            kind: .unclassified,
            isSymlink: false,
            home: home
        )
        #expect(homebrew.risk == .blocked)
        #expect(!homebrew.canStageForDeletion)
        #expect(homebrew.alternativeGuidance?.contains("brew") == true)

        let symlink = DeepCleaningPolicy.assess(
            url: home.appendingPathComponent("Projects/link"),
            kind: .protected,
            isSymlink: true,
            home: home
        )
        #expect(symlink.risk == .blocked)
        #expect(!symlink.canStageForDeletion)
    }

    @Test("Folders that contain protected data are blocked, and their unrelated children are not")
    func blocksAncestorsOfProtectedData() {
        let home = URL(fileURLWithPath: "/Users/tester")
        func canStage(_ path: String) -> Bool {
            DeepCleaningPolicy.assess(url: URL(fileURLWithPath: path), kind: .unclassified, isSymlink: false, home: home).canStageForDeletion
        }

        for path in ["/Users", "/Users/tester", "/Users/tester/Library", "/Users/tester/Library/Developer",
                     "/Users/tester/Library/Caches", "/Library/Developer", "/opt", "/var/db/receipts", "/private/var/db/receipts"] {
            #expect(!canStage(path), "\(path)")
        }
        for path in ["/Users/tester/Library/Caches/com.example", "/Users/tester/Projects", "/Users/tester/Library/Developer/Xcode"] {
            #expect(canStage(path), "\(path)")
        }
    }

    @Test("Force Delete needs the opt-in and keeps open, protected, linked, and Xcode-owned items")
    func forceDeleteGuards() async throws {
        let home = try TemporaryDirectory().url
        func make(_ relative: String) throws -> URL {
            let url = home.appendingPathComponent(relative, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url.appendingPathComponent("data"))
            return url
        }
        let idle = try make("Idle")
        let busy = try make("Busy")
        let simulator = try make("Library/Developer/CoreSimulator/Devices/ABC")
        let archives = try make("Library/Developer/Xcode/Archives")
        let link = home.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: busy)
        let picked = [idle, busy, simulator, archives, link]
        let entries = picked.map { StorageFolderEntry(path: $0.path, kind: .unclassified, canExplore: false) }
        let executor = DeepCleaningExecutor(
            pickedItems: picked,
            home: home,
            openFileSnapshotProvider: { OpenFileSnapshot(paths: [busy.appendingPathComponent("data").path]) },
            isXcodeRunning: { true }
        )

        let refused = await executor.execute(entries: entries, deletionMode: .permanentDelete, allowPermanentDeletion: false)
        #expect(refused.removed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: idle.path))

        let result = await executor.execute(entries: entries, deletionMode: .permanentDelete, allowPermanentDeletion: true)
        #expect(result.removed.map(\.name) == ["Idle"])
        #expect(result.skipped.count == 4)
        #expect(!FileManager.default.fileExists(atPath: idle.path))
        for kept in [busy, simulator, archives, link] {
            #expect(FileManager.default.fileExists(atPath: kept.path), "\(kept.lastPathComponent)")
        }
    }

    @Test("Classifies hidden dotfiles, app data, preferences, and open files with specific warnings")
    func classifiesRisksAndOpenProcessWarnings() {
        let home = URL(fileURLWithPath: "/Users/tester")
        let dotfile = home.appendingPathComponent(".claude/projects/old-repo")
        let snapshot = OpenFileSnapshot(entries: [
            OpenFileEntry(
                path: dotfile.appendingPathComponent("session.jsonl").path,
                process: OpenFileProcess(pid: 4120, command: "claude")
            )
        ])

        let openAssessment = DeepCleaningPolicy.assess(
            url: dotfile,
            kind: .unclassified,
            isSymlink: false,
            home: home,
            openFiles: snapshot
        )
        #expect(openAssessment.canStageForDeletion)
        #expect(openAssessment.risk == .high)
        #expect(openAssessment.hasOpenFiles)
        #expect(openAssessment.warnings.contains { $0.contains("claude (PID 4120)") })

        let hiddenFolder = DeepCleaningPolicy.assess(
            url: home.appendingPathComponent(".mystery-cli"),
            kind: .cache,
            isSymlink: false,
            home: home
        )
        #expect(hiddenFolder.isHidden)
        #expect(hiddenFolder.risk == .medium)
        #expect(hiddenFolder.warnings.contains { $0.contains("Hidden file or folder") })

        let prefs = DeepCleaningPolicy.assess(
            url: home.appendingPathComponent("Library/Preferences/com.example.app.plist"),
            kind: .file,
            isSymlink: false,
            home: home
        )
        #expect(prefs.risk == .high)
        #expect(prefs.warnings.contains { $0.contains("preferences") })
    }

    @Test("Executor fails closed when open-file snapshot is nil or permanent deletion is not opted in")
    func executorFailsClosedOnMissingSnapshotOrDisabledPermanentDelete() async throws {
        let temp = try TemporaryDirectory()
        let file = temp.url.appendingPathComponent("junk.bin")
        try Data(repeating: 1, count: 4096).write(to: file)
        let entry = StorageFolderEntry(path: file.path, kind: .file, canExplore: false, bytes: 4096)

        // Nil lsof snapshot blocks everything.
        let nilSnapshotExecutor = DeepCleaningExecutor(
            allowedRoots: [temp.url],
            home: temp.url,
            openFileSnapshotProvider: { nil }
        )
        let blocked = await nilSnapshotExecutor.execute(entries: [entry], deletionMode: .moveToTrash)
        #expect(blocked.blockedReason != nil)
        #expect(blocked.removed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))

        // Permanent deletion without opt-in is refused fail-closed.
        let permRefusedExecutor = DeepCleaningExecutor(
            allowedRoots: [temp.url],
            home: temp.url,
            openFileSnapshotProvider: { OpenFileSnapshot(paths: []) }
        )
        let refused = await permRefusedExecutor.execute(
            entries: [entry],
            deletionMode: .permanentDelete,
            allowPermanentDeletion: false
        )
        #expect(refused.blockedReason != nil)
        #expect(refused.removed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("Executor skips open files, outside roots, and symlinks while moving safe items to Trash")
    func executorEnforcesBoundariesAndMovesSafeItemsToTrash() async throws {
        let root = try TemporaryDirectory()
        let outside = try TemporaryDirectory()

        let safeFile = root.url.appendingPathComponent("old.log")
        let busyFile = root.url.appendingPathComponent("busy.db")
        let outsideFile = outside.url.appendingPathComponent("precious.txt")
        let symlink = root.url.appendingPathComponent("escape-link")

        try Data("log".utf8).write(to: safeFile)
        try Data("db".utf8).write(to: busyFile)
        try Data("keep".utf8).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: outsideFile)

        let openSnapshot = OpenFileSnapshot(entries: [
            OpenFileEntry(
                path: busyFile.resolvingSymlinksInPath().path,
                process: OpenFileProcess(pid: 9001, command: "node")
            )
        ])

        let executor = DeepCleaningExecutor(
            allowedRoots: [root.url],
            home: root.url,
            openFileSnapshotProvider: { openSnapshot }
        )

        let result = await executor.execute(entries: [
            StorageFolderEntry(path: safeFile.path, kind: .file, canExplore: false, bytes: 3),
            StorageFolderEntry(path: busyFile.path, kind: .file, canExplore: false, bytes: 2),
            StorageFolderEntry(path: outsideFile.path, kind: .file, canExplore: false, bytes: 4),
            StorageFolderEntry(path: symlink.path, kind: .protected, canExplore: false, bytes: 0)
        ], deletionMode: .moveToTrash)

        #expect(result.blockedReason == nil)
        #expect(result.removed.map(\.name) == ["old.log"])
        #expect(result.restorable.count == 1)
        #expect(!FileManager.default.fileExists(atPath: safeFile.path))

        // Busy file, outside file, and symlink all survive untouched.
        #expect(FileManager.default.fileExists(atPath: busyFile.path))
        #expect(FileManager.default.fileExists(atPath: outsideFile.path))
        #expect(FileManager.default.fileExists(atPath: symlink.path))
        #expect(result.skipped.first { $0.name == "busy.db" }?.message.contains("node (PID 9001)") == true)

        // Clean up the test file we moved into real Trash by restoring it back to the temp dir.
        let restore = TrashRestorer().restore(result.restorable)
        #expect(restore.restored.count == 1)
    }
}
