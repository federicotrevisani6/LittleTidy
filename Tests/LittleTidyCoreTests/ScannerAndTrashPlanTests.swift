import Foundation
import Testing
@testable import LittleTidyCore

@Suite("Scanner and trash plan")
struct ScannerAndTrashPlanTests {
    @Test("scanner skips symlinks by default")
    func scannerSkipsSymlinks() async throws {
        let directory = try TemporaryDirectory()
        let target = directory.url.appendingPathComponent("target.txt")
        let link = directory.url.appendingPathComponent("link.txt")
        try "hello".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        var indexed: [FileRecord] = []
        var skipped: [URL] = []
        let scanner = FileInventoryScanner()
        for try await event in scanner.scan(request: ScanRequest(roots: [directory.url])) {
            switch event {
            case .indexedFile(let record):
                indexed.append(record)
            case .skipped(let url, _):
                skipped.append(url)
            default:
                break
            }
        }

        let indexedPaths = Set(indexed.map { $0.url.standardizedFileURL.path })
        let skippedPaths = Set(skipped.map { $0.standardizedFileURL.path })
        #expect(indexedPaths.contains(target.standardizedFileURL.path))
        #expect(!indexedPaths.contains(link.standardizedFileURL.path))
        #expect(skippedPaths.contains(link.standardizedFileURL.path))
    }

    @Test("scanner blocks system roots unless explicitly included")
    func scannerBlocksSystemRoots() async throws {
        let scanner = FileInventoryScanner()
        var skippedSystemRoot = false

        for try await event in scanner.scan(request: ScanRequest(roots: [URL(fileURLWithPath: "/System")])) {
            if case .skipped(let url, _) = event, url.path == "/System" {
                skippedSystemRoot = true
            }
        }

        #expect(skippedSystemRoot)
    }

