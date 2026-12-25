import Foundation
import LittleTidyCore
import Testing
@testable import LittleTidy

@MainActor
struct ScanReviewStorePowerReviewTests {
    @Test
    func reviewFiltersCombineScopeAndSearch() {
        let duplicate = reviewItem(title: "Invoice copy", category: .duplicate, confidence: .high, plannedURL: "/tmp/invoice-a.pdf")
        let largeFile = reviewItem(title: "Archive.zip", category: .largeFile, confidence: .medium, plannedURL: "/tmp/archive.zip")
        let store = makeStore(items: [duplicate, largeFile])

        store.reviewFilterScope = .needsReview
        store.reviewSearchText = "archive"

        let visible = store.visibleReviewItems(from: store.items)
        #expect(visible.map(\.title) == ["Archive.zip"])
    }

    @Test
    func visibleBulkSelectionSelectsOnlyHighConfidenceNonCaches() {
        let duplicate = reviewItem(title: "Duplicate", category: .duplicate, confidence: .high, plannedURL: "/tmp/duplicate")
        let largeFile = reviewItem(title: "Manual Review", category: .largeFile, confidence: .medium, plannedURL: "/tmp/manual")
        let cache = reviewItem(title: "Cache", category: .cache, confidence: .high, plannedURL: "/tmp/cache")
        let store = makeStore(items: [duplicate, largeFile, cache])

        store.selectVisibleReviewedItems(store.items)

        #expect(store.selectedItems.map(\.title) == ["Duplicate"])
        #expect(store.selectedNeedsManualReview == false)
    }

    @Test
    func undoRestoresVisibleBulkSelection() {
        let duplicate = reviewItem(title: "Duplicate", category: .duplicate, confidence: .high, plannedURL: "/tmp/duplicate")
        let store = makeStore(items: [duplicate])

        store.selectVisibleReviewedItems(store.items)
        #expect(store.selectedItems.count == 1)

        store.undoBulkSelection()
        #expect(store.selectedItems.isEmpty)
    }

    @Test
    func manualReviewRequiredForMediumSelection() {
        let item = reviewItem(title: "Questionable", category: .largeFile, confidence: .medium, plannedURL: "/tmp/questionable")
        let store = makeStore(items: [item])

        store.toggleSelection(for: item)

        #expect(store.selectedNeedsManualReview == true)
    }

    @Test
    func explicitSelectionSetterIsIdempotent() {
        let item = reviewItem(title: "Selectable", category: .largeFile, confidence: .high, plannedURL: "/tmp/selectable")
        let store = makeStore(items: [item])

        store.setSelection(for: item, isSelected: true)
        store.setSelection(for: item, isSelected: true)
        #expect(store.selectedItems.count == 1)

        store.setSelection(for: item, isSelected: false)
        store.setSelection(for: item, isSelected: false)
        #expect(store.selectedItems.isEmpty)
    }

    @Test
    func developerSelectionAllowsSupportedManualActionsOnly() {
        let store = makeStore(items: [])
        let archive = developerItem(category: .archives, activity: .unknown, mechanism: .trash, recommendation: .protected)
        let shutdownSimulator = developerItem(category: .simulatorDevices, activity: .unknown, mechanism: .simctl, recommendation: .review)
        let bootedSimulator = developerItem(category: .simulatorDevices, activity: .active, mechanism: .simctl, recommendation: .protected)
        let unknownData = developerItem(category: .xctestDevices, activity: .unknown, mechanism: .unsupported, recommendation: .unclassified)

        #expect(store.canSelectDeveloperStorageItem(archive))
        #expect(store.canSelectDeveloperStorageItem(shutdownSimulator))
        #expect(!store.canSelectDeveloperStorageItem(bootedSimulator))
        #expect(!store.canSelectDeveloperStorageItem(unknownData))

        let homebrewAutoremove = developerItem(category: .packageCaches, activity: .inactive, mechanism: .homebrewAutoremove, recommendation: .review)
        #expect(store.canSelectDeveloperStorageItem(homebrewAutoremove))

        store.developerStorageInventory = DeveloperStorageInventory(
            items: [shutdownSimulator, bootedSimulator, homebrewAutoremove],
            simulatorToolAvailable: true
        )
        #expect(store.resettableSimulatorDevices.map(\.id) == [shutdownSimulator.id])

        store.setDeveloperStorageItemSelection(homebrewAutoremove, isSelected: true)
        #expect(store.selectedDeveloperStorageHasIrreversibleOperations == true)

        store.setDeveloperStorageItemSelection(homebrewAutoremove, isSelected: false)
        store.setDeveloperStorageItemSelection(archive, isSelected: true)
        store.setDeveloperStorageItemSelection(archive, isSelected: true)
        #expect(store.selectedDeveloperStorageItemIDs == [archive.id])
    }