    @Test("scanner emits root progress snapshots")
    func scannerEmitsRootProgressSnapshots() async throws {
        let firstDirectory = try TemporaryDirectory()
        let secondDirectory = try TemporaryDirectory()
        try "one".write(to: firstDirectory.url.appendingPathComponent("one.txt"), atomically: true, encoding: .utf8)
        try "two".write(to: secondDirectory.url.appendingPathComponent("two.txt"), atomically: true, encoding: .utf8)

        let scanner = FileInventoryScanner()
        var startedRoots: [URL] = []
        var latestProgress: ScanProgress?

        for try await event in scanner.scan(request: ScanRequest(roots: [firstDirectory.url, secondDirectory.url])) {
            switch event {
            case .rootStarted(let url, _, _):
                startedRoots.append(url)
            case .progress(let progress):
                latestProgress = progress
            default:
                break
            }
        }

        #expect(startedRoots.map(\.standardizedFileURL.path) == [
            firstDirectory.url.standardizedFileURL.path,
            secondDirectory.url.standardizedFileURL.path
        ])
        #expect(latestProgress?.rootCount == 2)
        #expect(latestProgress?.scannedFiles == 2)
    }

    @Test("scanner counts hard-linked storage only once")
    func scannerCountsHardLinkedStorageOnce() async throws {
        let directory = try TemporaryDirectory()
        let original = directory.url.appendingPathComponent("original.bin")
        let alias = directory.url.appendingPathComponent("alias.bin")
        try Data(repeating: 5, count: 1_100_000).write(to: original)
        try FileManager.default.linkItem(at: original, to: alias)
        let expectedBytes = try record(for: original).storageSize
        var summary: ScanSummary?

        for try await event in FileInventoryScanner().scan(request: ScanRequest(roots: [directory.url])) {
            if case .completed(let completed) = event {
                summary = completed
            }
        }

        #expect(summary?.scannedFiles == 2)
        #expect(summary?.scannedBytes == expectedBytes)
    }

    @Test("duplicate trash plan cannot remove every copy in a duplicate group")
    func duplicatePlanCannotRemoveAllCopies() throws {
        let directory = try TemporaryDirectory()
        let first = directory.url.appendingPathComponent("a.bin")
        let second = directory.url.appendingPathComponent("b.bin")
        try Data(repeating: 1, count: 1_100_000).write(to: first)
        try Data(repeating: 1, count: 1_100_000).write(to: second)
        let records = [try record(for: first), try record(for: second)]
        let group = try DuplicateAnalyzer().findDuplicates(in: records, minimumSize: 1_000_000)[0]

        #expect(throws: TrashPlanError.duplicateGroupWouldRemoveAllCopies) {
            _ = try TrashPlanBuilder().buildDuplicatePlan(
                group: group,
                removing: group.files,
                approvedRoots: [directory.url]
            )
        }
    }

    @Test("trash plan rejects files outside approved roots")
    func trashPlanRejectsOutsideRoots() throws {
        let directory = try TemporaryDirectory()
        let otherDirectory = try TemporaryDirectory()
        let file = otherDirectory.url.appendingPathComponent("outside.txt")
        try "outside".write(to: file, atomically: true, encoding: .utf8)

        #expect(throws: TrashPlanError.outsideApprovedRoots(file)) {
            _ = try TrashPlanBuilder().buildPlan(
                items: [TrashPlanItem(sourceURL: file, bytes: 7, category: .largeFile, reason: "test")],
                approvedRoots: [directory.url]
            )
        }
    }

    @Test("trash plan rejects symbolic links")
    func trashPlanRejectsSymbolicLinks() throws {
        let directory = try TemporaryDirectory()
        let target = directory.url.appendingPathComponent("target.txt")
        let link = directory.url.appendingPathComponent("link.txt")
        try "target".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        #expect(throws: TrashPlanError.symbolicLinkBlocked(link)) {
            _ = try TrashPlanBuilder().buildPlan(
                items: [TrashPlanItem(sourceURL: link, bytes: 6, category: .largeFile, reason: "test")],
                approvedRoots: [directory.url]
            )
        }
    }

    @Test("trash executor skips files that no longer exist")
    func trashExecutorSkipsMissingFiles() async {
        let missing = URL(fileURLWithPath: "/tmp/LittleTidyCoreTests-\(UUID().uuidString)-missing")
        let plan = TrashPlan(items: [
            TrashPlanItem(sourceURL: missing, bytes: 10, category: .largeFile, reason: "test")
        ])

        let result = await TrashExecutor().execute(plan)

        #expect(result.trashed.isEmpty)
        #expect(result.failed.isEmpty)
        #expect(result.skipped == [missing])
    }

    /// The only test that uses the real Trash. It takes its file back out.
    @Test("trash executor reports source and trash URLs for moved files")
    func trashExecutorReportsSourceAndTrashURLs() async throws {
        let directory = try TemporaryDirectory()
        let file = directory.url.appendingPathComponent("trash-me.txt")
        try "trash me".write(to: file, atomically: true, encoding: .utf8)
        let plan = TrashPlan(items: [
            TrashPlanItem(sourceURL: file, bytes: 8, category: .largeFile, reason: "test")
        ])

        let result = await TrashExecutor().execute(plan)

        #expect(result.failed.isEmpty)
        #expect(result.skipped.isEmpty)
        #expect(result.trashed.count == 1)
        #expect(result.trashed.first?.sourceURL == file)
        let trashURL = try #require(result.trashed.first?.trashURL)
        #expect(trashURL.path.contains(".Trash"))
        #expect(!FileManager.default.fileExists(atPath: file.path))

        try FileManager.default.moveItem(at: trashURL, to: file)
        #expect(!FileManager.default.fileExists(atPath: trashURL.path))
    }

    @Test("an open duplicate or large file is kept, and so is everything without a check", arguments: [CleanupCategory.duplicate, .largeFile])
    func openFilesAreKept(category: CleanupCategory) async throws {
        let directory = try TemporaryDirectory()
        let open = directory.url.appendingPathComponent("open.bin")
        let idle = directory.url.appendingPathComponent("idle.bin")
        for file in [open, idle] { try Data("x".utf8).write(to: file) }
        let plan = TrashPlan(items: [open, idle].map {
            TrashPlanItem(sourceURL: $0, bytes: 1, category: category, reason: "test")
        })
        func execute(_ snapshot: OpenFileSnapshot?) async -> TrashExecutionResult {
            await TrashExecutor(activityChecker: FixedActivity(snapshot: snapshot)).execute(plan, deletionMode: .permanentDelete)
        }

        let unverified = await execute(nil)
        #expect(unverified.trashed.isEmpty)
        #expect(unverified.failed.map(\.url) == [open, idle])

        let player = OpenFileProcess(pid: 42, command: "Player")
        let result = await execute(OpenFileSnapshot(entries: [OpenFileEntry(path: open.path, process: player)]))
        #expect(result.trashed.map(\.sourceURL) == [idle])
        #expect(result.failed.map(\.url) == [open])
        #expect(result.failed.first?.error.localizedDescription.contains("Player") == true)
        #expect(FileManager.default.fileExists(atPath: open.path))
        #expect(!FileManager.default.fileExists(atPath: idle.path))
    }

    @Test("a large file this process really has open is kept")
    func reallyOpenFileIsKept() async throws {
        let file = try TemporaryDirectory().url.appendingPathComponent("movie.mov")
        try Data("x".utf8).write(to: file)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let plan = TrashPlan(items: [TrashPlanItem(sourceURL: file, bytes: 1, category: .largeFile, reason: "test")])

        let result = await TrashExecutor().execute(plan, deletionMode: .permanentDelete)

        #expect(result.trashed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("trash executor supports permanent deletion mode skipping trash")
    func trashExecutorSupportsPermanentDeletion() async throws {
        let directory = try TemporaryDirectory()
        let file = directory.url.appendingPathComponent("permanent-delete.txt")
        try "force delete me".write(to: file, atomically: true, encoding: .utf8)
        let plan = TrashPlan(items: [
            TrashPlanItem(sourceURL: file, bytes: 15, category: .largeFile, reason: "test")
        ])

        let result = await TrashExecutor().execute(plan, deletionMode: .permanentDelete)

        #expect(result.failed.isEmpty)
        #expect(result.skipped.isEmpty)
        #expect(result.trashed.count == 1)
        #expect(result.trashed.first?.sourceURL == file)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("FullDiskAccess probe executes safely and returns boolean state")
    func fullDiskAccessProbe() {
        let isGranted = FullDiskAccess.isGranted
        // The probe should execute safely without crashing in any environment
        #expect(isGranted == true || isGranted == false)
        #expect(FullDiskAccess.settingsURL.scheme == "x-apple.systempreferences")
    }

    @Test("macOS 27.3 never gets the link Apple removed")
    func fullDiskAccessLink() {
        #expect(FullDiskAccess.settingsURL(hasDirectLink: true).query() == "Privacy_AllFiles")
        #expect(FullDiskAccess.settingsURL(hasDirectLink: false).query() == "Privacy")
        if #available(macOS 27.3, *) {
            #expect(FullDiskAccess.settingsURL.query() == "Privacy")
            #expect(FullDiskAccess.settingsHint != nil)
        } else {
            #expect(FullDiskAccess.settingsURL.query() == "Privacy_AllFiles")
            #expect(FullDiskAccess.settingsHint == nil)
        }
    }
}

private struct FixedActivity: DeveloperToolActivityChecking {
    let snapshot: OpenFileSnapshot?

    func isXcodeRunning() async -> Bool { false }
    func openFileSnapshot() async -> OpenFileSnapshot? { snapshot }
}