    @Test
    func relatedDataContributesOnlyWhenEnabled() {
        let relatedURL = URL(fileURLWithPath: "/tmp/Library/Application Support/demo")
        let item = reviewItem(
            title: "Fixture App",
            category: .unusedApp,
            confidence: .high,
            plannedURL: "/tmp/Fixture.app",
            bytes: 10,
            relatedData: [
                RelatedAppData(url: relatedURL, sizeBytes: 5, kind: "Application Support")
            ]
        )
        let store = makeStore(items: [item])

        store.toggleSelection(for: item)
        #expect(store.selectedBytes == 10)

        store.includeRelatedAppData = true
        #expect(store.selectedBytes == 15)
    }

    @Test
    func cleanupReportFilterReturnsMatchingStatuses() {
        let store = makeStore(items: [])
        store.cleanupReportItems = [
            CleanupReportItem(sourceURL: URL(fileURLWithPath: "/tmp/a"), destinationURL: nil, status: .failed, message: "No access", reason: "Manual", category: .largeFile, bytes: 1),
            CleanupReportItem(sourceURL: URL(fileURLWithPath: "/tmp/b"), destinationURL: URL(fileURLWithPath: "/tmp/.Trash/b"), status: .moved, message: "Moved to Trash", reason: "Duplicate", category: .duplicate, bytes: 2)
        ]

        store.cleanupReportFilter = .failed

        #expect(store.filteredCleanupReportItems().map(\.status) == [.failed])
    }

    private func reviewItem(
        title: String,
        category: CleanupCategory,
        confidence: Confidence,
        plannedURL: String,
        bytes: Int64 = 1,
        relatedData: [RelatedAppData] = []
    ) -> ReviewItem {
        let url = URL(fileURLWithPath: plannedURL)
        return ReviewItem(
            category: category,
            title: title,
            detail: "Detail",
            location: url.deletingLastPathComponent().path,
            bytes: bytes,
            confidence: confidence,
            reason: "Reason \(title)",
            plannedURLs: [url],
            contentHash: category == .duplicate ? "hash" : nil,
            bundleIdentifier: category == .unusedApp ? "com.example.fixture" : nil,
            lastOpenedDate: nil,
            installDate: nil,
            duplicateCopies: [],
            relatedData: relatedData,
            isSelected: false
        )
    }

    @Test
    func settingsChangesApplyWithoutRelaunchAndAreNotOverwritten() {
        let suiteName = "LittleTidyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let preferences = ScanPreferencesStore(userDefaults: defaults)
        let store = ScanReviewStore(
            items: [],
            scanRoots: [URL(fileURLWithPath: "/tmp")],
            appRoots: [],
            folderBookmarkStore: FolderBookmarkStore(userDefaults: defaults),
            scanPreferencesStore: preferences,
            cleanupHistoryStore: CleanupHistoryStore(userDefaults: defaults),
            automaticallyScanDeveloperStorage: false
        )
        #expect(store.deletionMode == .moveToTrash)

        // The Settings window writes UserDefaults directly.
        var changed = preferences.load()
        changed.deletionMode = .permanentDelete
        changed.allowPermanentDeletion = true
        preferences.save(changed)
        store.applyExternalPreferences()

        #expect(store.deletionMode == .permanentDelete)
        // A later change made in the main window must not restore the stale mode.
        store.includeCaches.toggle()
        #expect(preferences.load().deletionMode == .permanentDelete)
    }

    @Test(.timeLimit(.minutes(1)))
    func restartingAfterCancelLetsOnlyTheNewScanReport() async throws {
        let root = try makeFolder(named: "Scan", files: 400)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = makeStore(items: [], scanRoots: [root])
        store.includeCaches = false

        store.startOrCancelScan()
        try await Task.sleep(for: .milliseconds(5))
        store.startOrCancelScan()
        #expect(store.scanPhase == "Cancelled")
        store.startOrCancelScan()

        // The old scan ending must not mark the new one as cancelled.
        while store.isScanning {
            #expect(store.scanPhase != "Cancelled")
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(store.hasCompletedScan)
        #expect(store.scanPhase == "Complete")
        #expect(store.scannedFiles == 400)
    }

    @Test
    func cleanupPlanCheckReportsMissingFilesAndFilesOutsideApprovedFolders() async throws {
        let root = try makeFolder(named: "Plan", files: 1)
        defer { try? FileManager.default.removeItem(at: root) }
        let present = reviewItem(title: "Present", category: .largeFile, confidence: .high, plannedURL: root.appendingPathComponent("0.txt").path)
        let missing = reviewItem(title: "Missing", category: .largeFile, confidence: .high, plannedURL: root.appendingPathComponent("gone.txt").path)
        let outside = reviewItem(title: "Outside", category: .largeFile, confidence: .high, plannedURL: "/Users/Shared/outside.txt")
        let store = makeStore(items: [present, missing, outside], scanRoots: [root])

        #expect(store.cleanupPlanRequest.immediateValidation?.state == .noSelection)

        store.setSelection(for: present, isSelected: true)
        store.setSelection(for: missing, isSelected: true)
        let request = store.cleanupPlanRequest
        #expect(request.immediateValidation == nil)
        #expect(request == store.cleanupPlanRequest)
        let ready = try #require(await request.validate())
        #expect(ready.state == .ready)
        #expect(ready.warnings.contains { $0.hasPrefix("1 selected entries are already missing") })

        store.setSelection(for: outside, isSelected: true)
        #expect(store.cleanupPlanRequest != request)
        #expect(await store.cleanupPlanRequest.validate()?.state == .blocked)
    }

    @Test(.timeLimit(.minutes(1)))
    func openingAFolderDuringAMeasurementKeepsTheNewOneRunning() async throws {
        let first = try makeFolder(named: "First", files: 200)
        let second = try makeFolder(named: "Second", files: 200)
        defer { for url in [first, second] { try? FileManager.default.removeItem(at: url) } }
        let controller = StorageMapController()

        controller.mapDirectory(first, asNewRoot: true)
        try await Task.sleep(for: .milliseconds(5))
        controller.mapDirectory(second, asNewRoot: true)
        #expect(controller.isMeasuringLive)

        while controller.isMeasuringLive {
            #expect(controller.liveFolders.allSatisfy { $0.url.path.contains("/Second-") })
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(!controller.liveFolders.isEmpty)
        #expect(controller.liveFolders.allSatisfy { $0.url.path.contains("/Second-") })
    }

    @Test(.timeLimit(.minutes(1)))
    func permanentDeletionIsNotReportedAsMovedToTrash() async throws {
        let root = try makeFolder(named: "Delete", files: 1)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("0.txt")
        let item = reviewItem(title: "File", category: .largeFile, confidence: .high, plannedURL: file.path)
        let store = makeStore(items: [item], scanRoots: [root])
        store.deletionMode = .permanentDelete
        store.setSelection(for: item, isSelected: true)

        store.executeCleanup()
        while store.isCleaning { try await Task.sleep(for: .milliseconds(5)) }

        let report = try #require(store.cleanupReportItems.first)
        #expect(report.status == .deleted)
        #expect(report.destinationURL == nil)
        #expect(store.cleanupResultMessage == "1 permanently deleted, 0 skipped.")
        #expect(store.cleanupHistory.first?.movedCount == 1)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test(.timeLimit(.minutes(1)))
    func openAppIsReportedOnceAndRetryReplacesItsRows() async throws {
        let root = try makeFolder(named: "OpenApp", files: 1)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Demo.app", isDirectory: true)
        let program = app.appendingPathComponent("Contents/MacOS/Demo")
        try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("program".utf8).write(to: program)
        let item = reviewItem(title: "Demo", category: .unusedApp, confidence: .high, plannedURL: app.path)
        let store = makeStore(items: [item], scanRoots: [root])
        store.deletionMode = .permanentDelete
        store.setSelection(for: item, isSelected: true)

        // This test holds the program open, as a running app would.
        let handle = try FileHandle(forReadingFrom: program)
        store.executeCleanup()
        while store.isCleaning { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.cleanupReportItems.map(\.status) == [.failed])
        #expect(store.cleanupResultMessage == nil)
        #expect(store.cleanupErrorMessage != nil)
        #expect(FileManager.default.fileExists(atPath: program.path))

        try handle.close()
        store.retryFailedCleanup()
        while store.isCleaning { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.cleanupReportItems.map(\.status) == [.deleted])
        #expect(!FileManager.default.fileExists(atPath: app.path))
    }

    @Test(.timeLimit(.minutes(1)))
    func anItemThatComesBackIsReportedOnceAndNotRetried() async throws {
        let root = try makeFolder(named: "Comeback", files: 1)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("0.txt")
        let copy = root.appendingPathComponent("trashed-copy")
        let remover = FileRemover(trash: { url in
            try FileManager.default.moveItem(at: url, to: copy)
            try Data("new".utf8).write(to: url)
            return copy
        })
        let item = reviewItem(title: "File", category: .largeFile, confidence: .high, plannedURL: file.path)
        let store = makeStore(items: [item], scanRoots: [root], trashExecutor: TrashExecutor(remover: remover))
        store.setSelection(for: item, isSelected: true)

        store.executeCleanup()
        while store.isCleaning { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.cleanupReportItems.map(\.status) == [.cameBack])
        #expect(store.cleanupReportItems.first?.destinationURL == copy)
        #expect(store.lastCleanupTrashPaths == [copy.standardizedFileURL.path])
        #expect(store.cleanupErrorMessage == "1 item came back right after removal. The report has the details.")
        store.cleanupReportFilter = .failed
        #expect(store.filteredCleanupReportItems().count == 1)

        store.retryFailedCleanup()
        #expect(!store.isCleaning)
        #expect(store.cleanupReportItems.map(\.status) == [.cameBack])
    }

    @Test
    func countedPicksSingularAndPlural() {
        #expect([0, 1, 2].map { counted($0, "item") } == ["0 items", "1 item", "2 items"])
        #expect(counted(1, "file or folder", plural: "files & folders") == "1 file or folder")
        #expect(counted(2, "file or folder", plural: "files & folders") == "2 files & folders")
    }

    @Test
    func approvedFolderInTheTrashIsNotScanned() throws {
        let suiteName = "LittleTidyTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let base = try makeFolder(named: "Base", files: 0)
        defer { try? FileManager.default.removeItem(at: base) }
        let approved = base.appendingPathComponent("Approved", isDirectory: true)
        let trash = base.appendingPathComponent(".Trash", isDirectory: true)
        for url in [approved, trash] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        let bookmarks = FolderBookmarkStore(userDefaults: defaults)
        bookmarks.saveScanRoots([approved])

        try FileManager.default.moveItem(at: approved, to: trash.appendingPathComponent("Approved"))
        #expect(bookmarks.restoredScanRoots(fallback: []).isEmpty)
        try FileManager.default.moveItem(at: trash.appendingPathComponent("Approved"), to: approved)
        #expect(bookmarks.restoredScanRoots(fallback: []).map(\.lastPathComponent) == ["Approved"])
    }

    @Test
    func renamedApprovedFolderStaysApproved() throws {
        let suiteName = "LittleTidyTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let original = try makeFolder(named: "Approved", files: 0)
        let renamed = original.deletingLastPathComponent().appendingPathComponent("Renamed-\(UUID().uuidString)", isDirectory: true)
        defer { for url in [original, renamed] { try? FileManager.default.removeItem(at: url) } }
        let bookmarks = FolderBookmarkStore(userDefaults: defaults)
        bookmarks.saveScanRoots([original])
        let saved = try #require(defaults.array(forKey: "LittleTidy.scanRootBookmarks") as? [Data])

        try FileManager.default.moveItem(at: original, to: renamed)
        let restored = bookmarks.restoredScanRoots(fallback: [])
        #expect(restored.map(\.lastPathComponent) == [renamed.lastPathComponent])

        // The bookmark was renewed, so it is no longer stale.
        let renewed = try #require(defaults.array(forKey: "LittleTidy.scanRootBookmarks") as? [Data])
        #expect(renewed != saved)
        var isStale = true
        _ = try URL(resolvingBookmarkData: try #require(renewed.first), options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &isStale)
        #expect(!isStale)
    }

    @Test(.timeLimit(.minutes(1)))
    func leftoversAreKeptWhenTheAppIsBack() async throws {
        let home = try makeFolder(named: "Home", files: 1)
        defer { try? FileManager.default.removeItem(at: home) }
        let contents = home.appendingPathComponent("Applications/Back.app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.example.back"], format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        let data = home.appendingPathComponent("0.txt")
        let leftover = RelatedAppData(url: data, sizeBytes: 1, kind: "Preferences")
        let event = AppUninstallEvent(
            appURL: home.appendingPathComponent(".Trash/Back.app"), bundleIdentifier: "com.example.back",
            displayName: "Back", version: nil, appSizeBytes: 0, leftovers: [leftover]
        )
        let store = makeStore(items: [], installedApps: InstalledAppCheck(home: home))

        store.executeLeftoverCleanup(for: event, selectedLeftovers: [leftover])
        while store.isCleaning { try await Task.sleep(for: .milliseconds(5)) }

        #expect(store.cleanupErrorMessage == "Back is installed again, so its data was kept.")
        #expect(FileManager.default.fileExists(atPath: data.path))
    }

    private func makeFolder(named name: String, files: Int) throws -> URL {
        // Not the system temporary folder: scans skip /private by default.
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/LittleTidyTests/\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for index in 0..<files {
            try Data(repeating: 1, count: 4_096).write(to: url.appendingPathComponent("\(index).txt"))
        }
        return url
    }

    private func makeStore(items: [ReviewItem], scanRoots: [URL] = [URL(fileURLWithPath: "/tmp")], installedApps: InstalledAppCheck = InstalledAppCheck(), trashExecutor: TrashExecutor = TrashExecutor()) -> ScanReviewStore {
        let suiteName = "LittleTidyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return ScanReviewStore(
            items: items,
            scanRoots: scanRoots,
            appRoots: [],
            folderBookmarkStore: FolderBookmarkStore(userDefaults: defaults),
            scanPreferencesStore: ScanPreferencesStore(userDefaults: defaults),
            cleanupHistoryStore: CleanupHistoryStore(userDefaults: defaults),
            trashExecutor: trashExecutor,
            automaticallyScanDeveloperStorage: false,
            installedApps: installedApps
        )
    }

    private func developerItem(
        category: DeveloperStorageCategory,
        activity: StorageActivityState,
        mechanism: DeveloperCleanupMechanism,
        recommendation: StorageRecommendation
    ) -> DeveloperStorageItem {
        DeveloperStorageItem(
            id: "\(category.rawValue)-\(activity.rawValue)",
            category: category,
            name: category.displayName,
            detail: "Fixture",
            url: mechanism == .trash ? URL(fileURLWithPath: "/tmp/\(category.rawValue)") : nil,
            bytes: 1,
            activity: activity,
            recoverability: mechanism == .trash ? .trashRestorable : .irreversible,
            cleanupMechanism: mechanism,
            consequence: .dataLossRisk,
            recommendation: recommendation,
            recommendationReason: "Fixture",
            externalIdentifier: mechanism == .simctl ? "DEVICE" : nil
        )
    }
}
